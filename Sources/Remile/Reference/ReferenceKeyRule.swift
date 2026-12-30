import Foundation

enum ReferenceKeyRule: String, Codable, CaseIterable, Sendable {
    case surnameYearWord, surnameYearTwoWords, surnameYear
    static let preference = "reference.keyRule"
    static var current: Self { Self(rawValue: UserDefaults.standard.string(forKey: preference) ?? "") ?? .surnameYearWord }
    var label: String {
        switch self {
        case .surnameYearWord: return "Surname · Year · Title"
        case .surnameYearTwoWords: return "Surname · Year · Two title words"
        case .surnameYear: return "Surname · Year"
        }
    }
    var example: String {
        var reference = ReferenceRecord()
        reference.fields = ["author": "Toy, Pentagon", "year": "2026", "title": "Filter Methods"]
        return key(for: reference)
    }
    func provisionalReplacement(for record: ReferenceRecord) -> String? {
        guard record.citationKeyLocked != true, record.citationKeyManuallySet != true,
              record.originalKey == nil, record.remarkable == nil, record.zotero == nil,
              !record.contributors.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              record.usesEditors || !ReferencePDFMetadata.unreliableAuthor(record.authors, title: record.title),
              record.year.range(of: #"^[0-9]{4}$"#, options: .regularExpression) != nil else { return nil }
        let parts = record.key.split(separator: "_", maxSplits: 2)
        guard parts.count >= 2, parts[0] == "Reference" || parts[1] == "nd" else { return nil }
        let replacement = key(for: record)
        let prefix = replacement + "_"
        let suffix = record.key.hasPrefix(prefix) ? Int(record.key.dropFirst(prefix.count)) : nil
        return replacement == record.key || (suffix ?? 0) >= 2 ? nil : replacement
    }

    func key(for record: ReferenceRecord) -> String {
        let author = ReferenceText.authors(record.contributors).first ?? ""
        let family = author.contains(",") ? author.components(separatedBy: ",")[0] : author.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
        let issuer = record.fields["organization"] ?? record.fields["publisher"] ?? ""
        let issuerName = issuer.components(separatedBy: ",")[0]
        let name = family.isEmpty && ReferenceKind.classify(record) == .manual ? issuerName : family
        let surname = Self.parts(name).joined()
        let year = Self.parts(record.year).joined()
        var components = [surname.isEmpty ? "Reference" : surname, year.isEmpty ? "nd" : year]
        if self != .surnameYear {
            let words = Self.titleWords(record.fields["title"] ?? "")
            components += words.prefix(self == .surnameYearTwoWords ? 2 : 1)
        }
        return String(components.joined(separator: "_").prefix(140))
    }
    private static func titleWords(_ title: String) -> [String] {
        let words = parts(title)
        if words.count > 1, words[0].lowercased() == "a", ["priori", "posteriori"].contains(words[1].lowercased()) {
            return ["A" + words[1].prefix(1).uppercased() + words[1].dropFirst()] + words.dropFirst(2)
        }
        if words.count > 1, ["a", "an", "the"].contains(words[0].lowercased()) { return Array(words.dropFirst()) }
        return words
    }
    private static func parts(_ source: String) -> [String] {
        let stripped = source.replacingOccurrences(of: #"\\[A-Za-z]+"#, with: "", options: .regularExpression)
        let latin = (stripped.applyingTransform(.toLatin, reverse: false) ?? stripped).folding(options: [.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return latin.components(separatedBy: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789").inverted).filter { !$0.isEmpty }
    }
}
