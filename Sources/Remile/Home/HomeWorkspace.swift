import AppKit
import SwiftUI

struct HomeWorkspace: View {
    @Environment(\.workspaceVisualTheme) private var theme
    @ObservedObject var model: HomeModel
    var loadOnAppear = true
    var showsNavigation = true
    var tourProgress: WelcomeTourProgress? = nil
    private var tour: WelcomeTourProgress { tourProgress ?? ownedTour }
    @RemileMotionDisabled private var reduceMotion
    @ObservedObject private var overleaf: OverleafLibrary
    @State private var clearHistory = false
    @State private var surfTraySelection: Set<UUID>?
    @StateObject private var ownedTour = WelcomeTourProgress()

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
                             progress: tour))
        .animation(reduceMotion ? nil : RemileMotion.navigation, value: model.page)
        .background(theme.canvas).tint(RemileStyle.accent)
        .frame(minWidth: showsNavigation ? 560 : nil, minHeight: showsNavigation ? 450 : nil)
        .task { if loadOnAppear { await model.load() } }
        .readerSettings(isPresented: Binding(get: { showsNavigation && model.settingsPresented }, set: { model.settingsPresented = $0 }),
                        initialPage: model.settingsPage ?? .general)
        .onReceive(NotificationCenter.default.publisher(for: .remileReplayTour)) { _ in if showsNavigation { model.showWorkspace(.home) } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshRecent() }
        .remileNotice("Unable to complete the task", message: $model.error, when: !model.libraryPresented)
        .remileModal(presented: clearHistory) { size in
            RemilePrompt(title: "Delete local editing history?", actionTitle: "Move history to Trash",
                         availableWidth: size.width, destructive: true, cancel: { clearHistory = false },
                         confirm: {
                             clearHistory = false
                             do { try TeXHistory.clearAll(); model.texProject?.revisions = [] }
                             catch { model.error = error.localizedDescription }
                         }) {
                Text("Move local LaTeX revisions to Trash. Your project files stay in place.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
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
                ReferenceWorkspace(model: model.references, goHome: nil, openPDF: model.openReferencePDF) { papers in
                    let selection = SurfDownloadTray.shared.add(papers)
                    guard !selection.isEmpty else { return }
                    surfTraySelection = selection
                    model.showWorkspace(.surf)
                }
                .modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
            } else if model.page == .search {
                LibrarySearchView(model: model, open: { model.openLibraryDocument($0, from: .search) })
                    .modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
            } else if model.page == .surf {
                SurfWorkspace(incomingTraySelection: $surfTraySelection, returnToReference: { model.showWorkspace(.reference) })
                    .modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
            } else if model.page == .shelter {
                ShelterWorkspace(vault: model.shelter).modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
            } else if model.page == .extensions {
                ExtensionsWorkspace(references: model.references, showReference: { model.showWorkspace(.reference) },
                                    focusedExtension: model.focusedExtension)
                    .modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
            } else {
                HomeDashboard(model: model, open: open, copyLocalID: copyLocalID,
                              clearHistory: { clearHistory = true },
                              startTour: { tour.step = 0; tour.replay = true })
                    .modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
            }
        }
        .animation(reduceMotion ? nil : RemileMotion.navigation, value: overleaf.browsing)
    }

    private func open(_ url: URL) { model.open(url) }
    private func copyLocalID(_ url: URL, kind: LocalDocumentIDs.Kind) {
        LocalDocumentIDs.copy(url, kind: kind) { model.error = $0 }
    }
}
