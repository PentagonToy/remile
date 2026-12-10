import SwiftUI
import AppKit

struct StorageSettings: View {
    @AppStorage(StorageLocation.pendingPreference) private var pendingPath = ""
    @AppStorage(StoragePaths.pendingReferencePreference) private var pendingReference = ""
    @AppStorage(StoragePaths.pendingReferenceOpen) private var pendingReferenceOpen = false
    @AppStorage(StoragePaths.readOnlyPreference) private var readOnlyPath = ""
    @State private var message: String?

    @AppStorage(StoragePaths.pendingFolder) private var pendingFolder = Data()
    @State private var checking = false
    @State private var showsCloudSetup = false

    private var hasPendingChange: Bool { !pendingFolder.isEmpty || !pendingPath.isEmpty || !pendingReference.isEmpty }

    var body: some View {
        let reference = StoragePaths.reference()
        Form {
            Section("Storage folder") {
                location(storage: StorageLocation.root(), reference: reference)
                if reference.standardizedFileURL != StoragePaths.defaultReference.standardizedFileURL || readOnlyPath == reference.standardizedFileURL.path {
                    Toggle("Allow Reference edits", isOn: Binding(get: { readOnlyPath != reference.standardizedFileURL.path }, set: { value in
                        readOnlyPath = value ? "" : reference.standardizedFileURL.path
                        NotificationCenter.default.post(name: StoragePaths.changed, object: nil)
                    })).remileHelp("Enable editing on one Mac at a time after folder sync finishes")
                }
                if !checking && hasPendingChange {
                    HStack {
                        Text("Restart remile to apply folder changes.").font(RemileType.caption)
                        Spacer()
                        Button("Cancel changes") { pendingFolder = Data(); pendingPath = ""; pendingReference = ""; pendingReferenceOpen = false; message = nil }
                    }
                }
                if checking {
                    Text("Preparing folder…").font(RemileType.caption).foregroundStyle(.secondary)
                } else if let message {
                    Text(message).font(RemileType.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            Section("Presets") { SettingsTransferView() }
        }.formStyle(.grouped).scrollContentBackground(.hidden).font(RemileType.control).toggleStyle(.switch)
            .sheet(isPresented: $showsCloudSetup) { StorageSetup() }
    }

    private func location(storage: URL, reference: URL) -> some View {
        let folder = StoragePaths.commonFolder(storage: storage, reference: reference)
        return HStack(spacing: 10) {
            SymbolIcon(systemName: "folder").foregroundStyle(RemileStyle.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text("remile Storage").font(RemileType.callout.weight(.medium)).foregroundStyle(.primary)
                if let folder {
                    Text((folder.path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle).remileHelp(folder.path)
                } else {
                    Text(reference == StoragePaths.defaultReference && storage == StorageLocation.support ? "On this Mac" : "Separate folders")
                }
            }.font(RemileType.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if checking {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            }
            Menu("Change…") {
                Button("Move Storage…") { choose(opening: false) }
                Button("Open Existing Folder…") { choose(opening: true) }
                Button("Set Up iCloud Drive…") { showsCloudSetup = true }.disabled(hasPendingChange)
            }.fixedSize().accessibilityLabel("Change remile storage location").disabled(checking)
            Button {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: (folder ?? reference).path)
            } label: {
                SymbolIcon(systemName: "arrow.up.forward.square")
            }.accessibilityLabel("Show folder in Finder").remileHelp("Show in Finder")
        }
    }

    private func choose(opening: Bool) {
        guard let selected = StorageFolderPicker.choose(existing: opening) else { return }
        checking = true
        message = nil
        Task {
            defer { checking = false }
            do {
                try await Task.detached {
                    try StoragePaths.scheduleFolder(selected, opening: opening)
                }.value
            } catch { message = error.localizedDescription }
        }
    }
}
