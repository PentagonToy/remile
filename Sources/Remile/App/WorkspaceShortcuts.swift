import AppKit
import SwiftUI

enum WorkspaceDestination: String, CaseIterable, Identifiable {
    case home, search, surf, reference, overleaf, shelter, extensions, editor, libraryDocument

    var id: String { rawValue }

    var title: String {
        return switch self {
        case .home: "Home"
        case .search: "Search Library"
        case .surf: "Surf"
        case .reference: "Reference Workspace"
        case .overleaf: "Overleaf"
        case .shelter: "Shelter"
        case .extensions: "Extensions"
        case .editor: "Resume Editor"
        case .libraryDocument: "Resume Library Document"
        }
    }

    var defaultShortcut: WorkspaceShortcut {
        let shifted: NSEvent.ModifierFlags = [.command, .shift]
        let alternate: NSEvent.ModifierFlags = [.command, .option]
        return switch self {
        case .home: WorkspaceShortcut(key: "h", flags: shifted)
        case .search: WorkspaceShortcut(key: "f", flags: shifted)
        case .surf: WorkspaceShortcut(key: "s", flags: alternate)
        case .reference: WorkspaceShortcut(key: "r", flags: alternate)
        case .overleaf: WorkspaceShortcut(key: "o", flags: alternate)
        case .shelter: WorkspaceShortcut(key: "l", flags: alternate)
        case .extensions: WorkspaceShortcut(key: "x", flags: alternate)
        case .editor: WorkspaceShortcut(key: "e", flags: alternate)
        case .libraryDocument: WorkspaceShortcut(key: "p", flags: alternate)
        }
    }
}

struct WorkspaceShortcut: Codable, Equatable, Hashable {
    private static let supportedFlags: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    let key: String
    private let modifiers: UInt

    private var flags: NSEvent.ModifierFlags { .init(rawValue: modifiers) }

    init(key: String, flags: NSEvent.ModifierFlags) {
        self.key = key.lowercased()
        modifiers = flags.intersection(Self.supportedFlags).rawValue
    }

    init?(event: NSEvent) {
        guard let key = event.charactersIgnoringModifiers else { return nil }
        self.init(key: key, flags: event.modifierFlags)
        guard isValid else { return nil }
    }

    var isValid: Bool {
        guard key.utf8.count == 1, let character = key.utf8.first else { return false }
        let isLetterOrDigit = (97...122).contains(character) || (48...57).contains(character)
        return isLetterOrDigit && flags.contains(.command) && flags.isSubset(of: Self.supportedFlags)
    }

    private var modifierLabels: [(NSEvent.ModifierFlags, String, String)] {
        [(.control, "⌃", "Control"), (.option, "⌥", "Option"), (.shift, "⇧", "Shift"), (.command, "⌘", "Command")]
            .filter { flags.contains($0.0) }
    }

    var label: String { modifierLabels.map(\.1).joined() + key.uppercased() }
    var spokenLabel: String { (modifierLabels.map(\.2) + [key.uppercased()]).joined(separator: " + ") }

    var shortcut: KeyboardShortcut {
        var swiftUIFlags: EventModifiers = []
        if flags.contains(.control) { swiftUIFlags.insert(.control) }
        if flags.contains(.option) { swiftUIFlags.insert(.option) }
        if flags.contains(.shift) { swiftUIFlags.insert(.shift) }
        if flags.contains(.command) { swiftUIFlags.insert(.command) }
        return KeyboardShortcut(KeyEquivalent(Character(key)), modifiers: swiftUIFlags)
    }

    /// Keep standard editing and app-specific commands available even when their menus are hidden.
    var isReserved: Bool {
        switch flags {
        case .command: ["0", "a", "b", "c", "d", "e", "f", "g", "h", "i", "k", "m", "n", "o", "p",
                        "q", "s", "t", "u", "v", "w", "x", "y", "z"].contains(key)
        case [.command, .shift]: ["a", "g", "n", "q", "r", "s", "v", "w", "z"].contains(key)
        case [.command, .option]: ["f", "h", "m", "q", "w"].contains(key)
        default: false
        }
    }
}

struct WorkspaceShortcuts {
    static let preference = "workspace.shortcuts"

    private var overrides: [String: WorkspaceShortcut] = [:]

    init() {}

    init?(encoded: String) {
        guard let stored = try? JSONDecoder().decode([String: WorkspaceShortcut].self, from: Data(encoded.utf8)),
              stored.allSatisfy({ WorkspaceDestination(rawValue: $0.key) != nil && $0.value.isValid && !$0.value.isReserved }) else { return nil }
        overrides = stored
        // Earlier versions let users assign either new shortcut to another workspace.
        for destination in [WorkspaceDestination.surf, .shelter] where stored[destination.rawValue] == nil {
            let key = destination.defaultShortcut.key
            if conflict(for: self[destination], excluding: destination) != nil {
                let alternatives = [WorkspaceShortcut(key: key, flags: [.control, .option, .command])]
                    + WorkspaceDestination.allCases.map(\.defaultShortcut)
                overrides[destination.rawValue] = alternatives.first { conflict(for: $0, excluding: destination) == nil }
            }
        }
        let effective = WorkspaceDestination.allCases.map { self[$0] }
        guard Set(effective).count == effective.count else { return nil }
    }

    var encoded: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(overrides) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    subscript(destination: WorkspaceDestination) -> WorkspaceShortcut {
        overrides[destination.rawValue] ?? destination.defaultShortcut
    }

    func conflict(for shortcut: WorkspaceShortcut, excluding destination: WorkspaceDestination) -> String? {
        if let match = WorkspaceDestination.allCases.first(where: { $0 != destination && self[$0] == shortcut }) {
            return match.title
        }
        return nil
    }

    mutating func set(_ shortcut: WorkspaceShortcut, for destination: WorkspaceDestination) {
        guard shortcut.isValid, !shortcut.isReserved, conflict(for: shortcut, excluding: destination) == nil else { return }
        overrides[destination.rawValue] = shortcut == destination.defaultShortcut ? nil : shortcut
    }
}
