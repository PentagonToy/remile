import SwiftUI

struct ReaderSettings: View {
    enum Page: String, CaseIterable {
        case general = "Appearance", writing = "Writing", assistant = "AI"
        case search = "Search", surf = "Surf", reference = "Reference", pdf = "PDF", markdown = "Markdown", latex = "LaTeX"
        case shortcuts = "Shortcuts", storage = "Storage"

    }

    private let project: TeXProject?
    private let close: (() -> Void)?
    private let windowSize: CGSize
    private let reconnectCopilotCompletion: Bool

    init(initialPage: Page = .general, project: TeXProject? = nil,
         windowSize: CGSize = CGSize(width: 760, height: 604), reconnectCopilotCompletion: Bool = false,
         close: (() -> Void)? = nil) {
        self.project = project
        self.windowSize = windowSize
        self.reconnectCopilotCompletion = reconnectCopilotCompletion
        self.close = close
        _section = State(initialValue: initialPage)
    }

    @AppStorage("editor.sidebarArtwork") private var sidebarArtwork = true
    @AppStorage(AnimationPolicy.preference) private var animations = true
    @AppStorage(ReaderScrolling.preference) private var elasticScrolling = true
    @AppStorage(ReaderAppearance.preference) private var appearance = ReaderAppearance.system.rawValue
    @AppStorage(WorkspaceVisualTheme.preference) private var workspaceTheme = WorkspaceVisualTheme.defaultTheme.rawValue
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var windows = RemileWindows.shared
    @State private var section: Page
    @State private var confirmsDefaultPreferences = false
    @StateObject private var historyClear = AssistantHistoryClear()
    @StateObject private var settingsTransfer = SettingsTransfer()
    @FocusState private var doneFocused: Bool

    private var compact: Bool { windowSize.width < 540 }
    private var sidebarWidth: CGFloat { windowSize.width < 630 ? 142 : 176 }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle("Settings")
                if compact {
                    RemileMenuPicker(title: "Settings section", value: section.rawValue, selection: $section,
                                     options: Page.allCases, label: \.rawValue)
                }
                Spacer(minLength: 0)
                Button {
                    if let close { close() } else { dismiss() }
                } label: {
                    settingsLabel("Done", alignment: .center)
                }.keyboardShortcut(.cancelAction).focused($doneFocused).fixedSize()
            }
            if compact {
                settingsContent
            } else {
                HStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
                            navigationGroup("Preferences", [.general, .writing, .assistant])
                            navigationGroup("Workspaces", [.search, .surf, .reference, .pdf, .markdown, .latex])
                            navigationGroup("System", [.shortcuts, .storage])
                        }
                        .padding(.horizontal, RemileControl.spacing)
                        .padding(.vertical, RemileControl.spacing * 2)
                    }.scrollBounceBehavior(.basedOnSize)
                        .frame(width: sidebarWidth).background(theme.pane)
                    WorkspaceRule(vertical: true)
                    settingsContent
                }
            }
        }.font(theme.controlFont).foregroundStyle(theme.ink).tint(theme.accent)
            .buttonStyle(RemileActionStyle()).toggleStyle(RemileSwitchStyle())
            .frame(width: windowSize.width, height: windowSize.height).background(theme.canvas).presentationBackground(theme.canvas)
            .task { if close != nil { doneFocused = true } }
            .remileModal(presented: confirmsDefaultPreferences) { size in restorePreferencesPrompt(width: size.width) }
            .remileModal(presented: historyClear.presented) { size in historyClear.prompt(width: size.width) }
            .remileModal(presented: settingsTransfer.pending != nil) { size in settingsTransfer.prompt(width: size.width) }
    }

    private var settingsContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !compact {
                WorkspacePageTitle(title: section.rawValue)
                    .padding(.horizontal, RemileDialogSize.margin)
                    .padding(.bottom, RemileControl.spacing)
            }
            content.id(section)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, RemileControl.spacing * 2)
            .background(theme.canvas).smoothScrolling()
    }

    private func restorePreferencesPrompt(width: CGFloat) -> some View {
        RemilePrompt(title: "Restore default preferences?", actionTitle: "Restore Defaults", availableWidth: width,
                     destructive: true, cancel: { confirmsDefaultPreferences = false }, confirm: {
                         PortableSettings.restoreDefaults()
                         NotificationCenter.default.post(name: WorkspaceLayout.didRestoreDefaults, object: nil)
                         confirmsDefaultPreferences = false
                     }) {
            Text("Resets preferences on this Mac.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .general: appearanceSettings
        case .writing:
            PreferencePage {
                PreferenceSection {
                    EditorLanguageSettings()
                    EditorDictionaryRow()
                }
            }
        case .storage: StorageSettings(transfer: settingsTransfer)
        case .assistant:
            ChatGPTSettings(showsHeading: false, reconnectCopilotCompletion: reconnectCopilotCompletion,
                            historyClear: historyClear)
        case .shortcuts: WorkspaceShortcutSettings()
        case .search: LibrarySearchSettings()
        case .surf: SurfSettings()
        case .reference: ReferenceSettings(embedded: true)
        case .pdf: PDFSettingsForm()
        case .markdown: MarkdownSettingsForm()
        case .latex: TeXSettings(project: project ?? windows.active?.texProject, centralSettings: true)
        }
    }

    private var appearanceSettings: some View {
        PreferencePage {
            styleChoices
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Interface style")
            PreferenceSection("Display") {
                colorMode
                Toggle("Animations", isOn: $animations)
                Toggle("Workspace artwork", isOn: $sidebarArtwork)
                Toggle("Elastic scrolling", isOn: $elasticScrolling)
            }
            PreferenceSection("Version & updates") { RemileUpdateSettings() }
            Button { confirmsDefaultPreferences = true } label: {
                settingsLabel("Restore Default Preferences…")
            }.buttonStyle(RemileActionStyle(emphasis: .quiet))
        }
    }

    private func settingsLabel(_ title: String, alignment: Alignment = .leading) -> some View {
        let width = RemileControl.labelWidth(title)
        return Text(title).frame(idealWidth: width, maxWidth: width, alignment: alignment)
    }

    private var styleChoices: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                ForEach(WorkspaceVisualTheme.allCases, id: \.rawValue) { option in
                    styleChoice(option).frame(minWidth: 150)
                }
            }
            VStack(spacing: 10) {
                ForEach(WorkspaceVisualTheme.allCases, id: \.rawValue) { option in styleChoice(option) }
            }
        }
    }

    private var colorMode: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                settingsLabel("Color mode").fixedSize()
                Spacer(minLength: RemileControl.spacing)
                colorModePicker.frame(width: 220)
            }
            VStack(alignment: .leading, spacing: RemileControl.spacing) {
                Text("Color mode")
                colorModePicker.frame(maxWidth: 220)
            }
        }
    }

    private var colorModePicker: some View {
        RemileSegmentedControl(title: "Color mode", selection: $appearance,
                               options: ReaderAppearance.allCases.map(\.rawValue), label: { $0 })
    }

    private func styleChoice(_ option: WorkspaceVisualTheme) -> some View {
        let selected = (WorkspaceVisualTheme.stored(workspaceTheme) ?? .defaultTheme) == option
        let outline = RoundedRectangle(cornerRadius: option.controlRadius)
        return Button { workspaceTheme = option.rawValue } label: {
            VStack(spacing: 0) {
                CoastBanner().environment(\.workspaceVisualTheme, option)
                HStack(spacing: RemileControl.spacing) {
                    Text(option.rawValue).font(option.panelHeadingFont)
                    Spacer(minLength: 0)
                    if selected { SymbolIcon(systemName: "checkmark").accessibilityHidden(true) }
                }
                .foregroundStyle(selected ? option.primaryInk : option.navigationInk)
                .padding(.horizontal, RemileControl.rowSpacing)
                .frame(minHeight: RemileControl.toolHit)
                .background(selected ? option.primaryFill : option.navigation)
            }
            .clipShape(outline)
            .overlay {
                outline.strokeBorder(selected ? theme.ink : theme.ink.opacity(0.35), lineWidth: selected ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .contentShape(outline)
        }
        .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
        .accessibilityIdentifier("appearance.style." + option.rawValue.lowercased())
        .accessibilityLabel(option.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func navigationGroup(_ title: String, _ pages: [Page]) -> some View {
        let inset = RemileControl.spacing
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(RemileType.small.weight(.medium))
                .foregroundStyle(theme.secondaryInk).padding(.horizontal, inset)
                .frame(minHeight: 24)
                .accessibilityAddTraits(.isHeader)
            ForEach(pages, id: \.self) { item in
                Button { section = item } label: {
                    Text(item.rawValue).font(theme.controlFont.weight(section == item ? .semibold : .regular))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, inset).frame(minHeight: RemileControl.toolHit)
                        .foregroundStyle(theme.ink)
                        .background(section == item ? theme.accent.opacity(0.10) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: theme.controlRadius)).contentShape(Rectangle())
                }.buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
                    .accessibilityAddTraits(section == item ? .isSelected : [])
            }
        }
    }
}

extension View {
    func readerSettings(isPresented: Binding<Bool>, initialPage: ReaderSettings.Page = .general,
                        project: TeXProject? = nil, reconnectCopilotCompletion: Bool = false) -> some View {
        remileModal(presented: isPresented.wrappedValue) { available in
            let size = CGSize(width: RemileDialogSize.browser.width(in: available.width),
                              height: RemileDialogSize.browser.height(604, in: available.height))
            ReaderSettings(initialPage: initialPage, project: project, windowSize: size,
                           reconnectCopilotCompletion: reconnectCopilotCompletion) { isPresented.wrappedValue = false }
                .id(initialPage)
        }
    }
}

struct LibrarySearchSettings: View {
    @AppStorage(SearchBoostPolicy.preference) private var boostingEnabled = true
    @AppStorage(SearchQuestion.spellingPreference) private var spellingSuggestions = true
    @AppStorage(SearchScope.bibliographyPreference) private var includeBibliography = false
    var body: some View {
        PreferencePage {
            PreferenceSection {
                Toggle("Boost search with Apple Intelligence", isOn: $boostingEnabled)
                Toggle("Suggest spelling corrections", isOn: $spellingSuggestions)
                Toggle("Include bibliography matches", isOn: $includeBibliography)
            }
        }
    }
}

struct PDFSettingsForm: View {
    @AppStorage(PaperSize.preference) private var paper = PaperSize.a4.rawValue
    @AppStorage(PaperSize.landscapePreference) private var landscape = false
    @Environment(\.workspaceVisualTheme) private var theme
    var body: some View {
        PreferencePage {
            PreferenceSection("Default paper size") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 125, maximum: 220), spacing: 8)], spacing: 8) {
                    ForEach(PaperSize.allCases) { size in
                        Button { paper = size.rawValue } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(size.rawValue).font(RemileType.section)
                                    Spacer(minLength: 0)
                                    if paper == size.rawValue { SymbolIcon(systemName: "checkmark", pointSize: RemileSymbol.detailSize) }
                                }
                                Text(size.dimensions).font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(7)
                                .background(paper == size.rawValue ? RemileStyle.accent.opacity(0.14) : RemileStyle.surface,
                                            in: RoundedRectangle(cornerRadius: theme.controlRadius))
                        }.buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
                            .accessibilityAddTraits(paper == size.rawValue ? .isSelected : [])
                    }
                }
                LabeledContent("Orientation") {
                    RemileSegmentedControl(title: "Orientation", selection: $landscape, options: [false, true],
                                           label: { $0 ? "Landscape" : "Portrait" }).frame(width: 220)
                }
            }
        }
    }
}
