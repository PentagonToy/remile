import Foundation

/// A manual needs a document title, an issuer and an explicit release or edition on its cover.
enum ReferenceManualCover {
    private static let title = regex(#"^\p{L}.{2,140}\b(?:manual|guide|handbook)$"#)
    private static let namedIssuer = regex(#"^(?:published by\s+|(?:publisher|organisation|organization)\s*:\s*)(\p{L}.{1,100})$"#)
    private static let corporateIssuer = regex(#"^(\p{L}[\p{L}\p{N} &.,'’()-]{1,95}(?:,\s*|\s+)(?:Inc\.?|Ltd\.?|Limited|Corporation|Corp\.?|GmbH|LLC|PLC|Foundation))$"#)
    private static let release = regex(#"^(?:release|version|edition)(?:\s*:\s*|\s+)([\p{L}\p{N}][\p{L}\p{N}. -]{0,39})$"#)
    private static let ordinalEdition = regex(#"^((?:\d+(?:st|nd|rd|th)|first|second|third|fourth|fifth)\s+edition)$"#)
    private static let year = regex(#"\b((?:19|20)\d{2})\b"#)
    private static let coverDate = regex(#"^(?:January|February|March|April|May|June|July|August|September|October|November|December)\s+((?:19|20)\d{2})$"#)

    static func fields(in lines: [String]) -> [String: String]? {
        let cover = Array(lines.prefix(35))
        let titles = Set(cover.prefix(12).filter { matches(title, $0) })
        let issuers = Set(cover.compactMap { capture(namedIssuer, $0) ?? capture(corporateIssuer, $0) })
        let editions = Set(cover.compactMap { line in
            capture(release, line).flatMap { $0.contains(where: \.isNumber) ? $0 : nil } ?? capture(ordinalEdition, line)
        })
        guard titles.count == 1, let title = titles.first,
              issuers.count == 1, let issuer = issuers.first,
              editions.count == 1, let edition = editions.first else { return nil }
        let dates = Set(cover.compactMap { capture(coverDate, $0) })
        var fields = ["title": title, "organization": issuer, "edition": edition]
        if dates.count == 1 { fields["year"] = dates.first }
        else if dates.isEmpty { fields["year"] = capture(year, edition) }
        return fields
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }

    private static func matches(_ regex: NSRegularExpression, _ line: String) -> Bool {
        regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    private static func capture(_ regex: NSRegularExpression, _ line: String) -> String? {
        guard let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range(at: 1), in: line) else { return nil }
        return String(line[range])
    }
}
