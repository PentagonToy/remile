import SwiftUI

struct ReaderSettings: View {
    private enum Category: String, CaseIterable {
        case general = "General", storage = "Storage", assistant = "AI", advanced = "Advanced"

        var symbol: String {
            switch self {
            case .general: "slider.horizontal.3"
            case .storage: "externaldrive"
            case .assistant: "sparkles"
            case .advanced: "gearshape.2"
            }
        }
    }

    private enum AdvancedSection: String, CaseIterable {
        case interface = "Interface", shortcuts = "Shortcuts", search = "Search", pdf = "PDF", markdown = "Markdown", latex = "LaTeX"
    }

    @AppStorage("editor.sidebarArtwork") private var sidebarArtwork = true
    @AppStorage(AnimationPolicy.preference) private var animations = true
    @AppStorage(ReaderScrolling.preference) private var elasticScrolling = true
    @AppStorage(ReaderAppearance.preference) private var appearance = ReaderAppearance.system.rawValue
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorSchemeContrast) private var contrast
    @ObservedObject private var windows = RemileWindows.shared
    @State private var section = Category.general
    @State private var advanced = AdvancedSection.interface
    @State private var confirmsDefaultPreferences = false

    private let sidebarWidth: CGFloat = 142

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Settings").font(RemileType.windowTitle)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 22).padding(.vertical, 16)
                .background(RemileStyle.editorBar)
                .overlay(alignment: .bottom) {
                    if contrast == .increased {
                        Rectangle().fill(RemileStyle.divider(contrast)).frame(height: 1)
                    }
                }
            HStack(spacing: 0) {
                VStack(spacing: 6) {
                    ForEach(Category.allCases, id: \.self) { category($0) }
                    Spacer()
                }.padding(12).frame(width: sidebarWidth).background(RemileStyle.sidebar)
                    .overlay(alignment: .trailing) {
                        if contrast == .increased {
                            Rectangle().fill(RemileStyle.divider(contrast)).frame(width: 1)
                        }
                    }
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(section.rawValue).font(RemileType.heading)
                        Spacer()
                        if section == .advanced {
                            Picker("Options for", selection: $advanced) {
                                ForEach(AdvancedSection.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                            }.labelsHidden().fixedSize()
                        }
                    }.padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 8)
                    content
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(RemileStyle.background).smoothScrolling()
            }.overlay(alignment: .leading) {
                PaneBoundary(leading: RemileStyle.sidebar, trailing: RemileStyle.background)
                    .padding(.leading, sidebarWidth - PaneBoundary.width / 2)
            }
        }.font(RemileType.control).buttonStyle(RemileActionStyle()).toggleStyle(.switch)
            .frame(width: 720, height: 560).background(RemileStyle.background).presentationBackground(RemileStyle.background)
            .alert("Restore default preferences?", isPresented: $confirmsDefaultPreferences) {
                Button("Cancel", role: .cancel) {}
                Button("Restore Defaults") {
                    PortableSettings.restoreDefaults()
                    NotificationCenter.default.post(name: WorkspaceLayout.didRestoreDefaults, object: nil)
                }
            } message: {
                Text("Resets preferences on this Mac. Your files, accounts and storage stay in place.")
            }
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .general:
            Form {
                Section("Appearance") {
                    HStack {
                        Text("Theme")
                        Spacer()
                        RemileSegmentedControl(title: "Theme", selection: $appearance, options: ReaderAppearance.allCases.map(\.rawValue), label: { $0 })
                            .frame(width: 220)
                    }
                }
                Section("Writing") {
                    EditorLanguageSettings()
                    EditorDictionaryRow()
                }
                Section("Version & updates") { RemileUpdateSettings() }
            }.formStyle(.grouped).scrollContentBackground(.hidden)
        case .storage:
            StorageSettings()
        case .assistant:
            Form { Section("AI assistance") { ChatGPTSettings(showsHeading: false) } }
                .formStyle(.grouped).scrollContentBackground(.hidden)
        case .advanced:
            switch advanced {
            case .interface:
                Form {
                    Section("Appearance") {
                        Toggle("Animations", isOn: $animations)
                        Toggle("Workspace artwork", isOn: $sidebarArtwork)
                        Toggle("Elastic scrolling", isOn: $elasticScrolling)
                    }
                    Section("Preferences") {
                        Button("Restore Default Preferences…") { confirmsDefaultPreferences = true }
                    }
                }.formStyle(.grouped).scrollContentBackground(.hidden)
            case .shortcuts: WorkspaceShortcutSettings()
            case .search: LibrarySearchSettings()
            case .pdf: PDFSettingsForm()
            case .markdown: MarkdownSettingsForm()
            case .latex: TeXSettings(project: windows.active?.texProject)
            }
        }
    }

    private func category(_ item: Category) -> some View {
        Button { section = item } label: {
            SymbolLabel(item.rawValue, systemImage: item.symbol).labelStyle(RemileNavigationLabelStyle())
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .foregroundStyle(section == item ? RemileStyle.accent : RemileStyle.ink)
                .background(section == item ? RemileStyle.accent.opacity(0.14) : Color.clear,
                            in: RoundedRectangle(cornerRadius: RemileRadius.control)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(section == item ? .isSelected : [])
    }
}

struct LibrarySearchSettings: View {
    @AppStorage(SearchBoostPolicy.preference) private var boostingEnabled = true
    @AppStorage(SearchQuestion.spellingPreference) private var spellingSuggestions = true
    @AppStorage(SearchScope.bibliographyPreference) private var includeBibliography = false
    var body: some View {
        Form {
            Section("Search boosting") {
                Toggle("Boost search with Apple Intelligence", isOn: $boostingEnabled)
                SettingsHint("Apple Intelligence expands questions on this Mac.")
            }
            Section("Suggestions") {
                Toggle("Suggest spelling corrections", isOn: $spellingSuggestions)
            }
            Section("Search scope") {
                Toggle("Include bibliography matches", isOn: $includeBibliography)
            }
        }.formStyle(.grouped).scrollContentBackground(.hidden).font(RemileType.control)
    }
}

struct PDFSettingsForm: View {
    @AppStorage(PaperSize.preference) private var paper = PaperSize.a4.rawValue
    @AppStorage(PaperSize.landscapePreference) private var landscape = false
    var body: some View {
        Form {
            Section("Page defaults") {
                Picker("Paper", selection: $paper) { ForEach(PaperSize.allCases) { Text($0.rawValue + " · " + $0.dimensions).tag($0.rawValue) } }
                HStack { Text("Orientation"); Spacer(); RemileSegmentedControl(title: "Orientation", selection: $landscape, options: [false, true], label: { $0 ? "Landscape" : "Portrait" }).frame(width: 220) }
                SettingsHint("Used when creating and exporting PDFs.")
            }
        }.formStyle(.grouped).scrollContentBackground(.hidden).font(RemileType.control)
    }
}
