import AppKit
import SwiftUI

@_cdecl("__isPlatformVersionAtLeast")
public func hostVersionAtLeast(_ a: Int32, _ b: Int32, _ c: Int32) -> Int32 { ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: Int(a), minorVersion: Int(b), patchVersion: Int(c))) ? 1 : 0 }
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let application = NSApplication.shared
application.setActivationPolicy(.prohibited)
var capturePreferences = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
capturePreferences[AnimationPolicy.preference] = false
UserDefaults.standard.setVolatileDomain(capturePreferences, forName: UserDefaults.argumentDomain)

struct ControlSpecimen: View {
    var compact: Bool
    @State private var sort = "Manual"
    @State private var listLayout = false
    @State private var documentMode = "Read"
    @State private var checkSpelling = true
    @State private var livePreview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("A little room to think.").font(RemileType.windowTitle)
            HStack(spacing: 8) {
                Text("Markdown").font(RemileType.heading)
                Button {} label: { SymbolIcon(systemName: "list.bullet.indent") }.accessibilityLabel("Document outline")
                Spacer()
                if compact {
                    RemileMenuPicker(title: "Document mode", value: documentMode, selection: $documentMode,
                                     options: ["Read", "Edit", "Split"], label: { $0 })
                } else {
                    RemileSegmentedControl(title: "Document mode", selection: .constant("Read"), options: ["Read", "Edit", "Split"], label: { $0 }).frame(width: 210)
                }
                Button {} label: { SymbolIcon(systemName: "text.bubble") }.accessibilityLabel("Ask")
                Button {} label: { SymbolIcon(systemName: "books.vertical") }.accessibilityLabel("Reference library")
                Menu { Button("PDF…") {} } label: { DocumentActionIcon(action: .export).frame(width: 32, height: 32) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(RemileStyle.ink).accessibilityLabel("Export")
            }.buttonStyle(RemileToolStyle()).padding(12).background(RemileStyle.editorBar)
            HStack(spacing: RemileControl.spacing) {
                Text("Projects").font(RemileType.heading)
                Spacer()
                RemileMenuPicker(title: "Sort projects", value: sort, selection: $sort,
                                 options: ["Manual", "Name"], label: { $0 }).frame(width: 96, alignment: .trailing)
                RemileSegmentedControl(title: "Project view", selection: $listLayout, options: [false, true],
                                       label: { $0 ? "List" : "Grid" },
                                       symbol: { $0 ? "list.bullet" : "square.grid.2x2" }).frame(width: 72)
                RemileCommandMenu(title: "Project actions", iconOnly: true,
                                  commands: [.init(title: "Open project") {}]) {
                    SymbolIcon(systemName: "ellipsis")
                }
            }.padding(12).background(RemileStyle.editorBar)
            VStack(spacing: 0) {
                Toggle("Check spelling", isOn: $checkSpelling)
                Divider()
                Toggle("Live preview", isOn: $livePreview)
            }.toggleStyle(RemileSwitchStyle()).padding(12).background(RemileStyle.editorBar)
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    SymbolLabel("Search", systemImage: "magnifyingglass").labelStyle(RemileNavigationLabelStyle())
                    SymbolLabel("Reference", systemImage: "books.vertical").labelStyle(RemileNavigationLabelStyle())
                    SymbolLabel("Settings", systemImage: "gearshape").labelStyle(RemileNavigationLabelStyle())
                }.frame(width: 140, alignment: .leading)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Reference").font(RemileType.section)
                    Text("Records and attached PDFs stay together.").font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                    HStack {
                        Button("Add PDF…") {}.buttonStyle(RemileActionStyle(emphasis: .primary))
                        Button("Cancel") {}.buttonStyle(RemileActionStyle())
                        Button("Unavailable") {}.buttonStyle(RemileActionStyle()).disabled(true)
                    }
                }
            }
        }.padding(24).font(RemileType.control).tint(RemileStyle.accent).foregroundStyle(RemileStyle.ink).background(RemileStyle.background)
    }
}

struct ProgressSpecimen: View {
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        VStack(spacing: RemileControl.rowSpacing) {
            PreferenceSection("Library") {
                HStack {
                    Text("Recognising PDFs")
                    Spacer()
                    Text("18 of 29").monospacedDigit()
                    Button("Stop") {}.buttonStyle(RemileActionStyle(emphasis: .quiet))
                }
                RemileProgress(value: 18, total: 29)
                RemileProgress("Preparing search", layout: .rail)
            }
            PreferenceSection("Connections") {
                HStack {
                    RemileProgress("Connecting…").controlSize(.small)
                        .frame(maxWidth: .infinity)
                    WorkspaceRule(vertical: true)
                    RemileProgress("Loading review…", layout: .stacked)
                        .frame(maxWidth: .infinity)
                }.fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16).font(theme.controlFont)
        .foregroundStyle(theme.ink).background(theme.canvas)
    }
}

@MainActor
func controlHeights(theme: WorkspaceVisualTheme, dark: Bool) -> [String: CGFloat] {
    let specimens: [(String, AnyView)] = [
        ("action", AnyView(Button("Save As…") {}.buttonStyle(RemileActionStyle()))),
        ("primary action", AnyView(Button {} label: {
            HStack { SymbolIcon(systemName: "play.fill"); Text("Compile") }
        }.buttonStyle(RemileActionStyle(emphasis: .primary)))),
        ("tool", AnyView(Button {} label: { SymbolLabel("Search", systemImage: "magnifyingglass") }.buttonStyle(RemileToolStyle()))),
        ("switch", AnyView(Toggle("Writing suggestions", isOn: .constant(true)).toggleStyle(RemileSwitchStyle()))),
        ("segmented control", AnyView(RemileSegmentedControl(title: "Page", selection: .constant(1), options: [1, 2], label: { String($0) }))),
        ("menu", AnyView(RemileCommandMenu(title: "Actions", commands: [.init(title: "Update Index with OCR…") {}]) { Text("Options") })),
        ("busy menu", AnyView(RemileCommandMenu(title: "Actions", busy: true, commands: [.init(title: "Update Index with OCR…") {}]) { Text("Options") })),
        ("progress spinner", AnyView(RemileProgress("Connecting…").controlSize(.small))),
        ("stacked spinner", AnyView(RemileProgress("Loading review…", layout: .stacked))),
        ("labelled rail", AnyView(RemileProgress("Preparing search", layout: .rail))),
        ("labelled progress", AnyView(RemileProgress("Updating index", value: 18, total: 29))),
        ("progress section", AnyView(ProgressSpecimen())),
        ("progress rail", AnyView(RemileProgress(value: 18, total: 29))),
        ("indeterminate rail", AnyView(RemileProgress(layout: .rail))),
        ("settings section", AnyView(PreferenceSection("Display") {
            Toggle("Animations", isOn: .constant(true)).toggleStyle(RemileSwitchStyle())
            Button("Done") {}.buttonStyle(RemileActionStyle())
        })),
    ]
    return Dictionary(uniqueKeysWithValues: specimens.map { name, sample in
        let host = NSHostingView(rootView: sample
            .environment(\.workspaceVisualTheme, theme)
            .environment(\.colorScheme, dark ? .dark : .light)
            .font(theme.controlFont)
            .frame(width: 350).fixedSize(horizontal: false, vertical: true))
        return (name, host.fittingSize.height)
    })
}

@MainActor
func preferenceRowHeight(width: CGFloat, theme: WorkspaceVisualTheme) -> CGFloat {
    let host = NSHostingView(rootView: LabeledContent("Default document location") {
        Text("A long folder name")
    }.labeledContentStyle(PreferenceValueStyle())
        .environment(\.workspaceVisualTheme, theme).font(theme.controlFont)
        .frame(width: width).fixedSize(horizontal: false, vertical: true))
    return host.fittingSize.height
}

func luminance(_ colour: NSColor) -> Double {
    let colour = colour.usingColorSpace(.sRGB)!
    let channels = [colour.redComponent, colour.greenComponent, colour.blueComponent].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
    return 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]
}
func contrast(_ a: NSColor, _ b: NSColor) -> Double {
    let x = luminance(a), y = luminance(b)
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}
Task { @MainActor in
    do {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var ratios: [String: Double] = [:]
        var heights: [String: [String: CGFloat]] = [:]
        for dark in [false, true] {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            application.appearance = appearance
            appearance.performAsCurrentDrawingAppearance {
                let background = NSColor(RemileStyle.background)
                for (name, colour) in [("ink", RemileStyle.ink), ("secondary", RemileStyle.secondaryInk), ("accent", RemileStyle.accent)] {
                    let value = contrast(NSColor(colour), background)
                    ratios[(dark ? "dark-" : "light-") + name] = value
                    precondition(value >= 4.5, name + " needs readable small-text contrast")
                }
                for theme in WorkspaceVisualTheme.allCases {
                    let surfaces: [(String, Color)] = [
                        ("canvas", theme.canvas), ("toolbar", theme.toolbar),
                        ("pane", theme.pane), ("field", theme.field), ("surface", theme.surface),
                    ]
                    let appearanceName = dark ? "dark" : "light"
                    for (name, ink, background) in [
                        ("navigation", theme.navigationInk, theme.navigation),
                        ("primary-action", theme.primaryInk, theme.primaryFill),
                    ] {
                        let value = contrast(NSColor(ink), NSColor(background))
                        ratios["\(appearanceName)-\(theme.rawValue)-\(name)"] = value
                        precondition(value >= 4.5, name + " needs readable small-text contrast")
                    }
                    if theme == .pop {
                        let inks: [(String, Color, Color)] = [
                            ("headline", RemilePop.headline, theme.surface),
                            ("home-status", RemilePop.onCobalt, RemilePop.homeCanvas),
                            ("home-new-document", theme.primaryInk, RemileStyle.adaptive(RemilePalette.popCyan)),
                            ("home-pdf-tools", theme.primaryInk, RemileStyle.adaptive(RemilePalette.popRose)),
                        ]
                        for (name, ink, background) in inks {
                            let value = contrast(NSColor(ink), NSColor(background))
                            ratios["\(appearanceName)-Pop-\(name)"] = value
                            precondition(value >= 4.5, name + " needs readable small-text contrast")
                        }
                    }
                    for (surface, background) in surfaces {
                        for (role, colour) in [("ink", theme.ink), ("secondary", theme.secondaryInk), ("accent", theme.accent),
                                               ("success", RemileStyle.success), ("warning", RemileStyle.warning), ("deletion", RemileStyle.deletion)] {
                            let name = "\(theme.rawValue)-\(surface)-\(role)"
                            let value = contrast(NSColor(colour), NSColor(background))
                            ratios[(dark ? "dark-" : "light-") + name] = value
                            precondition(value >= 4.5, name + " needs readable small-text contrast")
                        }
                    }
                    let storageColors: [(String, Color)] = [
                        ("reference", theme == .pop ? RemileStyle.adaptive(RemilePalette.storageReference) : theme.accent),
                        ("overleaf", RemileStyle.success),
                        ("metadata", RemileStyle.adaptive(RemilePalette.storageMetadata)),
                        ("app", RemileStyle.adaptive(RemilePalette.storageApp)),
                    ]
                    for (category, color) in storageColors {
                        let name = "\(appearanceName)-\(theme.rawValue)-storage-\(category)"
                        let value = contrast(NSColor(color), NSColor(theme.field))
                        ratios[name] = value
                        precondition(value >= 3, name + " needs a visible category swatch")
                    }
                }
                for theme in WorkspaceVisualTheme.allCases {
                    let source = TeXEditorTheme.remile.palette(for: theme)
                    for (token, colour) in [("text", source.ink), ("command", source.command), ("comment", source.comment),
                                            ("punctuation", source.punctuation), ("reference", source.reference),
                                            ("external-edit", source.externalEdit)] {
                        let value = contrast(colour, source.background)
                        let name = "\(theme.rawValue)-source-\(token)"
                        ratios[(dark ? "dark-" : "light-") + name] = value
                        precondition(value >= 4.5, name + " needs readable small-text contrast")
                    }
                }
                let paper = TeXEditorTheme.paper.palette(for: .retro)
                let lines = NSColor(RemileStyle.secondaryInk)
                let toolbar = NSColor(RemileStyle.editorBar)
                for (name, ink, surface) in [
                    ("source-line-number", lines, toolbar),
                    ("paper-ink", paper.ink, paper.background),
                    ("paper-command", paper.command, paper.background),
                    ("paper-comment", paper.comment, paper.background),
                    ("paper-punctuation", paper.punctuation, paper.background),
                    ("paper-reference", paper.reference, paper.background),
                    ("paper-external-edit", paper.externalEdit, paper.background),
                    ("primary-action", NSColor(RemileStyle.onAccent), NSColor(RemileStyle.accent)),
                ] {
                    let value = contrast(ink, surface)
                    ratios[(dark ? "dark-" : "light-") + name] = value
                    precondition(value >= 4.5, name + " needs readable small-text contrast")
                }
            }
            let retroHeights = controlHeights(theme: .retro, dark: dark)
            for theme in WorkspaceVisualTheme.allCases {
                let measures = theme == .retro ? retroHeights : controlHeights(theme: theme, dark: dark)
                for (name, height) in retroHeights {
                    precondition(height > 0 && abs(height - measures[name]!) <= 0.5,
                                 "\(theme.rawValue) \(name) shifts vertically from \(height) to \(measures[name]!)")
                }
                precondition(measures["progress rail"] == measures["indeterminate rail"])
                heights[(dark ? "dark-" : "light-") + theme.rawValue.lowercased()] = measures
                precondition(preferenceRowHeight(width: 170, theme: theme) > preferenceRowHeight(width: 480, theme: theme),
                             "A narrow preference row must stack its label and value")
                for compact in [false, true] {
                    let width = compact ? 560.0 : 760.0
                    let host = NSHostingView(rootView: ControlSpecimen(compact: compact)
                        .environment(\.workspaceVisualTheme, theme)
                        .environment(\.colorScheme, dark ? .dark : .light).frame(width: width, height: 464))
                    host.appearance = appearance; host.frame = NSRect(x: 0, y: 0, width: width, height: 464)
                    host.layoutSubtreeIfNeeded()
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let name = [dark ? "dark" : "light", theme.rawValue.lowercased(), compact ? "compact" : "regular"].joined(separator: "-") + ".png"
                    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
                }
                let progress = NSHostingView(rootView: ProgressSpecimen()
                    .environment(\.workspaceVisualTheme, theme)
                    .environment(\.colorScheme, dark ? .dark : .light).frame(width: 500))
                progress.appearance = appearance
                progress.setFrameSize(progress.fittingSize)
                progress.layoutSubtreeIfNeeded()
                let bitmap = progress.bitmapImageRepForCachingDisplay(in: progress.bounds)!
                progress.cacheDisplay(in: progress.bounds, to: bitmap)
                let name = "progress-\(theme.rawValue.lowercased())-\(dark ? "dark" : "light").png"
                try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
            }
        }
        try JSONSerialization.data(withJSONObject: ratios, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("contrast.json"))
        try JSONSerialization.data(withJSONObject: heights, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("control-heights.json"))
        print("\(ratios.count) contrast checks, shared control height checks and \(WorkspaceVisualTheme.allCases.count * 6) component captures passed")
        exit(0)
    } catch { print(error); exit(1) }
}
application.run()
