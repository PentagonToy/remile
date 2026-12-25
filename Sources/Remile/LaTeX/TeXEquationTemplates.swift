import Foundation

struct TeXEquationTemplate: Codable, Equatable, Sendable {
    let name: String
    let source: String

    private static let key = "latex.equationTemplates"
    private static var store: TeXSharedStore<[Self]> {
        TeXSharedStore(storage: StorageLocation.root(), machine: StorageLocation.machineID(), key: "equations")
    }
    private static func local() -> [Self] {
        guard let data = UserDefaults.standard.data(forKey: key), data.count <= 256_000 else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }

    private static func refresh() throws -> TeXSharedStore<[Self]>.Snapshot? {
        let local = local()
        let snapshot = try store.refresh(local: local.isEmpty ? nil : local)
        if let snapshot, snapshot.value != local {
            let data = try JSONEncoder().encode(snapshot.value)
            guard snapshot.value.count <= 40, data.count <= 256_000,
                  snapshot.value.allSatisfy({ $0.name.utf8.count <= 80 && $0.source.utf8.count <= 4096 }) else {
                throw TeXSharedError.unavailable
            }
            UserDefaults.standard.set(data, forKey: key)
        }
        return snapshot
    }
    static func read() -> [Self] {
        do { return try refresh()?.value ?? [] }
        catch { return local() }
    }

    static func save(name: String, source: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 80, !name.contains(where: \.isNewline),
              !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              source.utf8.count <= 4_096 else { return false }
        let current: TeXSharedStore<[Self]>.Snapshot?
        do { current = try refresh() } catch { return false }
        var templates = current?.value ?? []
        templates.removeAll { $0.name == name }
        guard templates.count < 40 else { return false }
        templates.append(Self(name: name, source: source))
        guard let data = try? JSONEncoder().encode(templates), data.count <= 256_000 else { return false }
        guard (try? store.save(templates, expected: current)) != nil else { return false }
        UserDefaults.standard.set(data, forKey: key)
        return true
    }

    static func remove(name: String) throws {
        guard let current = try refresh() else { return }
        let templates = current.value.filter { $0.name != name }
        _ = try store.save(templates, expected: current)
        UserDefaults.standard.set(try JSONEncoder().encode(templates), forKey: key)
    }
}
