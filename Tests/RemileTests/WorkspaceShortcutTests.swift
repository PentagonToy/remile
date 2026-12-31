import AppKit
import XCTest
@testable import Remile

final class WorkspaceShortcutTests: XCTestCase {
    func testInitialShortcutsMatchExistingMenu() {
        let shortcuts = WorkspaceShortcuts()
        XCTAssertEqual(WorkspaceDestination.allCases.map { shortcuts[$0].label },
                       ["⇧⌘H", "⇧⌘F", "⌥⌘S", "⌥⌘R", "⌥⌘O", "⌥⌘L", "⌥⌘X", "⌥⌘E", "⌥⌘P"])
    }

    func testExistingBindingsWinWhenNewDefaultsAreTaken() throws {
        let saved = try JSONEncoder().encode(["home": WorkspaceDestination.surf.defaultShortcut,
                                              "editor": WorkspaceDestination.shelter.defaultShortcut])
        let restored = try XCTUnwrap(WorkspaceShortcuts(encoded: String(decoding: saved, as: UTF8.self)))
        XCTAssertEqual(restored[.home].label, "⌥⌘S")
        XCTAssertEqual(restored[.editor].label, "⌥⌘L")
        XCTAssertEqual(Set(WorkspaceDestination.allCases.map { restored[$0] }).count, WorkspaceDestination.allCases.count)
        XCTAssertEqual(WorkspaceShortcuts(encoded: restored.encoded)?.encoded, restored.encoded)
    }

    func testOverridesRoundTripAndDefaultAssignmentClearsTheOverride() throws {
        var shortcuts = WorkspaceShortcuts()
        let custom = WorkspaceShortcut(key: "1", flags: .command)
        shortcuts.set(custom, for: .home)
        let restored = try XCTUnwrap(WorkspaceShortcuts(encoded: shortcuts.encoded))
        XCTAssertEqual(restored[.home], custom)
        XCTAssertEqual(restored[.search], WorkspaceDestination.search.defaultShortcut)
        shortcuts.set(WorkspaceDestination.home.defaultShortcut, for: .home)
        XCTAssertEqual(shortcuts.encoded, "{}")
    }

    func testConflictsAndEditingShortcutsArePreserved() {
        var shortcuts = WorkspaceShortcuts()
        let search = shortcuts[.search]
        XCTAssertEqual(shortcuts.conflict(for: search, excluding: .home), WorkspaceDestination.search.title)
        shortcuts.set(search, for: .home)
        shortcuts.set(.init(key: "s", flags: .command), for: .home)
        shortcuts.set(.init(key: "f", flags: [.command, .option]), for: .home)
        XCTAssertEqual(shortcuts[.home], WorkspaceDestination.home.defaultShortcut)
    }

    func testValidationRejectsInvalidOrConflictingImports() throws {
        let duplicate = try JSONEncoder().encode(["home": WorkspaceDestination.search.defaultShortcut])
        let invalid = try JSONEncoder().encode(["home": WorkspaceShortcut(key: "xy", flags: .command)])
        XCTAssertNil(WorkspaceShortcuts(encoded: String(decoding: duplicate, as: UTF8.self)))
        XCTAssertNil(WorkspaceShortcuts(encoded: String(decoding: invalid, as: UTF8.self)))
        XCTAssertNil(WorkspaceShortcuts(encoded: "invalid"))
    }

    func testPresetCarriesCustomShortcutsAndRestoreClearsThem() throws {
        let name = "remile.shortcut-test." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        var shortcuts = WorkspaceShortcuts()
        shortcuts.set(.init(key: "1", flags: .command), for: .reference)
        let preset = PortableSettings.Snapshot(preferences: [WorkspaceShortcuts.preference: .string(shortcuts.encoded)])
        try PortableSettings.apply(preset, to: store)
        XCTAssertEqual(PortableSettings.snapshot(store).preferences[WorkspaceShortcuts.preference], .string(shortcuts.encoded))
        try XCTAssertThrowsError(PortableSettings.apply(.init(preferences: [WorkspaceShortcuts.preference: .string("invalid")]), to: store))
        XCTAssertEqual(store.string(forKey: WorkspaceShortcuts.preference), shortcuts.encoded)
        PortableSettings.restoreDefaults(in: store)
        XCTAssertNil(store.object(forKey: WorkspaceShortcuts.preference))
    }
}
