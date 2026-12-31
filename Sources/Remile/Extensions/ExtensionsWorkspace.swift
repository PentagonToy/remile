import AppKit
import PDFKit
import SwiftUI

@MainActor
final class RemarkableExtensionModel: ObservableObject {
    @Published var documents: [RemarkableCloudItem] = []
    @Published var connected = false
    @Published private(set) var savedDevices: [String] = []
    @Published private(set) var activeDevice: String?
    var hasSavedConnection: Bool { !savedDevices.isEmpty }
    @Published var busy = false
    @Published var error: String?
    private var received: URL?
    private var receivedInk: RemarkableInk?
    private var receivedFields: [String: String] = [:]
    private var receivedID: String?
    private var receivedItem: RemarkableCloudItem?
    @Published var phase = ""
    private let worker = RemarkableCloudWorker()
    private var task: Task<Void, Never>?
    private var leaving = false
    private let devices: RemarkableDevices
    private var credentials = RemarkableCredentialSession()
    private var folder: URL?

    init(devices: RemarkableDevices = RemarkableDevices()) {
        self.devices = devices
    }

    func loadDevices(migrateLegacy: Bool = false) {
        guard !busy else { return }
        let hasLegacy = migrateLegacy ? devices.migrateLegacy() : RemarkableCredentials.exists()
        savedDevices = devices.addresses + (hasLegacy ? [RemarkableDevices.legacy] : [])
        let selected = devices.active(hasLegacy: hasLegacy)
        if selected != activeDevice {
            activeDevice = selected
            credentials = RemarkableCredentialSession { interactive in
                selected.flatMap { RemarkableCredentials.read(device: $0, interactive: interactive) }
            }
            connected = false
            documents = []
            clearReceived()
        }
    }

    func chooseDevice(_ address: String, python: String) {
        guard !busy, savedDevices.contains(address) else { return }
        devices.select(address)
        loadDevices()
        reload(python: python, interactive: true)
    }

    func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        do { try RemarkableExtensionAccess.requireEnabled() } catch { self.error = error.localizedDescription; return }
        busy = true
        error = nil
        task = Task { @MainActor [weak self] in
            defer {
                self?.busy = false
                self?.task = nil
                self?.phase = ""
                if self?.leaving == true { self?.clearReceived() }
            }
            do { try await work() } catch is CancellationError {} catch { self?.error = error.localizedDescription }
        }
    }
    func connectSSH(python: String, host: String, password: String) {
        let address = host.lowercased()
        let configuration = ["transport": "ssh", "host": address, "password": password]
        guard let data = try? JSONSerialization.data(withJSONObject: configuration),
              let code = String(data: data, encoding: .utf8) else { return }
        run { [self] in
            phase = "Connecting…"
            let result = try await worker.call(python: python, operation: "pair", code: code)
            guard let token = result.token else {
                throw ReferenceFailure("The device connection could not be saved.")
            }
            try Task.checkCancellation()
            try RemarkableCredentials.save(token, device: address)
            devices.save(address)
            if !savedDevices.contains(address) { savedDevices.append(address) }
            activeDevice = address
            credentials = RemarkableCredentialSession { RemarkableCredentials.read(device: address, interactive: $0) }
            credentials.remember(token)
            clearReceived()
            documents = (result.documents ?? []).sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            connected = true
        }
    }
    func reload(python: String, interactive: Bool = false) {
        run { [self] in try await refresh(python: python, interactive: interactive) }
    }
    private func accessToken(interactive: Bool = false) -> String? {
        credentials.read(interactive: interactive)
    }
    private func refresh(python: String, interactive: Bool = false) async throws {
        guard let token = accessToken(interactive: interactive) else {
            connected = false
            throw ReferenceFailure(
                hasSavedConnection ? "Allow access to the saved connection, then try again." : "Enter the device address and SSH password.")
        }
        phase = "Loading documents…"
        let result = try await worker.call(python: python, operation: "list", token: token)
        try Task.checkCancellation()
        documents = (result.documents ?? []).filter { UUID(uuidString: $0.id) != nil }.sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        connected = true
    }
    func connectFolders(_ selected: Set<String>, python: String, to references: ReferenceModel, completion: @escaping () -> Void) {
        guard !selected.isEmpty else { return }
        begin()
        run { [self] in
            try await refresh(python: python, interactive: true)
            let visible = Set(documents.filter(\.isFolder).map(\.id)).union([RemarkableFolderScope.unfiledID])
            let previous = references.libraries.first { $0.source == "remarkable" && $0.trashed == nil }
            let unavailable = (previous?.remarkableFolders ?? []).filter { !visible.contains($0.id) }
            let scopes = try RemarkableFolderSelection.scopes(selected.intersection(visible), items: documents) + unavailable
            phase = "Connecting folders…"
            let saved: Bool = await withCheckedContinuation { continuation in
                references.connectRemarkableFolders(scopes) { continuation.resume(returning: $0) }
            }
            guard saved else { throw ReferenceFailure(references.error ?? "Could not connect these folders.") }
            guard let library = references.libraries.first(where: { $0.source == "remarkable" && $0.trashed == nil }) else { throw ReferenceFailure("The connected library is unavailable.") }
            try Task.checkCancellation()
            try await syncLibrary(library, python: python, to: references)
            references.selectRemarkableLibrary()
            completion()
        }
    }
    func updateLibrary(_ library: ReferenceLibrary, python: String, to references: ReferenceModel) {
        begin()
        loadDevices()
        run { [self] in
            try await refresh(python: python, interactive: true)
            try await syncLibrary(library, python: python, to: references)
        }
    }
    private func syncLibrary(_ library: ReferenceLibrary, python: String, to references: ReferenceModel) async throws {
        let records = references.records.filter { $0.library == library.id }
        let hidden = Set(references.libraries.filter { $0.trashed != nil }.map(\.id))
        let wanted = RemarkableFolderSelection.updateIDs(library, records: records, items: documents, hidden: hidden)
        let available = Set(documents.filter { !$0.isFolder }.map(\.id))
        let chosen = wanted.intersection(available)
        let current = Dictionary(records.filter { $0.trashed == nil }.compactMap { record -> (String, RemarkableReference)? in
            guard let source = record.remarkable else { return nil }
            return (source.id, source)
        }, uniquingKeysWith: { first, _ in first })
        let changed = Set(documents.filter { item in
            let previous = current[item.id]
            return chosen.contains(item.id) && previous?.isNewer(than: item) != true
                && (item.revision.isEmpty || previous?.revision != item.revision)
        }.map(\.id))
        if !changed.isEmpty { try await importSelection(changed, python: python, to: references, updating: true) }
        let unrecognised = records.filter {
            guard let source = $0.remarkable else { return false }
            return chosen.contains(source.id) && !changed.contains(source.id) && ReferenceRecognition.automaticEligible($0)
        }
        references.recognise(unrecognised)
        let folders = Set(documents.filter(\.isFolder).map(\.id)).union([RemarkableFolderScope.unfiledID])
        let missing = library.remarkableFolders?.contains { !folders.contains($0.id) } == true || !wanted.isSubset(of: available)
        references.notice = missing ? "reMarkable library updated. Unavailable sources were kept." : "reMarkable library updated."
    }
    private func importSelection(_ ids: Set<String>, python: String, to references: ReferenceModel, updating: Bool = false) async throws {
        guard let token = accessToken(interactive: true) else {
            throw ReferenceFailure("Unlock the saved reMarkable connection.")
        }
        phase = "Preparing selected documents…"
        guard !ids.isEmpty, ids.count <= 5000 else { throw ReferenceFailure("Choose documents from the current list.") }
        var items: [RemarkableCloudItem] = []
        for batch in RemarkableCloudItem.selectionBatches(ids) {
            try Task.checkCancellation()
            let reply = try await worker.call(python: python, operation: "describe", token: token, ids: batch)
            guard let described = reply.documents, described.count == batch.count, Set(described.map(\.id)) == Set(batch) else {
                throw ReferenceFailure("The selected document list changed. Try again.")
            }
            items.append(contentsOf: described)
        }
        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            try RemarkableExtensionAccess.requireEnabled()
            if received == nil || receivedID != item.id || receivedItem?.revision != item.revision {
                try await download(item, python: python)
            }
            guard let file = received else { throw ReferenceFailure("The selected PDF is unavailable.") }
            phase = "Adding \(index + 1) of \(items.count)…"
            try RemarkableExtensionAccess.requireEnabled()
            let root = references.libraries.first { $0.source == "remarkable" && $0.trashed == nil }?.id
            let existing = references.records.first { $0.library == root && $0.trashed == nil && $0.remarkable?.id == item.id }
            let isNew = existing == nil
            let unrecognisedPDF = item.fileType == "pdf" && existing.map {
                ReferenceKind.classify($0) == .note || ReferencePDFMetadata.placeholderTitle($0.title, journal: $0.fields["journal"])
            } == true
            let success: Bool = await withCheckedContinuation { continuation in
                let current = RemarkableCloudItem(
                    id: item.id, title: item.title, revision: receivedItem?.revision ?? item.revision,
                    createdTime: item.createdTime, modifiedTime: receivedItem?.modifiedTime ?? item.modifiedTime,
                    fileType: item.fileType, fields: item.fields)
                references.importRemarkable(current, file: file, fields: receivedFields, ink: receivedInk, recogniseAfterImport: !updating || isNew || unrecognisedPDF) {
                    continuation.resume(returning: $0)
                }
            }
            guard success else {
                throw ReferenceFailure(references.error ?? "Could not add this document to Reference.")
            }
            clearReceived()
        }
        if !updating { references.selectRemarkableLibrary() }
    }
    private func download(_ item: RemarkableCloudItem, python: String) async throws {
        guard let token = accessToken() else {
            throw ReferenceFailure("Reconnect your reMarkable device.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "remile-remarkable-" + UUID().uuidString)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            phase = "Downloading document…"
            let reply = try await worker.call(
                python: python, operation: "receive", token: token, id: item.id, directory: directory)
            phase = "Preparing PDF…"
            let render = Task.detached(priority: .utility) {
                let result = try RemarkablePDF.prepare(reply, in: directory)
                var fields: [String: String] = [:]
                if let name = reply.background,
                    let pdf = PDFDocument(url: try RemarkablePDF.child(name, in: directory))
                {
                    fields = ReferencePDFMetadata.fields(pdf, fallback: item.title)
                }
                return (result.file, fields, result.ink)
            }
            let rendered = try await withTaskCancellationHandler(
                operation: { try await render.value }, onCancel: { render.cancel() })
            try Task.checkCancellation()
            clearReceived()
            folder = directory
            received = rendered.0
            receivedFields = rendered.1
            receivedInk = rendered.2
            receivedID = item.id
            receivedItem = RemarkableCloudItem(
                id: item.id, title: item.title, revision: reply.revision ?? item.revision, modifiedTime: reply.modifiedTime)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
    func forgetDevice() {
        guard !busy, let activeDevice else { return }
        do {
            try RemarkableCredentials.remove(device: activeDevice)
            devices.remove(activeDevice)
            loadDevices()
            error = nil
        } catch { self.error = error.localizedDescription }
    }
    func clearReceived() {
        received = nil
        receivedInk = nil
        receivedID = nil
        receivedItem = nil
        receivedFields = [:]
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }
    func cancel() { task?.cancel() }
    func begin() { leaving = false }
    func leave() {
        leaving = true
        if !UserDefaults.standard.bool(forKey: RemarkableExtensionAccess.enabledKey) { credentials.clear() }
        cancel()
        if !busy { clearReceived() }
    }
}

enum RemarkableRuntime {
    static var python: String {
        let saved = UserDefaults.standard.string(forKey: "extensions.remarkable.python") ?? ""
        if !saved.isEmpty && FileManager.default.isExecutableFile(atPath: saved) { return saved }
        let installed = RemarkableToolInstaller.installedPython
        if !installed.isEmpty { return installed }
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(
                "Library/Application Support/local.remile.app/Extensions/reMarkable/Runtime/bin/python3"
            ).path
        return FileManager.default.isExecutableFile(atPath: path) ? path : ""
    }
}

struct ExtensionRow<Icon: View>: View {
    let name: String
    let detail: String
    @Binding var enabled: Bool
    var toggleDisabled = false
    var toggleIdentifier: String? = nil
    let manage: () -> Void
    @ViewBuilder let icon: () -> Icon
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                summary.frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
                controls.fixedSize()
            }
            VStack(alignment: .leading, spacing: RemileControl.spacing) {
                summary
                controls.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }.padding(.horizontal, 12).padding(.vertical, 10).frame(minHeight: 62)
    }

    private var summary: some View {
        HStack(spacing: RemileControl.rowSpacing) {
            icon().frame(width: 26, height: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(theme.controlFont.weight(.semibold))
                Text(detail).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controls: some View {
        HStack(spacing: RemileControl.spacing) {
            if enabled {
                Button("Manage…", action: manage)
                    .buttonStyle(RemileActionStyle(emphasis: theme == .retro ? .standard : .quiet))
                    .accessibilityLabel("Manage " + name)
                    .fixedSize()
            }
            Toggle("Enable " + name, isOn: $enabled).labelsHidden().controlSize(.small)
                .toggleStyle(RemileSwitchStyle(showsLabel: false))
                .disabled(toggleDisabled).accessibilityIdentifier(toggleIdentifier ?? "Enable " + name)
        }
    }
}

struct ExtensionsWorkspace: View {
    enum Panel: Equatable { case consent, setup, remarkable, zotero }

    @ObservedObject var references: ReferenceModel
    let showReference: () -> Void
    var focusedExtension: ExtensionCommands.Extension?
    @StateObject private var cloud: RemarkableExtensionModel
    @StateObject private var zotero: ZoteroExtensionModel
    @AppStorage(RemarkableExtensionAccess.enabledKey) private var enabled = false
    @AppStorage(RemarkableExtensionAccess.consentKey) private var consent = 0
    @AppStorage(OverleafLiveSyncPreference.key) private var overleafLiveSync = false
    @State private var panel: Panel?
    @State private var showsLiveSyncNotice = false
    @State private var confirming = false
    @State private var removing = false
    @State private var setupError: String?
    @Environment(\.workspaceVisualTheme) private var theme

    init(references: ReferenceModel, showReference: @escaping () -> Void,
         focusedExtension: ExtensionCommands.Extension? = nil, initialPanel: Panel? = nil,
         cloud: RemarkableExtensionModel? = nil, zotero: ZoteroExtensionModel? = nil) {
        self.references = references
        self.showReference = showReference
        self.focusedExtension = focusedExtension
        _panel = State(initialValue: initialPanel)
        _cloud = StateObject(wrappedValue: cloud ?? RemarkableExtensionModel())
        _zotero = StateObject(wrappedValue: zotero ?? ZoteroExtensionModel())
    }

    private var overleafLiveRow: some View {
        let activation = OverleafLiveSyncPreference.activationBinding($overleafLiveSync) { showsLiveSyncNotice = true }
        return Toggle(isOn: activation) {
            HStack(spacing: 12) {
                SymbolIcon(systemName: "leaf", slot: 26).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Overleaf live sync").font(theme.controlFont.weight(.semibold))
                    Text("Experimental connection for source edits.")
                        .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                }
            }
        }
        .toggleStyle(RemileSwitchStyle())
        .padding(.horizontal, 12).padding(.vertical, 10).frame(minHeight: 62)
    }

    private var active: Bool { enabled && consent == RemarkableExtensionAccess.consentVersion }
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Extensions").font(RemileType.pageTitle).accessibilityAddTraits(.isHeader)
                    extensionRows
                }.frame(maxWidth: 690)
                    .padding(.horizontal, 22).padding(.vertical, 24).frame(maxWidth: .infinity)
            }
            .task(id: focusedExtension) {
                if let focusedExtension { proxy.scrollTo(focusedExtension, anchor: .center) }
            }
        }.background(theme.canvas)
        .remileModal(presented: showsLiveSyncNotice) { _ in
            OverleafLiveSyncNotice(enabled: $overleafLiveSync) { showsLiveSyncNotice = false }
        }
        .remileModal(presented: panel != nil) { size in
            switch panel {
            case .consent:
                RemarkableConsent(agree: {
                    consent = RemarkableExtensionAccess.consentVersion
                    enabled = true
                    panel = RemarkableRuntime.python.isEmpty ? .setup : nil
                }, disagree: { enabled = false; cloud.leave(); panel = nil })
            case .setup:
                RemarkableSetup { panel = nil }
            case .remarkable:
                RemarkableConnection(model: cloud, references: references, availableSize: size,
                                     showReference: showReference, close: { panel = nil })
            case .zotero:
                ZoteroConnection(model: zotero, references: references, availableSize: size,
                                 showReference: showReference, close: { panel = nil })
            case nil:
                EmptyView()
            }
        }
        .remileModal(presented: confirming || setupError != nil) { size in
            if confirming {
                RemilePrompt(title: "Turn off reMarkable?", actionTitle: "Turn Off", availableWidth: size.width,
                             destructive: true, cancel: { confirming = false }, confirm: turnOffRemarkable) {
                    Text("Enabling again downloads the tools. Your references and PDFs stay.")
                }
            } else if let setupError {
                RemileNotice(title: "Connection tools", message: setupError) { self.setupError = nil }
            }
        }
    }

    private func turnOffRemarkable() {
        confirming = false
        enabled = false
        cloud.leave()
        panel = nil
        UserDefaults.standard.removeObject(forKey: "extensions.remarkable.python")
        removing = true
        Task {
            defer { removing = false }
            do { try await RemarkableToolStorage.shared.removeInstalled() }
            catch { setupError = error.localizedDescription }
        }
    }

    private var extensionRows: some View {
        VStack(spacing: 0) {
            WorkspaceRule(emphasized: true).opacity(theme == .retro ? 1 : 0)
            extensionRow(.remarkable, remarkableRow)
            WorkspaceRule()
            extensionRow(.zotero, ZoteroExtensionRow(manage: { panel = .zotero }, disconnect: {
                zotero.leave()
                if panel == .zotero { panel = nil }
            }))
            WorkspaceRule()
            extensionRow(.obsidian, ShelterObsidianExtension())
            WorkspaceRule()
            extensionRow(.overleafLiveSync, overleafLiveRow)
            WorkspaceRule(emphasized: theme == .retro)
                .frame(height: WorkspaceRule.emphasizedExtent)
        }.background(theme.pane)
    }

    private func extensionRow<Content: View>(_ item: ExtensionCommands.Extension, _ row: Content) -> some View {
        row.background(focusedExtension == item ? theme.accent.opacity(0.13) : Color.clear).id(item)
    }
    private var remarkableRow: some View {
        let activation = Binding(get: { active }, set: { value in
            if !value { confirming = true }
            else if consent != RemarkableExtensionAccess.consentVersion { panel = .consent }
            else { enabled = true; if RemarkableRuntime.python.isEmpty { panel = .setup } }
        })
        return ExtensionRow(name: "reMarkable", detail: "Import PDFs from your tablet.", enabled: activation,
                            toggleDisabled: removing, manage: {
            panel = RemarkableRuntime.python.isEmpty ? .setup : .remarkable
        }) { SymbolIcon(systemName: "scribble.variable", artwork: .remarkableScribble) }
    }
}

struct RemarkableConnection: View {
    private enum Layout {
        static let deviceListWidth: CGFloat = 200
        static let browserHeight: CGFloat = 500
    }

    @ObservedObject var model: RemarkableExtensionModel
    @ObservedObject var references: ReferenceModel
    let availableSize: CGSize
    let showReference: () -> Void
    let close: () -> Void
    @Environment(\.workspaceVisualTheme) private var theme
    @AppStorage("extensions.remarkable.python") private var python = ""
    @AppStorage("extensions.remarkable.ssh.host") private var host = ""
    @State private var password = ""
    @State private var pairing = false
    @State private var confirmForget = false
    @State private var showSetup = false
    @State private var query = ""
    @FocusState private var queryFocused: Bool
    @State private var selection: Set<String> = []
    @AppStorage(RemarkableExtensionAccess.enabledKey) private var enabled = false
    private var dialogSize: RemileDialogSize { model.hasSavedConnection ? .splitBrowser : .form }
    private var compact: Bool { dialogSize.width(in: availableSize.width) < RemileDialogSize.splitBrowser.rawValue }

    var body: some View {
        VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
            HStack(spacing: RemileControl.spacing) {
                RemileDialogTitle("reMarkable")
                Spacer()
                maintenanceMenu
                Button("Done", action: close).buttonStyle(RemileActionStyle(emphasis: .quiet))
                    .keyboardShortcut(.cancelAction).disabled(working)
            }
            if model.hasSavedConnection {
                let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: RemileControl.rowSpacing))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: RemileControl.rowSpacing))
                layout {
                    if compact { devicePicker }
                    else {
                        deviceList.frame(width: Layout.deviceListWidth)
                        Divider()
                    }
                    connectionDetail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }.frame(height: min(Layout.browserHeight, max(1, availableSize.height - 120)))
            } else {
                connectionDetail
            }
        }.padding(RemileControl.rowSpacing * 2)
            .frame(width: dialogSize.width(in: availableSize.width))
            .font(theme.controlFont).foregroundStyle(theme.ink).tint(theme.accent)
            .remileModal(presented: confirmForget || showSetup) { size in
                if confirmForget {
                    RemilePrompt(title: "Forget this device?", actionTitle: "Forget Device", availableWidth: size.width,
                                 destructive: true, cancel: { confirmForget = false }, confirm: forgetDevice) {
                        Text("Imported documents stay in Reference.")
                    }
                } else {
                    RemarkableSetup {
                        showSetup = false
                        python = RemarkableRuntime.python
                    }
                }
            }
            .task {
                model.begin()
                model.loadDevices(migrateLegacy: true)
                if python.isEmpty { python = RemarkableRuntime.python }
                let repository = references.repository
                do {
                    let saved = try await Task.detached(priority: .userInitiated) { try repository.libraries().first { $0.source == "remarkable" && $0.trashed == nil }?.remarkableFolders ?? [] }.value
                    guard !Task.isCancelled else { return }
                    selection = Set(saved.map(\.id))
                } catch { model.error = error.localizedDescription; return }
                if model.hasSavedConnection && !python.isEmpty { model.reload(python: python, interactive: true) }
            }
            .onChange(of: model.documents) { _, documents in
                guard !documents.isEmpty else { return }
                let ids = Set(documents.filter(\.isFolder).map(\.id)).union([RemarkableFolderScope.unfiledID])
                selection.formIntersection(ids)
                selection = RemarkableFolderSelection.canonical(selection, items: documents)
            }
            .onChange(of: model.activeDevice) {
                query = ""
                selection = Set((references.libraries.first { $0.source == "remarkable" && $0.trashed == nil }?.remarkableFolders ?? []).map(\.id))
                if model.connected {
                    let ids = Set(model.documents.filter(\.isFolder).map(\.id)).union([RemarkableFolderScope.unfiledID])
                    selection = RemarkableFolderSelection.canonical(selection.intersection(ids), items: model.documents)
                }
            }
            .onChange(of: model.connected) { _, connected in
                if connected { pairing = false }
            }
            .onChange(of: model.busy) { _, busy in
                if !busy && model.connected {
                    let ids = Set(model.documents.filter(\.isFolder).map(\.id)).union([RemarkableFolderScope.unfiledID])
                    selection.formIntersection(ids)
                }
            }
            .onChange(of: enabled) { _, active in
                if !active { model.leave(); close() }
            }
            .onDisappear { model.leave() }
    }
    private var working: Bool { model.busy || references.busy }

    private func forgetDevice() {
        confirmForget = false
        model.forgetDevice()
        if model.hasSavedConnection { model.reload(python: python, interactive: true) }
    }

    private func deviceName(_ address: String) -> String {
        address == RemarkableDevices.legacy ? "Saved device" : address
    }

    private func selectDevice(_ address: String) {
        let selected = !pairing && model.activeDevice == address
        pairing = false
        password = ""
        if !selected || !model.connected { model.chooseDevice(address, python: python) }
    }

    private var addDevice: some View {
        Button("Add device") {
            host = ""
            password = ""
            model.error = nil
            pairing = true
            model.connected = false
        }.buttonStyle(RemileActionStyle()).disabled(working)
    }

    private var devicePicker: some View {
        let selection = Binding(get: { pairing ? "" : model.activeDevice ?? "" }, set: selectDevice)
        let name = pairing ? nil : model.activeDevice.map(deviceName)
        return HStack {
            RemileMenuPicker(title: "Device", value: name ?? "Choose a device",
                             selection: selection, options: model.savedDevices, label: deviceName)
                .disabled(working)
            Spacer(minLength: 0)
            addDevice
        }
    }

    private var deviceList: some View {
        VStack(alignment: .leading, spacing: RemileControl.spacing) {
            HStack(spacing: RemileControl.spacing) {
                Text("Devices").font(RemileType.heading)
                Spacer(minLength: 0)
                addDevice
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.savedDevices, id: \.self) { address in
                        let name = deviceName(address)
                        let selected = !pairing && model.activeDevice == address
                        Button { selectDevice(address) } label: {
                            HStack(spacing: RemileControl.spacing) {
                                SymbolIcon(systemName: "ipad").accessibilityHidden(true)
                                Text(name).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                if selected { SymbolIcon(systemName: "checkmark").accessibilityHidden(true) }
                            }
                            .font(RemileType.control)
                            .padding(.horizontal, RemileControl.spacing)
                            .frame(minHeight: RemileControl.toolHit)
                            .background(selected ? RemileStyle.accent.opacity(0.16) : .clear,
                                        in: RoundedRectangle(cornerRadius: RemileRadius.control))
                            .contentShape(Rectangle())
                            .modifier(RemilePointerFeedback())
                        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                            .remileHelp(name).disabled(working)
                    }
                }.scrollContentGutter()
            }
        }
    }

    @ViewBuilder private var connectionDetail: some View {
        if model.hasSavedConnection && !model.connected && !pairing && model.busy {
            VStack(spacing: RemileControl.rowSpacing) {
                RemileProgress(model.phase.isEmpty ? "Connecting…" : model.phase, layout: .stacked)
                    .controlSize(.small)
                Button("Cancel") { model.cancel() }.buttonStyle(RemileActionStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        } else {
            connectionContent
        }
    }

    private var connectionContent: some View {
        VStack(alignment: .leading, spacing: RemileControl.spacing) {
            if model.connected && !pairing {
                HStack(spacing: RemileControl.spacing) {
                    Text("Folders").font(RemileType.heading)
                    Spacer()
                    Button("Refresh") { model.reload(python: python, interactive: true) }
                        .buttonStyle(RemileActionStyle()).disabled(working)
                }
                WorkspaceQueryField(hasQuery: !query.isEmpty, isFocused: queryFocused, clear: {
                    query = ""
                    queryFocused = true
                }) {
                    TextField("Find a folder", text: $query).focused($queryFocused)
                }
                RemarkableFolderPicker(items: model.documents, query: query, busy: working, selection: $selection)
            } else if model.hasSavedConnection && !pairing {
                if !working {
                    Button("Retry connection") { model.reload(python: python, interactive: true) }
                        .buttonStyle(RemileActionStyle())
                }
            } else {
                if pairing {
                    HStack(spacing: RemileControl.spacing) {
                        Text("Add device").font(RemileType.heading)
                        Spacer()
                        Button("Cancel") {
                            pairing = false
                            password = ""
                            model.reload(python: python, interactive: true)
                        }.buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(working)
                    }
                }
                TextField("Device address", text: $host).modifier(PreferenceFieldStyle()).disabled(working)
                HStack(spacing: RemileControl.spacing) {
                    SecureField("SSH password", text: $password).onSubmit(connect).disabled(working)
                    Button("Connect", action: connect).buttonStyle(RemileActionStyle(emphasis: .primary))
                        .disabled(!canConnect)
                }
            }
            if model.connected || working { connectionFooter }
            if let error = model.error ?? references.error {
                Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.error != nil || pairing || !model.hasSavedConnection {
                ExternalLink("Connection help", destination: URL(string: "https://pentagontoy.github.io/remile/extensions.html#remarkable")!)
                    .font(RemileType.caption)
            }
        }
    }

    private var maintenanceMenu: some View {
        RemileCommandMenu(title: "Connection options", iconOnly: true, commands: [
            .init(title: "Connection tools…") { showSetup = true }
        ] + (model.hasSavedConnection && !pairing ? [
            .init(title: "Forget selected device…", role: .destructive) { confirmForget = true }
        ] : [])) { SymbolIcon(systemName: "ellipsis") }
            .disabled(working).remileHelp("Connection options")
    }

    private var connectionFooter: some View {
        HStack(spacing: RemileControl.spacing) {
            if working {
                RemileProgress().controlSize(.small)
                Text(model.phase.isEmpty ? "Adding to Reference…" : model.phase).font(RemileType.caption)
                    .lineLimit(1).truncationMode(.middle)
            } else {
                Text(selection.count == 1 ? "1 folder" : "\(selection.count) folders")
                    .font(RemileType.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.busy {
                Button("Cancel") { model.cancel() }.buttonStyle(RemileActionStyle())
            } else if model.connected {
                Button("Add to Reference") {
                    model.connectFolders(selection, python: python, to: references) {
                        close()
                        showReference()
                    }
                }.buttonStyle(RemileActionStyle(emphasis: .primary))
                    .disabled(selection.isEmpty || references.busy)
            }
        }.frame(minHeight: RemileControl.toolHit)
    }
    private var canConnect: Bool {
        !working && !python.isEmpty && !password.isEmpty && !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private func connect() {
        guard canConnect else { return }
        let entered = password
        password = ""
        model.connectSSH(python: python, host: host.trimmingCharacters(in: .whitespacesAndNewlines), password: entered)
    }

}
