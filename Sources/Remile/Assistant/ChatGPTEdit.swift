import Foundation

struct ChatGPTEdit: Decodable {
    let before: String
    let after: String
    let reason: String

    var shortReason: String? {
        guard let line = reason.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces),
              !line.isEmpty, line.count <= 140 else { return nil }
        return line
    }

    static func parse(_ text: String, source: String) throws -> Self {
        try decode(text).validated(in: source)
    }

    static func parseRepair(_ text: String, source: String) throws -> (edit: Self?, nextStep: String?) {
        let reply = try decode(text)
        if reply.before == reply.after { return (nil, reply.shortReason) }
        return (try reply.validated(in: source), nil)
    }

    private static func decode(_ text: String) throws -> Self {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```"), let first = text.firstIndex(of: "\n"), text.hasSuffix("```") { text = String(text[text.index(after: first)..<text.index(text.endIndex, offsetBy: -3)]) }
        guard text.utf8.count <= 160_000, let edit = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)) else { throw ChatGPTIdentity.Failure("Could not read the suggested edit.") }
        return edit
    }

    private func validated(in source: String) throws -> Self {
        guard !before.isEmpty, before != after, reason.count <= 2000,
              source.components(separatedBy: before).count == 2 else { throw ChatGPTIdentity.Failure("Could not match the edit. Nothing changed.") }
        return self
    }
    func applying(to source: String) throws -> String {
        guard source.components(separatedBy: before).count == 2 else { throw ChatGPTIdentity.Failure("The source changed. Request a new suggestion.") }
        return source.replacingOccurrences(of: before, with: after)
    }
}
