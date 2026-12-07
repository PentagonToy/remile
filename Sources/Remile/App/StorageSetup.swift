import AppKit
import SwiftUI

enum StorageFolderPicker {
    static func shouldOfferSetup(defaults: UserDefaults = .standard) -> Bool {
        [StorageLocation.preference, StoragePaths.referencePreference, StoragePaths.pendingFolder,
         StorageLocation.pendingPreference, StoragePaths.pendingReferencePreference].allSatisfy { defaults.object(forKey: $0) == nil }
    }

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
                Text("Where will you work?").font(RemileType.windowTitle).accessibilityAddTraits(.isHeader)
                Text("Choose where to keep Reference and your Overleaf library.")
                    .foregroundStyle(RemileStyle.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: RemileControl.rowSpacing) {
                choice("On This Mac", enabled: !preparing, action: { dismiss() }) {
                    SymbolIcon(systemName: "laptopcomputer", slot: RemileControl.toolHit)
                }
                choice("iCloud Drive", enabled: iCloud != nil && !preparing, action: connect) {
                    SymbolIcon(systemName: "icloud", slot: RemileControl.toolHit)
                }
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

    private func choice<Icon: View>(_ title: String, enabled: Bool, action: @escaping () -> Void,
                                    @ViewBuilder icon: () -> Icon) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                icon().font(.system(size: 24)).foregroundStyle(RemileStyle.accent).accessibilityHidden(true)
                Text(title).font(RemileType.control.weight(.semibold))
            }
            .foregroundStyle(RemileStyle.ink)
            .frame(maxWidth: .infinity, minHeight: 84)
            .background(RemileStyle.background, in: RoundedRectangle(cornerRadius: RemileRadius.card))
            .overlay(RoundedRectangle(cornerRadius: RemileRadius.card).strokeBorder(RemileStyle.ink.opacity(0.13)))
            .contentShape(RoundedRectangle(cornerRadius: RemileRadius.card))
        }
        .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
        .disabled(!enabled).opacity(enabled ? 1 : 0.6)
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
