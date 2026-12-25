import Foundation

/// Validated text snapshots and the single operation awaiting server confirmation.
enum OverleafLive {
    typealias Key = OverleafSource.Key
    typealias Edit = OverleafSource.Edit
    enum Failure: LocalizedError {
        case staleSnapshot, invalidCheckpoint
        var errorDescription: String? {
            switch self {
            case .staleSnapshot: return "Overleaf’s document version changed. Reconnect to check the latest source."
            case .invalidCheckpoint: return "WebSocket recovery needs review. Your local work is kept."
            }
        }
    }
    struct Snapshot: Codable, Equatable, Sendable {
        let version: Int
        let text: String
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.version == rhs.version && SourceDigest.same(lhs.text, rhs.text)
        }
        func validate() throws {
            guard version >= 0, version < Int.max else { throw Failure.staleSnapshot }
            try OverleafSource.validate(text)
        }
    }
    struct Submission: Codable, Equatable, Sendable {
        let key: Key
        let baseVersion: Int
        let edit: Edit
        let after: String
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.key == rhs.key && lhs.baseVersion == rhs.baseVersion && lhs.edit == rhs.edit
                && SourceDigest.same(lhs.after, rhs.after)
        }
    }
    struct Checkpoint: Codable, Equatable, Sendable {
        let schemaVersion: Int
        let key: Key
        let base: Snapshot
        let local: String
        let inFlight: Submission?
        let path: String?

        private enum CodingKeys: String, CodingKey { case schemaVersion, key, base, local, inFlight, path }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.schemaVersion == rhs.schemaVersion && lhs.key == rhs.key && lhs.base == rhs.base
                && lhs.inFlight == rhs.inFlight && lhs.path == rhs.path && SourceDigest.same(lhs.local, rhs.local)
        }

        init(schemaVersion: Int = 2, key: Key, base: Snapshot, local: String, inFlight: Submission?, path: String? = nil) {
            self.schemaVersion = schemaVersion
            self.key = key
            self.base = base
            self.local = local
            self.inFlight = inFlight
            self.path = path
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
            key = try values.decode(Key.self, forKey: .key)
            base = try values.decode(Snapshot.self, forKey: .base)
            inFlight = try values.decodeIfPresent(Submission.self, forKey: .inFlight)
            path = try values.decodeIfPresent(String.self, forKey: .path)
            if schemaVersion == 1 { local = try values.decode(String.self, forKey: .local) }
            else { local = try values.decodeIfPresent(String.self, forKey: .local) ?? inFlight?.after ?? base.text }
        }

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(schemaVersion, forKey: .schemaVersion)
            try values.encode(key, forKey: .key)
            try values.encode(base, forKey: .base)
            try values.encodeIfPresent(inFlight, forKey: .inFlight)
            try values.encodeIfPresent(path, forKey: .path)
            // The confirmed source and a pending submission already carry their own text.
            if schemaVersion == 1 || !SourceDigest.same(local, inFlight?.after ?? base.text) { try values.encode(local, forKey: .local) }
        }

        func validate() throws {
            guard schemaVersion == 1 || schemaVersion == 2 else { throw Failure.invalidCheckpoint }
            try key.validate(); try base.validate(); try OverleafSource.validate(local)
            if let path, !OverleafSourceFiles.validPath(path) || !OverleafSourceFiles.source(path) { throw Failure.invalidCheckpoint }
            if let inFlight {
                guard inFlight.key == key, inFlight.baseVersion == base.version,
                      inFlight.edit == (try Edit.between(base.text, inFlight.after)) else { throw Failure.invalidCheckpoint }
            }
        }
    }
    struct State: Sendable {
        let key: Key
        let base: Snapshot
        private(set) var local: String
        private(set) var inFlight: Submission?
        func checkpoint(for path: String? = nil) -> Checkpoint {
            .init(key: key, base: base, local: local, inFlight: inFlight, path: path)
        }
        init(key: Key, base: Snapshot, local: String) throws {
            try key.validate(); try base.validate(); try OverleafSource.validate(local)
            self.key = key; self.base = base; self.local = local
        }
        mutating func submission(for text: String) throws -> Submission? {
            guard inFlight == nil, !SourceDigest.same(text, base.text) else { return nil }
            let operation = Submission(key: key, baseVersion: base.version, edit: try Edit.between(base.text, text), after: text)
            local = text; inFlight = operation
            return operation
        }
    }
}
