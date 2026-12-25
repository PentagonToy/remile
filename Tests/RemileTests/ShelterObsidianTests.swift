import XCTest
@testable import Remile

final class ShelterObsidianTests: XCTestCase {
    func testNewVaultReceivesShelterAndExistingVaultStaysAuthoritative() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let local = root.appendingPathComponent("Local")
        let source = local.appendingPathComponent(StorageLocation.shelterFolder)
        let vault = root.appendingPathComponent("Research")
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: source.appendingPathComponent("Methods"), withIntermediateDirectories: true)
        try files.createDirectory(at: vault, withIntermediateDirectories: true)
        let original = source.appendingPathComponent("Methods/Filtering.md")
        try "First version".write(to: original, atomically: true, encoding: .utf8)

        let suite = "remile.test.obsidian." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(local.path, forKey: StorageLocation.preference)
        let linked = try ShelterStorage.prepareLink(to: vault, defaults: defaults)
        defaults.set(linked.path, forKey: ShelterStorage.vaultPreference)
        try ShelterStorage.requireAvailable(defaults: defaults)
        let folder = ShelterStorage.folder(defaults: defaults)
        let marker = folder.appendingPathComponent(ShelterStorage.markerName)
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "This folder is managed by remile Shelter.\n")
        XCTAssertEqual(try marker.resourceValues(forKeys: [.isHiddenKey]).isHidden, true)
        var attributes = URLResourceValues()
        attributes.isHidden = false
        var downloadedMarker = marker
        try downloadedMarker.setResourceValues(attributes)
        let shared = folder.appendingPathComponent("Methods/Filtering.md")
        XCTAssertEqual(try ShelterVault.list(in: folder, excludingVaultMarker: true).notes.map(\.url.path), [shared.path])
        XCTAssertEqual(try String(contentsOf: shared, encoding: .utf8), "First version")
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "First version")

        try "Edited in Obsidian".write(to: shared, atomically: true, encoding: .utf8)
        defaults.removeObject(forKey: ShelterStorage.vaultPreference)
        _ = try ShelterStorage.prepareLink(to: vault, defaults: defaults)
        XCTAssertEqual(try String(contentsOf: shared, encoding: .utf8), "Edited in Obsidian")
        XCTAssertEqual(ShelterStorage.folder(defaults: defaults).path, source.path)
    }

    func testExistingFolderNeedsAValidMarkerBeforeShelterCanUseIt() throws {
        let files = FileManager.default
        let vault = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let existing = vault.appendingPathComponent("remile")
        let note = existing.appendingPathComponent("Personal.md")
        let marker = existing.appendingPathComponent(ShelterStorage.markerName)
        defer { try? files.removeItem(at: vault) }
        try files.createDirectory(at: existing, withIntermediateDirectories: true)
        try "My own note".write(to: note, atomically: true, encoding: .utf8)

        let suite = "remile.test.obsidian." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertThrowsError(try ShelterStorage.prepareLink(to: vault, defaults: defaults))
        XCTAssertFalse(files.fileExists(atPath: marker.path))
        defaults.set(vault.path, forKey: ShelterStorage.vaultPreference)
        XCTAssertThrowsError(try ShelterStorage.requireAvailable(defaults: defaults))

        let text = "This folder is managed by remile Shelter.\n"
        try text.lowercased().write(to: marker, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ShelterStorage.prepareLink(to: vault, defaults: defaults))
        XCTAssertThrowsError(try ShelterStorage.requireAvailable(defaults: defaults))
        try files.removeItem(at: marker)
        let downloaded = vault.appendingPathComponent("Downloaded marker.md")
        try text.write(to: downloaded, atomically: true, encoding: .utf8)
        try files.createSymbolicLink(at: marker, withDestinationURL: downloaded)
        XCTAssertThrowsError(try ShelterStorage.requireAvailable(defaults: defaults))
        try files.removeItem(at: marker)
        try files.moveItem(at: downloaded, to: marker)
        try ShelterStorage.requireAvailable(defaults: defaults)
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "My own note")
    }

    func testVaultSuggestionsPreferTheOpenVaultAndSkipMissingPaths() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let open = root.appendingPathComponent("Open")
        let recent = root.appendingPathComponent("Recent")
        let registry = root.appendingPathComponent("obsidian.json")
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: open, withIntermediateDirectories: true)
        try files.createDirectory(at: recent, withIntermediateDirectories: true)
        try files.createDirectory(at: recent.appendingPathComponent(".obsidian"), withIntermediateDirectories: false)
        let data = try JSONSerialization.data(withJSONObject: [
            "vaults": [
                "current": ["path": open.path, "ts": 10, "open": true],
                "recent": ["path": recent.path, "ts": 20],
                "missing": ["path": root.appendingPathComponent("Offline").path, "ts": 30, "open": true]
            ]
        ])
        try data.write(to: registry)
        XCTAssertEqual(ObsidianVaultDiscovery.suggestedVault(registry: registry, fallbackParents: [root])?.path, open.path)

        try files.removeItem(at: registry)
        let fallback = ObsidianVaultDiscovery.suggestedVault(registry: registry, fallbackParents: [root])
        XCTAssertEqual(fallback?.standardizedFileURL.path, recent.standardizedFileURL.path)
    }
}
