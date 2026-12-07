import SwiftUI
import AppKit

@MainActor
final class RemileDelegate: NSObject, NSApplicationDelegate {
    private var automationTask: Task<Void, Never>?
    func bind() {
        guard automationTask == nil else { return }
        Task.detached(priority: .utility) { RetiredPublisherSession.clear(); TeXCache.prune() }
        Task.detached(priority: .utility) {
            if StoragePaths.warmConfiguredStorage() {
                await MainActor.run { NotificationCenter.default.post(name: StoragePaths.changed, object: nil) }
            }
        }
        automationTask = Task { @MainActor in
            await EditorBridge.serve({ RemileWindows.shared.active }, showHome: { RemileWindows.shared.requestHome() })
        }
    }
    func applicationWillTerminate(_ notification: Notification) { automationTask?.cancel() }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for home in RemileWindows.shared.models {
            if home.writer?.confirmLeaving() == false || !home.pdfSearchEditing.confirmLeaving() || home.texProject?.confirmLeaving() == false || !home.reader.confirmLeaving() { return .terminateCancel }
        }
        return .terminateNow
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { RemileWindows.shared.openExternalDocument(url) }
    }
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let item = NSMenuItem(title: "New Window", action: #selector(newWindow), keyEquivalent: "")
        item.target = self; menu.addItem(item)
        return menu
    }
    @objc private func newWindow() { RemileWindows.shared.createWindow?(); NSApp.activate(ignoringOtherApps: true) }
}

@main
struct RemileEntry {
    @MainActor private static var storageUpdated = false

    @MainActor static func takeStorageUpdate() -> Bool {
        defer { storageUpdated = false }
        return storageUpdated
    }

    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--cli" { exit(EditorCLI.run(Array(CommandLine.arguments.dropFirst(2)))) }
        if AppInstallation.runIfNeeded() { return }
        do { try LegacyMigration.run() }
        catch { let alert = NSAlert(); alert.messageText = "Could not migrate your library"; alert.informativeText = error.localizedDescription + " Your previous data is unchanged."; alert.runModal(); return }
        if let change = UserDefaults.standard.data(forKey: StoragePaths.pendingFolder), !change.isEmpty {
            applyStorageChange("remile", keys: [StoragePaths.pendingFolder]) {
                try StoragePaths.applyPendingFolder()
                storageUpdated = true
            }
        }
        applyStorageChange("Storage", keys: [StorageLocation.pendingPreference]) { try StoragePaths.applyPendingStorage() }
        applyStorageChange("Reference", keys: [StoragePaths.pendingReferencePreference, StoragePaths.pendingReferenceOpen]) { try StoragePaths.applyPendingReference() }
        OverleafLibrary.clearAbandonedManualReviews()
        RemileApp.main()
    }
    @MainActor private static func applyStorageChange(_ label: String, keys: [String], _ apply: () throws -> Void) {
        do { try apply() }
        catch {
            let alert = NSAlert(); alert.messageText = "Could not change the " + label + " folder"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "Keep Current Folder"); alert.addButton(withTitle: "Try Next Launch")
            if alert.runModal() == .alertFirstButtonReturn { keys.forEach(UserDefaults.standard.removeObject(forKey:)) }
        }
    }
}

struct RemileApp: App {
    @NSApplicationDelegateAdaptor(RemileDelegate.self) private var delegate
    var body: some Scene {
        WindowGroup("remile.", id: "home") { RemileWindow(delegate: delegate) }
            .defaultSize(width: 1120, height: 800)
            .commands { RemileCommands(); WorkspaceCommands() }
        Settings { ReaderSettings().modifier(ReaderAppearanceModifier()).modifier(NetworkAccessScope()) }
    }
}

private struct RemileWindow: View {
    let delegate: RemileDelegate
    @StateObject private var home = RemileWindows.shared.makeHome()
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(AnimationPolicy.preference) private var animations = true
    @State private var showsStorageUpdate = false

    var body: some View {
        ReadingShell(home: home, reader: home.reader).modifier(ReaderAppearanceModifier()).modifier(NetworkAccessScope())
            .onAppear { RemileWindows.shared.createWindow = { openWindow(id: "home") }; delegate.bind() }
            .overlay(alignment: .top) {
                if showsStorageUpdate {
                    SymbolLabel("Storage location updated", systemImage: "checkmark.circle")
                        .font(RemileType.control)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: RemileRadius.card))
                        .padding(.top, 12)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .task {
                guard RemileEntry.takeStorageUpdate() else { return }
                let animation = animations && !reduceMotion ? RemileMotion.panel : nil
                withAnimation(animation) { showsStorageUpdate = true }
                try? await Task.sleep(for: .seconds(3))
                withAnimation(animation) { showsStorageUpdate = false }
            }
    }
}

private struct RemileCommands: Commands {
    @ObservedObject private var windows = RemileWindows.shared
    var body: some Commands {
        if let model = windows.active { HomeCommands(model: model) }
        else {
            CommandGroup(replacing: .newItem) {
                Button("New Window") { windows.createWindow?() }.keyboardShortcut("n", modifiers: [.command, .shift])
                Divider()
                Button("New Markdown") { windows.perform { $0.newMarkdown() } }.keyboardShortcut("n")
                Button("Open…") { windows.perform { if let url = $0.chooseDocument() { $0.open(url) } } }.keyboardShortcut("o")
            }
        }
    }
}

private struct HomeCommands: Commands {
    @ObservedObject var model: HomeModel
    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("remile. User Guide") { model.guidePresented = true }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Window") { RemileWindows.shared.createWindow?() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("Writer") { model.newWriter() }
            Button("New Markdown") { model.newMarkdown() }.keyboardShortcut("n")
            Button("Open LaTeX Project…") { model.chooseTeX() }
            Divider()
            Button("Open…") { if let url = model.chooseDocument() { model.open(url) } }.keyboardShortcut("o")
        }
        CommandGroup(after: .importExport) {
            Button("Convert to PDF…") { model.presentConversion() }
            Button("Compress PDF…") { model.presentCompression(!model.reader.dirty && model.reader.url?.pathExtension.lowercased() == "pdf" ? model.reader.url : nil) }
            Button("Combine PDFs…") { model.create(.combine, open: model.open) }
        }
        CommandGroup(replacing: .printItem) {
            Button("Print…") { if model.page == .writer { model.writer?.printDocument() } else { NotificationCenter.default.post(name: Notification.Name("remile.print"), object: model.reader) } }.keyboardShortcut("p")
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { if model.page == .writer { model.writer?.save() } else if let project = model.texProject { project.save() } else { model.reader.save() } }.keyboardShortcut("s")
            Button(model.page == .writer ? "Save As…" : "Save a Copy…") { if model.page == .writer, let writer = model.writer { writer.saveAs() } else { model.reader.saveCopy() } }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(model.texProject != nil)
        }
        CommandGroup(after: .saveItem) {
            Button(model.texProject == nil ? "Close Document" : "Close Tab") {
                if model.page == .writer { if model.writer?.confirmLeaving() != false { model.writer = nil; model.page = .home } }
                else if let project = model.texProject { if !project.closeSelectedFileTab() { model.closeTeX() } }
                else if model.reader.url != nil { model.reader.close() }
                else { NSApp.keyWindow?.performClose(nil) }
            }.keyboardShortcut("w")
        }
        CommandGroup(after: .textEditing) {
            Button("Toggle Comment") { NotificationCenter.default.post(name: Notification.Name("remile.toggleComment"), object: model.texProject) }.keyboardShortcut("/").disabled(model.texProject == nil)
        }
        CommandGroup(after: .newItem) {
            Button("Home") { guard model.closeTeX(), model.reader.close() else { return }; model.page = .home }.keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Search Library") { guard model.closeTeX(), model.reader.close() else { return }; model.page = .search }.keyboardShortcut("f", modifiers: [.command, .shift])
        }
    }
}
