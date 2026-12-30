import Foundation
import SwiftUI

struct EditorDictionary {
    static let preference = "editor.personalDictionary"
    private static let wordPattern = try! NSRegularExpression(
        pattern: #"[\p{L}\p{M}\p{N}]+(?:[-‐‑'’][\p{L}\p{M}\p{N}]+)*"#
    )
    let words: [String]
    private let keys: Set<String>

    static var current: Self { Self(UserDefaults.standard.string(forKey: preference) ?? "") }

    init(_ stored: String) {
        words = stored.split(separator: "\n").map(String.init)
        keys = Set(words.map(Self.key))
    }

    static func key(_ word: String) -> String {
        word.precomposedStringWithCanonicalMapping.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‐", with: "-")
            .replacingOccurrences(of: "‑", with: "-")
    }

    static func term(_ text: String) -> String? {
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(word.startIndex..., in: word)
        guard (1...128).contains(range.length), word.contains(where: \.isLetter),
              wordPattern.firstMatch(in: word, range: range)?.range == range else { return nil }
        return word
    }

    func adding(_ text: String) -> String? {
        guard let word = Self.term(text), !keys.contains(Self.key(word)) else { return nil }
        return (words + [word]).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.joined(separator: "\n")
    }

    private func containsTerm(_ key: String) -> Bool {
        if keys.contains(key) { return true }
        guard key.hasSuffix("s") else { return false }

        if key.hasSuffix("ies") {
            let stem = key.dropLast(3)
            if let last = stem.last, Self.consonants.contains(last), keys.contains(String(stem) + "y") { return true }
        }
        let stem = key.dropLast()
        if stem.hasSuffix("e") {
            let singular = stem.dropLast()
            if Self.takesES(singular), keys.contains(String(singular)) { return true }
        }
        guard stem.last?.isLetter == true, !Self.takesES(stem) else { return false }
        if stem.hasSuffix("y"), let last = stem.dropLast().last, Self.consonants.contains(last) { return false }
        return keys.contains(String(stem))
    }

    private static let consonants = Set("bcdfghjklmnpqrstvwxyz")

    private static func takesES(_ word: Substring) -> Bool {
        word.hasSuffix("s") || word.hasSuffix("x") || word.hasSuffix("z") || word.hasSuffix("ch") || word.hasSuffix("sh")
    }

    func protects(_ range: NSRange, in source: NSString) -> Bool {
        guard !keys.isEmpty, range.location != NSNotFound, (1...128).contains(range.length),
              range.location <= source.length, range.length <= source.length - range.location else { return false }
        let start = max(0, range.location - 128), end = min(source.length, NSMaxRange(range) + 128)
        let context = source.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        let excerpt = source.substring(with: context)
        let isDash: (unichar) -> Bool = { [0x2D, 0x2010, 0x2011].contains($0) }
        let knownSelection = containsTerm(Self.key(source.substring(with: range)))
        return Self.wordPattern.matches(in: excerpt, range: NSRange(location: 0, length: context.length)).contains { match in
            let token = NSRange(location: context.location + match.range.location, length: match.range.length)
            guard token.location <= range.location, NSMaxRange(token) >= NSMaxRange(range) else { return false }
            if containsTerm(Self.key(source.substring(with: token))) { return true }
            return knownSelection
                && (token.location == range.location || isDash(source.character(at: range.location - 1)))
                && (NSMaxRange(token) == NSMaxRange(range) || isDash(source.character(at: NSMaxRange(range))))
        }
    }

    func checkingResults(_ results: [NSTextCheckingResult], in source: NSString) -> [NSTextCheckingResult] {
        guard !keys.isEmpty else { return results }
        return results.compactMap { result in
            if result.resultType == .spelling { return protects(result.range, in: source) ? nil : result }
            guard result.resultType == .grammar, let details = result.grammarDetails else { return result }
            let remaining = details.filter { detail in
                guard let range = (detail[NSGrammarRange] as? NSValue)?.rangeValue else { return true }
                return !protects(NSRange(location: result.range.location + range.location, length: range.length), in: source)
            }
            if remaining.count == details.count { return result }
            return remaining.isEmpty ? nil : NSTextCheckingResult.grammarCheckingResult(range: result.range, details: remaining)
        }
    }

    func terms(in source: String) -> [String] {
        guard !keys.isEmpty else { return [] }
        let text = source as NSString
        return Self.wordPattern.matches(in: source, range: NSRange(location: 0, length: text.length))
            .map { text.substring(with: $0.range) }
            .filter { word in
                let key = Self.key(word)
                return containsTerm(key) || key.split(separator: "-").contains { containsTerm(String($0)) }
            }
    }
}

struct EditorDictionaryRow: View {
    @State private var showsDictionary = false

    var body: some View {
        HStack {
            Text("Personal Dictionary")
            Spacer()
            Button("Edit…") {
                EditorDictionaryStore.shared.refresh()
                showsDictionary = true
            }
            .accessibilityLabel("Edit Personal Dictionary")
        }
        .remileSheet(isPresented: $showsDictionary) { EditorDictionarySettings() }
    }
}

struct EditorDictionarySettings: View {
    @Environment(\.workspaceVisualTheme) private var theme
    @AppStorage(EditorDictionary.preference) private var stored = ""
    @RemileDismiss private var dismiss
    @State private var draft = ""
    @FocusState private var draftFocused: Bool

    var body: some View {
        let dictionary = EditorDictionary(stored)
        let updated = dictionary.adding(draft)
        VStack(alignment: .leading, spacing: 14) {
            Text("Personal dictionary").font(theme.dialogHeadingFont).accessibilityAddTraits(.isHeader)
            Text("Saved automatically.")
                .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
            HStack {
                TextField("Add a term", text: $draft)
                    .focused($draftFocused)
                    .modifier(PreferenceFieldStyle(focused: draftFocused))
                    .onSubmit {
                        if updated != nil { EditorDictionaryStore.shared.change(draft); draft = "" }
                    }
                Button("Add") { if updated != nil { EditorDictionaryStore.shared.change(draft); draft = "" } }
                    .buttonStyle(RemileActionStyle(emphasis: .primary))
                    .disabled(updated == nil)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if dictionary.words.isEmpty {
                        Text("No terms saved").font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                    }
                    ForEach(dictionary.words, id: \.self) { word in
                        HStack {
                            Text(word).textSelection(.enabled)
                            Spacer()
                            Button {
                                EditorDictionaryStore.shared.change(word, remove: true)
                            } label: { SymbolIcon(systemName: "minus.circle") }
                                .buttonStyle(RemileCompactToolStyle())
                                .accessibilityLabel("Remove " + word)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).remileDialogSize(.form, height: 340)
        .font(theme.controlFont).buttonStyle(RemileActionStyle()).background(theme.surface)
    }
}
