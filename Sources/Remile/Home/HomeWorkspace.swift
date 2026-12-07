import AppKit
import SwiftUI

struct HomeWorkspace: View {
    @ObservedObject var model: HomeModel
    var loadOnAppear = true
    var showsNavigation = true
    var tourProgress: WelcomeTourProgress? = nil
    private var tour: WelcomeTourProgress { tourProgress ?? ownedTour }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var overleaf: OverleafLibrary
    @State private var clearHistory = false
    @StateObject private var ownedTour = WelcomeTourProgress()
    @AppStorage(AnimationPolicy.preference) private var animations = true

    init(model: HomeModel, loadOnAppear: Bool = true, tourProgress: WelcomeTourProgress? = nil, showsNavigation: Bool = true) {
        self.model = model
        self.loadOnAppear = loadOnAppear
        self.tourProgress = tourProgress
        self.showsNavigation = showsNavigation
        _overleaf = ObservedObject(wrappedValue: model.overleaf)
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsNavigation { WorkspaceNavigation(model: model) }
            workspace
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .modifier(WelcomeTour(enabled: showsNavigation && (loadOnAppear || tourProgress != nil) && model.page == .home
                             && !model.settingsPresented && !model.guidePresented && !overleaf.presented && !overleaf.browsing,
                             openGuide: { model.guidePresented = true }, progress: tour))
        .animation(reduceMotion || !animations ? nil : RemileMotion.navigation, value: model.page)
        .background(RemileStyle.background).tint(RemileStyle.accent)
        .frame(minWidth: showsNavigation ? 560 : nil, minHeight: showsNavigation ? 450 : nil)
        .task { if loadOnAppear { await model.load() } }
        .sheet(isPresented: Binding(get: { showsNavigation && model.settingsPresented }, set: { model.settingsPresented = $0 })) { ReaderSettings() }
        .onReceive(NotificationCenter.default.publisher(for: .remileReplayTour)) { _ in if showsNavigation { model.showWorkspace(.home) } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshRecent() }
        .alert("Unable to complete the task", isPresented: Binding(get: { model.error != nil && !model.libraryPresented }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .alert("Delete local editing history?", isPresented: $clearHistory) {
            Button("Cancel", role: .cancel) { }
            Button("Move history to Trash", role: .destructive) {
                do { try TeXHistory.clearAll(); model.texProject?.revisions = [] }
                catch { model.error = error.localizedDescription }
            }
        } message: { Text("Move local LaTeX revisions to Trash. Your project files stay in place.") }

    }
    private var workspace: some View {
        ZStack {
            if overleaf.browsing {
                OverleafLibraryWorkspace(library: overleaf, open: model.openTeX, prepareRemoval: { root in
                    if model.texProject?.root == root, !model.closeTeX(retainConnection: false) { return false }
                    model.removeRecent(root)
                    return true
                }, isOpen: { root in
                    model.texProject?.root == root || RemileWindows.shared.models.contains { $0.texProject?.root == root }
                }, didRemove: model.removeRecent, showsWorkspaceBack: false)
                .modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
            } else if model.page == .reference {
                ReferenceWorkspace(model: model.references, goHome: nil, openPDF: model.openReferencePDF).modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
            } else if model.page == .search {
                LibrarySearchView(model: model, open: { model.openLibraryDocument($0, from: .search) })
                    .modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
            } else if model.page == .extensions {
                ExtensionsWorkspace(references: model.references, showReference: { model.showWorkspace(.reference) })
                    .modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
            } else {
                HomeDashboard(model: model, tour: tour, open: open, copyLocalID: copyLocalID,
                              clearHistory: { clearHistory = true })
                    .modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
            }
        }
        .animation(reduceMotion || !animations ? nil : RemileMotion.navigation, value: overleaf.browsing)
    }

    private func open(_ url: URL) { model.open(url) }
    private func copyLocalID(_ url: URL, kind: LocalDocumentIDs.Kind) {
        Task { @MainActor in
            do {
                let id = try await Task.detached {
                    try LocalDocumentIDs.register(url, kind: kind)
                }.value
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(id, forType: .string)
            } catch { model.error = error.localizedDescription }
        }
    }
}
