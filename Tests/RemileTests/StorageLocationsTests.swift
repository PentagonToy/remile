import Foundation
import SQLite3
import SwiftUI
import XCTest
@testable import Remile

final class StorageLocationsTests: XCTestCase {
    @MainActor func testStorageFormRendersAtSettingsWidth() throws {
        _ = NSApplication.shared
        let previous = NSApp.appearance
        defer { NSApp.appearance = previous }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let frame = NSRect(x: 0, y: 0, width: 540, height: 460)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSApp.appearance
        let view = NSHostingView(rootView: StorageSettings().background(RemileStyle.background).environment(\.colorScheme, .dark))
        window.contentView = view
        view.frame = frame
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let capture = ProcessInfo.processInfo.environment["REMILE_STORAGE_CAPTURE"] {
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: capture))
        }
    }

    func testStorageAndReferenceChangeIndependently() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "remile.test.storage." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = directory.appendingPathComponent("first")
        let library = first.appendingPathComponent("Reference")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let catalogue = Data(#"{"schema":1,"records":[]}"#.utf8)
        try catalogue.write(to: library.appendingPathComponent("library.json"))
        try Data(#"{"schema":1}"#.utf8).write(to: first.appendingPathComponent("remile-storage.json"))
        defaults.set(first.path, forKey: StorageLocation.preference)
        defaults.set(library.path, forKey: StoragePaths.referencePreference)

        let machine = StorageLocation.machineID(defaults: defaults)
        let legacyIndex = try XCTUnwrap(StorageLocation.legacySharedSearch(defaults: defaults))
        try FileManager.default.createDirectory(at: legacyIndex.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: legacyIndex)
        let marksPath = StorageLocation.overleafMarksFolder + "/" + machine
        let marks = first.appendingPathComponent(marksPath)
        try FileManager.default.createDirectory(at: marks, withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: marks.appendingPathComponent("marker"))
        let note = try ShelterVault.create(in: first.appendingPathComponent(StorageLocation.shelterFolder))
        try Data("Shared note".utf8).write(to: note)
        let second = directory.appendingPathComponent("second")
        try StoragePaths.scheduleStorage(second, defaults: defaults)
        XCTAssertEqual(StorageLocation.root(defaults: defaults).path, first.path)
        try StoragePaths.applyPendingStorage(defaults: defaults)
        XCTAssertNil(defaults.string(forKey: StorageLocation.pendingPreference))
        XCTAssertEqual(StoragePaths.reference(defaults: defaults).path, library.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyIndex.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.appendingPathComponent("Search").path))
        XCTAssertEqual(try Data(contentsOf: second.appendingPathComponent(marksPath + "/marker")), Data("fixture".utf8))
        XCTAssertEqual(try Data(contentsOf: second.appendingPathComponent(StorageLocation.shelterFolder + "/" + note.lastPathComponent)),
                       Data("Shared note".utf8))

        try StoragePaths.scheduleReference(directory, opening: false, defaults: defaults)
        try StoragePaths.applyPendingReference(defaults: defaults)
        let moved = directory.appendingPathComponent("remile-reference")
        XCTAssertEqual(StoragePaths.reference(defaults: defaults).path, moved.path)
        XCTAssertEqual(StorageLocation.root(defaults: defaults).path, second.path)
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("library.json")), catalogue)
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent("library.json")), catalogue)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent("relocated.json").path))

        try StoragePaths.scheduleReference(library, opening: true, defaults: defaults)
        try StoragePaths.applyPendingReference(defaults: defaults)
        XCTAssertFalse(StoragePaths.isReadOnly(library, defaults: defaults))
        defaults.set(library.path, forKey: StoragePaths.readOnlyPreference)
        XCTAssertEqual(StorageLocation.root(defaults: defaults).path, second.path)

        try StoragePaths.scheduleFolder(directory, opening: false, defaults: defaults)
        try StoragePaths.applyPendingFolder(defaults: defaults)
        let unified = directory.appendingPathComponent("remile")
        let currentLibrary = StoragePaths.reference(defaults: defaults)
        let currentStorage = StorageLocation.root(defaults: defaults)
        XCTAssertEqual(StoragePaths.commonFolder(storage: currentStorage, reference: currentLibrary)?.path, unified.path)
        XCTAssertEqual(try Data(contentsOf: currentStorage.appendingPathComponent(marksPath + "/marker")), Data("fixture".utf8))
        XCTAssertEqual(try Data(contentsOf: currentLibrary.appendingPathComponent("library.json")), catalogue)
        XCTAssertTrue(StoragePaths.isReadOnly(currentLibrary, defaults: defaults))

        defaults.set(first.path, forKey: StorageLocation.preference)
        defaults.set(library.path, forKey: StoragePaths.referencePreference)
        try StoragePaths.scheduleFolder(unified, opening: true, defaults: defaults)
        try StoragePaths.applyPendingFolder(defaults: defaults)
        XCTAssertEqual(StoragePaths.reference(defaults: defaults).path, currentLibrary.path)
        XCTAssertTrue(StoragePaths.isReadOnly(currentLibrary, defaults: defaults))
    }

    func testUnavailableStorageLeavesTheConfiguredLocationAndOtherFoldersIntact() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "remile.test.storage." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let configured = directory.appendingPathComponent("Configured")
        let unrelated = directory.appendingPathComponent("Unrelated")
        let unavailable = directory.appendingPathComponent("Missing drive/remile-storage")
        try FileManager.default.createDirectory(at: configured, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: true)
        try Data(#"{"schema":1}"#.utf8).write(to: configured.appendingPathComponent("remile-storage.json"))
        defaults.set(configured.path, forKey: StorageLocation.preference)

        XCTAssertThrowsError(try StoragePaths.scheduleStorage(unrelated, defaults: defaults))
        XCTAssertNil(defaults.string(forKey: StorageLocation.pendingPreference))
        try StoragePaths.scheduleStorage(unavailable, defaults: defaults)
        XCTAssertThrowsError(try StoragePaths.applyPendingStorage(defaults: defaults))
        XCTAssertEqual(StorageLocation.root(defaults: defaults).path, configured.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: unavailable.path))

        try FileManager.default.moveItem(at: configured, to: directory.appendingPathComponent("Disconnected"))
        XCTAssertThrowsError(try StorageLocation.requireAvailable(defaults: defaults))
        XCTAssertFalse(FileManager.default.fileExists(atPath: configured.path))
    }

    func testOpeningSharedFolderWaitsForReadableCatalogue() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = folder.appendingPathComponent("remile-storage")
        let library = folder.appendingPathComponent("remile-reference")
        let catalogue = library.appendingPathComponent("library.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data(#"{"schema":1}"#.utf8).write(to: storage.appendingPathComponent("remile-storage.json"))
        try Data().write(to: catalogue)
        let suite = "remile.test.storage." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertThrowsError(try StoragePaths.scheduleFolder(folder, opening: true, defaults: defaults)) {
            XCTAssertTrue($0.localizedDescription.contains("library.json"))
        }
        XCTAssertNil(defaults.data(forKey: StoragePaths.pendingFolder))
        try Data(#"{"schema":1,"records":[]}"#.utf8).write(to: catalogue)
        try StoragePaths.scheduleFolder(folder, opening: true, defaults: defaults)
        XCTAssertNotNil(defaults.data(forKey: StoragePaths.pendingFolder))
        try StoragePaths.applyPendingFolder(defaults: defaults)
        XCTAssertEqual(StoragePaths.reference(defaults: defaults), library.resolvingSymlinksInPath())
        XCTAssertFalse(StoragePaths.isReadOnly(StoragePaths.reference(defaults: defaults), defaults: defaults))
    }

    func testICloudConnectsExistingStorageWithoutWaitingForRelaunch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let shared = root.appendingPathComponent("remile")
        let storage = shared.appendingPathComponent("remile-storage")
        let library = shared.appendingPathComponent("remile-reference")
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"schema":1}"#.utf8).write(to: storage.appendingPathComponent("remile-storage.json"))
        try Data(#"{"schema":1,"records":[]}"#.utf8).write(to: library.appendingPathComponent("library.json"))
        let suite = "remile.test.storage." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        try StoragePaths.useICloudDrive(root, defaults: defaults)
        XCTAssertNil(defaults.data(forKey: StoragePaths.pendingFolder))
        try StoragePaths.useICloudDrive(root, defaults: defaults)
        XCTAssertEqual(StoragePaths.reference(defaults: defaults), library.resolvingSymlinksInPath())
        XCTAssertFalse(StoragePaths.isReadOnly(StoragePaths.reference(defaults: defaults), defaults: defaults))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.appendingPathComponent("Search").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.appendingPathComponent("Documents").path))
    }

    func testICloudCreatesStorageAndKeepsTheOriginalReferenceCatalogue() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let local = root.appendingPathComponent("Local")
        let reference = local.appendingPathComponent("Reference")
        let drive = root.appendingPathComponent("Cloud")
        let suite = "remile.test.storage." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: reference, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        let records = Data(#"{"schema":1,"records":[]}"#.utf8)
        try records.write(to: reference.appendingPathComponent("library.json"))
        try Data(#"{"schema":1}"#.utf8).write(to: local.appendingPathComponent("remile-storage.json"))
        defaults.set(local.path, forKey: StorageLocation.preference)
        defaults.set(reference.path, forKey: StoragePaths.referencePreference)

        try StoragePaths.useICloudDrive(drive, defaults: defaults)
        let shared = drive.appendingPathComponent("remile").resolvingSymlinksInPath()
        let current = StoragePaths.reference(defaults: defaults)
        XCTAssertEqual(current.path, shared.appendingPathComponent("remile-reference").path)
        XCTAssertEqual(try Data(contentsOf: current.appendingPathComponent("library.json")), records)
        XCTAssertEqual(try Data(contentsOf: reference.appendingPathComponent("library.json")), records)
        XCTAssertFalse(StoragePaths.isReadOnly(current, defaults: defaults))
        XCTAssertNil(defaults.data(forKey: StoragePaths.pendingFolder))
    }

    @MainActor func testICloudSetupRendersInBothAppearances() throws {
        _ = NSApplication.shared
        for dark in [false, true] {
            let view = NSHostingView(rootView: StorageSetup(iCloud: FileManager.default.temporaryDirectory)
                .environment(\.colorScheme, dark ? .dark : .light))
            let frame = NSRect(origin: .zero, size: view.fittingSize)
            let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = view
            view.frame = frame
            view.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if let capture = ProcessInfo.processInfo.environment["REMILE_STORAGE_SETUP_CAPTURES"] {
                let name = dark ? "storage-setup-dark.png" : "storage-setup-light.png"
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: capture).appendingPathComponent(name))
            }
        }
    }

    func testSearchMigrationCopiesWALToLocalStorageWithoutChangingTheSharedCopy() throws {
        XCTAssertTrue(StorageLocation.search.path.hasPrefix(StorageLocation.support.path + "/"))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "remile.test.storage." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set(root.appendingPathComponent("Cloud").path, forKey: StorageLocation.preference)
        _ = StorageLocation.machineID(defaults: defaults)
        let source = try XCTUnwrap(StorageLocation.legacySharedSearch(defaults: defaults))
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        var writer: OpaquePointer?
        XCTAssertEqual(sqlite3_open(source.path, &writer), SQLITE_OK)
        defer { sqlite3_close(writer) }
        XCTAssertEqual(sqlite3_exec(writer, "PRAGMA journal_mode=WAL; CREATE TABLE sample(value); INSERT INTO sample VALUES(42);", nil, nil, nil), SQLITE_OK)

        let local = root.appendingPathComponent("Local/library.sqlite")
        try StoragePaths.restoreLocalSearch(to: local, defaults: defaults, legacyLocal: root.appendingPathComponent("unused.sqlite"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        var migrated: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(local.path, &migrated, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(migrated) }
        var query: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(migrated, "SELECT value FROM sample", -1, &query, nil), SQLITE_OK)
        defer { sqlite3_finalize(query) }
        XCTAssertEqual(sqlite3_step(query), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(query, 0), 42)
    }

    func testSharedOverleafListSeparatesMachineFilesAndDropsLocalIdentifiers() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = UUID().uuidString, second = UUID().uuidString, third = UUID().uuidString
        let profile = OverleafLibrary.Account(id: UUID(), name: "University")
        let projectID = "abcdef012345abcdef012345"
        let tag = OverleafWebClient.Tag(id: "tag", name: "Papers", color: nil)
        let connected = OverleafWebClient.Project(id: projectID, name: "Draft", tags: [tag], downloadID: UUID(), localName: "Local title")
        let portable = SharedOverleafCatalogue.portableProjects([connected])
        let firstSnapshot = SharedOverleafCatalogue.Profile(account: profile, projects: portable, catalogueUpdated: Date(timeIntervalSince1970: 1))
        XCTAssertTrue(try SharedOverleafCatalogue.exchange([firstSnapshot], in: folder, machine: first).isEmpty)
        let received = try SharedOverleafCatalogue.exchange([], in: folder, machine: second)
        XCTAssertEqual(received, [firstSnapshot])
        XCTAssertNil(received.first?.projects.first?.downloadID)
        XCTAssertNil(received.first?.projects.first?.localName)
        XCTAssertEqual(received.first?.projects.first?.tags, [tag])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(second + ".json").path))

        let tokenOnly = SharedOverleafCatalogue.Profile(account: profile, projects: [])
        _ = try SharedOverleafCatalogue.exchange([tokenOnly], in: folder, machine: second)
        XCTAssertEqual(try SharedOverleafCatalogue.exchange([], in: folder, machine: third), [firstSnapshot])
        _ = try SharedOverleafCatalogue.exchange([], in: folder, machine: first)
        _ = try SharedOverleafCatalogue.exchange([], in: folder, machine: second)
        XCTAssertTrue(try SharedOverleafCatalogue.exchange([], in: folder, machine: third).isEmpty)
    }

    func testStartupWarmsOnlyConfiguredStorageFilesWhenOnline() throws {
        let suite = "remile.test.storage." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = folder.appendingPathComponent("remile-reference")
        let storage = folder.appendingPathComponent("remile-storage")
        let catalogue = library.appendingPathComponent("library.json")
        let marker = storage.appendingPathComponent("remile-storage.json")
        var files: [URL] = []
        func warm(_ file: URL) -> Bool {
            files.append(file)
            return file == catalogue
        }

        XCTAssertFalse(StoragePaths.warmConfiguredStorage(defaults: defaults, warm: warm))
        XCTAssertTrue(files.isEmpty)
        defaults.set(library.path, forKey: StoragePaths.referencePreference)
        defaults.set(storage.path, forKey: StorageLocation.preference)
        XCTAssertTrue(StoragePaths.warmConfiguredStorage(defaults: defaults, warm: warm))
        XCTAssertEqual(files, [catalogue, marker])

        files.removeAll()
        defaults.set(true, forKey: NetworkAccessGate.preference)
        XCTAssertFalse(StoragePaths.warmConfiguredStorage(defaults: defaults, warm: warm))
        XCTAssertTrue(files.isEmpty)
    }
}
