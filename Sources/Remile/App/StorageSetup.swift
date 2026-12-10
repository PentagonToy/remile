import AppKit
import SwiftUI

enum StorageFolderPicker {
    static var iCloudDrive: URL? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? url : nil
    }

    @MainActor static func choose(existing: Bool) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = existing ? "Open" : "Choose"
        panel.message = existing ? "Choose the existing remile folder." : "Choose where to create a remile folder."
        return panel.runModal() == .OK ? panel.url : nil
    }
}

struct StorageSetup: View {
    @Environment(\.dismiss) private var dismiss
    @State private var preparing = false
    @State private var error: String?
    var iCloud = StorageFolderPicker.iCloudDrive

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("iCloud Drive").font(RemileType.windowTitle).accessibilityAddTraits(.isHeader)
                Text("Keep your remile libraries in iCloud.")
                    .foregroundStyle(RemileStyle.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: RemileControl.spacing) {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(preparing)
                Button("Use iCloud Drive", action: connect).buttonStyle(RemileActionStyle(emphasis: .primary))
                    .keyboardShortcut(.defaultAction).disabled(iCloud == nil || preparing)
            }
            if preparing {
                DeferredProgress {
                    ProgressView("Connecting to iCloud Drive…").controlSize(.small)
                        .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                }
            } else if let error {
                Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning).fixedSize(horizontal: false, vertical: true)
            } else if iCloud == nil {
                Text("Turn on iCloud Drive in System Settings to use it.")
                    .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
            }
        }
        .font(RemileType.control).padding(24).frame(width: 472)
        .background(RemileStyle.surface).presentationBackground(RemileStyle.surface)
        .interactiveDismissDisabled(preparing)
    }

    private func connect() {
        guard let iCloud, !preparing else { return }
        preparing = true
        error = nil
        Task {
            defer { preparing = false }
            do {
                try await Task.detached(priority: .userInitiated) { try StoragePaths.useICloudDrive(iCloud) }.value
                NotificationCenter.default.post(name: StoragePaths.changed, object: nil)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
