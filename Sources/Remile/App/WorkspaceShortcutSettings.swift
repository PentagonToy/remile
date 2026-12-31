import AppKit
import SwiftUI

struct WorkspaceShortcutSettings: View {
    @AppStorage(WorkspaceShortcuts.preference) private var saved = "{}"
    @State private var editing: WorkspaceDestination?

    var body: some View {
        let shortcuts = WorkspaceShortcuts(encoded: saved) ?? WorkspaceShortcuts()
        return PreferencePage {
            PreferenceSection("Workspaces") {
                VStack(spacing: RemileControl.spacing) {
                    ForEach(WorkspaceDestination.allCases.prefix { $0 != .editor }) { destination in
                        shortcutRow(destination, shortcuts[destination])
                    }
                }
            }
            PreferenceSection("Resume") {
                VStack(spacing: RemileControl.spacing) {
                    shortcutRow(.editor, shortcuts[.editor], label: "Editor")
                    shortcutRow(.libraryDocument, shortcuts[.libraryDocument], label: "Library Document")
                }
            }
            Button("Restore Default Shortcuts") { saved = "{}" }
                .buttonStyle(RemileActionStyle(emphasis: .quiet))
                .disabled(shortcuts.encoded == "{}")
        }
        .remileSheet(item: $editing) { destination in
            WorkspaceShortcutRecorder(destination: destination, saved: $saved)
        }
    }

    private func shortcutRow(_ destination: WorkspaceDestination, _ shortcut: WorkspaceShortcut, label: String? = nil) -> some View {
        LabeledContent(label ?? destination.title) {
            Button { editing = destination } label: {
                Text(shortcut.label).monospaced().frame(minWidth: 54)
            }
            .accessibilityLabel("Change \(destination.title) shortcut")
            .accessibilityValue(shortcut.spokenLabel)
        }
    }
}

private struct WorkspaceShortcutRecorder: View {
    let destination: WorkspaceDestination
    @Binding var saved: String
    @RemileDismiss private var dismiss
    @State private var recorded: WorkspaceShortcut?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(destination.title).font(RemileType.windowTitle)
            Text("Press Command with a letter or number. Add Shift, Option or Control if needed.")
                .fixedSize(horizontal: false, vertical: true)
            if let recorded {
                Text(recorded.label).font(RemileType.heading.monospaced())
                    .accessibilityLabel(recorded.spokenLabel)
            }
            if let message {
                Text(message).foregroundStyle(RemileStyle.warning).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.disabled(recorded == nil).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).remileDialogSize(.confirmation).background(RemileStyle.background)
        .background(ShortcutKeyCapture(perform: record))
        .buttonStyle(RemileActionStyle())
    }

    private func record(_ event: NSEvent) -> Bool {
        // Keep standard Escape, Return and Tab available to operate the sheet.
        let navigatesSheet = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
            && [UInt16(36), 48, 53, 76].contains(event.keyCode)
        if navigatesSheet { return false }
        guard !event.isARepeat else { return true }
        guard let shortcut = WorkspaceShortcut(event: event) else {
            recorded = nil
            message = "Use Command with a letter or number."
            return true
        }
        let shortcuts = WorkspaceShortcuts(encoded: saved) ?? WorkspaceShortcuts()
        if let conflict = shortcuts.conflict(for: shortcut, excluding: destination) {
            recorded = nil
            message = "Already used by \(conflict)."
        } else if shortcut.isReserved {
            recorded = nil
            message = "This shortcut is reserved for another command."
        } else {
            recorded = shortcut
            message = nil
        }
        return true
    }

    private func save() {
        guard let recorded else { return }
        var shortcuts = WorkspaceShortcuts(encoded: saved) ?? WorkspaceShortcuts()
        guard shortcuts.conflict(for: recorded, excluding: destination) == nil else {
            self.recorded = nil
            message = "This shortcut is already in use."
            return
        }
        shortcuts.set(recorded, for: destination)
        saved = shortcuts.encoded
        dismiss()
    }
}

/// Capture the key before the menu handles it, only while the recorder's sheet is active.
private struct ShortcutKeyCapture: NSViewRepresentable {
    let perform: (NSEvent) -> Bool

    final class CaptureView: NSView {
        var perform: ((NSEvent) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      self.perform?(event) == true else { return event }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }

    func makeNSView(context: Context) -> CaptureView { CaptureView() }
    func updateNSView(_ view: CaptureView, context: Context) { view.perform = perform }
    static func dismantleNSView(_ view: CaptureView, coordinator: ()) { view.stop() }
}
