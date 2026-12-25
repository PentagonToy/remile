import Foundation

/// Bounded source values shared by Git merging, validation and writer identity.
enum OverleafSource {
    static let textLimit = 2_000_000
    enum Failure: LocalizedError, Equatable {
        case invalidIdentity, invalidText, writerBusy, conflict, staleDraft
        var errorDescription: String? {
            switch self {
            case .invalidIdentity: return "The project identity is invalid."
            case .invalidText: return "Sync supports ordinary source text up to 2 MB."
            case .writerBusy: return "This project is already syncing in another window or process."
            case .staleDraft: return "The source changed. Refresh the review before applying this change."
            case .conflict: return "Overlapping edits need review. Both versions are preserved."
            }
        }
    }
    struct Key: Codable, Hashable, Sendable {
        let profile: UUID
        let project: String
        let document: String
        func validate() throws {
            for id in [project, document] {
                guard id.utf8.count == 24 && id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw Failure.invalidIdentity }
            }
        }
    }
    static func validate(_ text: String) throws {
        guard text.utf8.count <= textLimit, !text.unicodeScalars.contains(where: { $0.value < 32 && ![9, 10, 13].contains($0.value) }) else { throw Failure.invalidText }
    }
    /// One bounded replacement, indexed in JavaScript-compatible UTF-16 units.
    struct Edit: Codable, Equatable, Sendable {
        let offset: Int
        let deleted: String
        let inserted: String
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.offset == rhs.offset && SourceDigest.same(lhs.deleted, rhs.deleted) && SourceDigest.same(lhs.inserted, rhs.inserted)
        }
        static func between(_ before: String, _ after: String) throws -> Edit {
            try OverleafSource.validate(before); try OverleafSource.validate(after)
            let a = before.unicodeScalars, b = after.unicodeScalars
            var startA = a.startIndex, startB = b.startIndex, offset = 0
            var endA = a.endIndex, endB = b.endIndex
            while startA < endA, startB < endB {
                let scalar = a[startA]
                guard scalar == b[startB] else { break }
                offset += scalar.value > 0xFFFF ? 2 : 1
                a.formIndex(after: &startA)
                b.formIndex(after: &startB)
            }
            while startA < endA, startB < endB {
                let previousA = a.index(before: endA), previousB = b.index(before: endB)
                guard a[previousA] == b[previousB] else { break }
                endA = previousA
                endB = previousB
            }
            return Edit(offset: offset, deleted: String(a[startA..<endA]), inserted: String(b[startB..<endB]))
        }
    }
}
