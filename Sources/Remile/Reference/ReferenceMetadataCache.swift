import Foundation

actor ReferenceMetadataCache {
    static let shared = ReferenceMetadataCache()

    enum Key: Hashable {
        case doi(String)
        case isbn(String)
        case pii(String)
        case arxiv(String)
        case title(String)
        case abstract(String)
    }

    private var entries: [Key: (record: ReferenceRecord, expires: ContinuousClock.Instant)] = [:]

    func record(for key: Key) -> ReferenceRecord? {
        guard let entry = entries[key], entry.expires > .now else { return nil }
        return entry.record
    }

    func store(_ record: ReferenceRecord, for key: Key) {
        let now = ContinuousClock.now
        entries = entries.filter { $0.value.expires > now }
        if entries[key] == nil, entries.count >= 128,
           let oldest = entries.min(by: { $0.value.expires < $1.value.expires })?.key {
            entries.removeValue(forKey: oldest)
        }
        entries[key] = (record, now.advanced(by: .seconds(600)))
    }
}
