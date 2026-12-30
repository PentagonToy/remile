import SwiftUI

/// The editor and app settings present the same preferences.
struct MarkdownSettingsForm: View {
    @AppStorage("markdown.lineNumbers") private var numbers = true
    @AppStorage("markdown.fontSize") private var size = EditorSourceEditing.defaultMarkdownFontSize
    @AppStorage("markdown.spellcheck") private var spelling = true
    @AppStorage("markdown.livePreview") private var live = true
    @AppStorage("markdown.autoPair") private var autoPair = true
    @AppStorage("reader.markdownSerif") private var serif = false
    @AppStorage(ReaderZoom.preference) private var zoom = 100
    var body: some View {
        PreferencePage {
            PreferenceSection("Editor") {
                RemileSettingsStepper(title: "Source text", value: $size, range: 11...32, formatted: "\(Int(size)) pt")
                Toggle("Line numbers", isOn: $numbers)
                Toggle("Check spelling and grammar", isOn: $spelling)
                EditorDictionaryRow()
                Toggle("Pair brackets and math delimiters", isOn: $autoPair)
            }
            PreferenceSection("Preview") {
                Toggle("Live preview", isOn: $live)
                Toggle("Serif text", isOn: $serif)
                Text("Default zoom").font(RemileType.section)
                RemileSegmentedControl(title: "Default zoom", selection: $zoom,
                                       options: [75, 90, 100, 110, 125, 150, 200], label: { "\($0)%" })
            }
        }
    }
}
