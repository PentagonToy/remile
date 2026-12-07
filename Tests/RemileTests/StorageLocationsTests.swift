import Foundation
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
        let marksPath = StorageLocation.overleafMarksFolder + "/" + machine
        let marks = first.appendingPathComponent(marksPath)
        try FileManager.default.createDirectory(at: marks, withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: marks.appendingPathComponent("marker"))
        let second = directory.appendingPathComponent("second")
        try StoragePaths.scheduleStorage(second, defaults: defaults)
        try StoragePaths.applyPendingStorage(defaults: defaults)
        XCTAssertEqual(StoragePaths.reference(defaults: defaults).path, library.path)
        XCTAssertEqual(try Data(contentsOf: second.appendingPathComponent(marksPath + "/marker")), Data("fixture".utf8))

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
        XCTAssertTrue(StoragePaths.isReadOnly(library, defaults: defaults))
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
        XCTAssertTrue(StoragePaths.isReadOnly(StoragePaths.reference(defaults: defaults), defaults: defaults))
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
