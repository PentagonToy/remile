import SwiftUI

struct ReaderSettings: View {
    enum Page: String, CaseIterable {
        case general = "Appearance", writing = "Writing", assistant = "AI"
        case search = "Search", reference = "Reference", pdf = "PDF", markdown = "Markdown", latex = "LaTeX"
        case shortcuts = "Shortcuts", storage = "Storage"

        var symbol: String {
            switch self {
            case .general: "slider.horizontal.3"
            case .writing: "text.cursor"
            case .assistant: "sparkles"
            case .search: "magnifyingglass"
            case .reference: "books.vertical"
            case .pdf: "doc.text"
            case .markdown: "square.and.pencil"
            case .latex: "chevron.left.forwardslash.chevron.right"
            case .shortcuts: "keyboard"
            case .storage: "externaldrive"
            }
        }

        var symbolSize: CGFloat {
            switch self {
            case .latex: 14
            case .assistant, .reference, .shortcuts: 15
            default: RemileSymbol.size
            }
        }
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

    private var sidebarWidth: CGFloat { windowSize.width < 630 ? 142 : 176 }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle("Settings")
                Spacer()
                Button("Done") { if let close { close() } else { dismiss() } }
                    .keyboardShortcut(.cancelAction).focused($doneFocused)
            }
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        navigationGroup("Preferences", [.general, .writing, .assistant])
                        WorkspaceRule()
                        navigationGroup("Workspaces", [.search, .reference, .pdf, .markdown, .latex])
                        WorkspaceRule()
                        navigationGroup("System", [.shortcuts, .storage])
                    }.padding(9)
                }.scrollBounceBehavior(.basedOnSize)
                    .frame(width: sidebarWidth).background(theme.pane)
                WorkspaceRule(vertical: true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(section.rawValue).font(theme.settingsHeadingFont)
                        .frame(minHeight: 24)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 8)
                    content.id(section)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(theme.canvas).smoothScrolling()
            }
        }.font(RemileType.control).buttonStyle(RemileActionStyle()).toggleStyle(RemileSwitchStyle())
            .frame(width: windowSize.width, height: windowSize.height).background(theme.canvas).presentationBackground(theme.canvas)
            .task { if close != nil { doneFocused = true } }
            .remileModal(presented: confirmsDefaultPreferences) { size in restorePreferencesPrompt(width: size.width) }
            .remileModal(presented: historyClear.presented) { size in historyClear.prompt(width: size.width) }
            .remileModal(presented: settingsTransfer.pending != nil) { size in settingsTransfer.prompt(width: size.width) }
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
                PreferenceSection("Language and dictionary") {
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
        case .reference: ReferenceSettings(embedded: true)
        case .pdf: PDFSettingsForm()
        case .markdown: MarkdownSettingsForm()
        case .latex: TeXSettings(project: project ?? windows.active?.texProject, centralSettings: true)
        }
    }

    private var appearanceSettings: some View {
        PreferencePage {
            PreferenceSection("Interface style") { styleChoices }
            PreferenceSection("Display") {
                colorMode
                WorkspaceRule(subdued: true)
                Toggle("Animations", isOn: $animations)
                WorkspaceRule(subdued: true)
                Toggle("Workspace artwork", isOn: $sidebarArtwork)
                WorkspaceRule(subdued: true)
                Toggle("Elastic scrolling", isOn: $elasticScrolling)
            }
            PreferenceSection("Version & updates") { RemileUpdateSettings() }
            PreferenceSection("Preferences") {
                Button("Restore Default Preferences…") { confirmsDefaultPreferences = true }
            }
        }
    }

    private var styleChoices: some View {
        HStack(spacing: 10) {
            ForEach(WorkspaceVisualTheme.allCases, id: \.rawValue) { option in styleChoice(option) }
        }
    }

    private var colorMode: some View {
        HStack {
            Text("Color mode")
            Spacer(minLength: 4)
            RemileSegmentedControl(title: "Color mode", selection: $appearance,
                                   options: ReaderAppearance.allCases.map(\.rawValue), label: { $0 })
                .frame(maxWidth: 220)
        }
    }

    private func styleChoice(_ option: WorkspaceVisualTheme) -> some View {
        let selected = (WorkspaceVisualTheme.stored(workspaceTheme) ?? .defaultTheme) == option
        return Button { workspaceTheme = option.rawValue } label: {
            VStack(alignment: .leading, spacing: 6) {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        if option == .retro { previewStripes }
                        else { SymbolIcon(systemName: "house", pointSize: 13) }
                        Text(option == .retro ? "remile." : "Home").font(option.controlFont.weight(.semibold))
                            .fixedSize(horizontal: true, vertical: false)
                        if option == .retro { previewStripes }
                        else { Spacer() }
                    }.foregroundStyle(option.navigationInk)
                        .padding(.horizontal, 10).frame(height: 27).background(option.navigation)
                    WorkspaceRule(emphasized: true)
                    HStack(spacing: 0) {
                        if option == .retro {
                            VStack(alignment: .leading, spacing: 4) {
                                previewLine(width: 22, retro: true)
                                previewLine(width: 17, retro: true)
                            }.frame(width: 42, height: 38).background(option.pane)
                            WorkspaceRule(vertical: true).frame(height: 38)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            previewLine(width: 48, retro: option == .retro)
                            previewLine(width: 34, retro: option == .retro)
                        }.padding(.leading, 9)
                        Spacer(minLength: 0)
                        if option == .pop {
                            RemileStyle.adaptive(RemilePalette.popCyan)
                                .frame(width: 31, height: 20)
                                .popFrame(radius: 3, depth: 2)
                                .padding(.trailing, 9)
                        } else {
                            RoundedRectangle(cornerRadius: option.controlRadius)
                                .fill(option.primaryFill).frame(width: 27, height: 11).padding(.trailing, 9)
                        }
                    }.frame(height: 38).background(option == .pop ? RemilePop.homeCanvas : option.canvas)
                }
                .environment(\.workspaceVisualTheme, option).accessibilityHidden(true)
                .popFrame(option == .pop, radius: option.controlRadius)
                .clipShape(RoundedRectangle(cornerRadius: option.controlRadius))
                .overlay {
                    if option == .retro {
                        Rectangle().strokeBorder(RemileStyle.ink.opacity(0.28)).allowsHitTesting(false)
                    }
                }
                HStack {
                    Text(option.rawValue).font(option.controlFont.weight(.semibold)).foregroundStyle(option.ink)
                    Spacer()
                    if selected { SymbolIcon(systemName: "checkmark").foregroundStyle(option.accent).accessibilityHidden(true) }
                }
            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(option.field, in: RoundedRectangle(cornerRadius: option.cardRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: option.cardRadius)
                        .strokeBorder(selected ? option.accent : option.ink.opacity(0.20))
                        .allowsHitTesting(false)
                }
        }.buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var previewStripes: some View {
        VStack(spacing: 2) {
            ForEach(0..<3) { _ in Rectangle().fill(RemileStyle.ink.opacity(0.26)).frame(height: 1) }
        }.frame(maxWidth: .infinity)
    }

    private func previewLine(width: CGFloat, retro: Bool) -> some View {
        RoundedRectangle(cornerRadius: retro ? 0 : 1.5)
            .fill(RemileStyle.secondaryInk.opacity(0.62)).frame(width: width, height: 3)
    }

    private func navigationGroup(_ title: String, _ pages: [Page]) -> some View {
        let inset: CGFloat = windowSize.width < 630 ? 5 : 9
        return VStack(alignment: .leading, spacing: 3) {
            Text(title).font(RemileType.small.weight(.medium))
                .foregroundStyle(RemileStyle.secondaryInk).padding(.horizontal, inset)
                .accessibilityAddTraits(.isHeader)
            ForEach(pages, id: \.self) { item in
                Button { section = item } label: {
                    Label {
                        Text(item.rawValue)
                    } icon: {
                        SymbolIcon(systemName: item.symbol, pointSize: item.symbolSize)
                    }.labelStyle(RemileNavigationLabelStyle()).font(theme.controlFont)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, inset).frame(minHeight: 34)
                        .foregroundStyle(section == item ? RemileStyle.accent : RemileStyle.ink)
                        .background(section == item ? RemileStyle.accent.opacity(0.14) : Color.clear,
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
            let size = CGSize(width: min(760, max(1, available.width - 32)),
                              height: min(604, max(1, available.height - 32)))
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
            PreferenceSection("Search boosting") {
                Toggle("Boost search with Apple Intelligence", isOn: $boostingEnabled)
            }
            PreferenceSection("Suggestions") {
                Toggle("Suggest spelling corrections", isOn: $spellingSuggestions)
            }
            PreferenceSection("Search scope") {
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
            PreferenceSection("Page defaults") {
                Text("Paper").font(RemileType.section)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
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
                HStack { Text("Orientation"); Spacer(); RemileSegmentedControl(title: "Orientation", selection: $landscape, options: [false, true], label: { $0 ? "Landscape" : "Portrait" }).frame(width: 220) }
            }
        }
    }
}
