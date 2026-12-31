import AppKit
import SwiftUI
import XCTest
@testable import Remile

final class WorkspaceAppearanceTests: XCTestCase {
    func testRecentOpenDistinguishesMissingFilesFromDeniedAccess() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let file = root.appendingPathComponent("Preview.pdf")
        XCTAssertEqual(RecentOpenIssue.check(file), .missing(file))
        try Data().write(to: file)
        XCTAssertNil(RecentOpenIssue.check(file))
        if getuid() != 0 {
            try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
            XCTAssertEqual(RecentOpenIssue.check(file), .accessDenied(file))
        }
        let detachedVolume = URL(fileURLWithPath: "/Volumes/\(UUID().uuidString)/Preview.pdf")
        XCTAssertNil(RecentOpenIssue.check(detachedVolume))
        let cloudFile = manager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/CloudStorage/\(UUID().uuidString)/Preview.pdf")
        XCTAssertNil(RecentOpenIssue.check(cloudFile))
    }

    @MainActor func testModalSuppressesNativeTooltipsBehindIt() throws {
        _ = NSApplication.shared
        let recent = "/Fixture/Drafts/method.md"
        let dialogHelp = "Settings action"
        let frame = NSRect(x: 0, y: 0, width: 580, height: 420)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        func tooltips(in view: NSView) -> Set<String> {
            Set([view.toolTip].compactMap { $0 }).union(view.subviews.flatMap { tooltips(in: $0) })
        }

        func visibleTips(presented: Bool) -> Set<String> {
            let host = NSHostingView(rootView: Text("method.md")
                .remileHelp(recent)
                .environment(\.workspaceForeground, true)
                .frame(width: frame.width, height: frame.height)
                .remileModal(presented: presented) { _ in
                    Button("Done") {}.remileHelp(dialogHelp).padding(20)
                })
            host.frame = frame
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            return tooltips(in: host)
        }

        XCTAssertTrue(visibleTips(presented: false).contains(recent))
        let settings = visibleTips(presented: true)
        XCTAssertFalse(settings.contains(recent))
        XCTAssertTrue(settings.contains(dialogHelp))
        XCTAssertNil(window.attachedSheet)
        XCTAssertTrue(window.childWindows?.isEmpty != false)
    }

    @MainActor func testPopMigratesModernAndLoadsArtworkInBothAppearances() throws {
        XCTAssertEqual(WorkspaceVisualTheme.defaultTheme, .retro)
        XCTAssertEqual(WorkspaceVisualTheme.allCases, [.retro, .pop, .print])
        let suite = "remile.test.workspace-theme." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let preference = WorkspaceVisualTheme.preference
        try PortableSettings.apply(.init(preferences: [preference: .string("Modern")]), to: store)
        XCTAssertEqual(store.string(forKey: preference), "Pop")
        store.set("Modern", forKey: preference)
        XCTAssertEqual(PortableSettings.snapshot(store).preferences[preference], .string("Pop"))
        try PortableSettings.apply(.init(preferences: [preference: .string("Print")]), to: store)
        XCTAssertEqual(PortableSettings.snapshot(store).preferences[preference], .string("Print"))
        for dark in [false, true] {
            for scene in CoastScene.allCases {
                for prefix in ["cobalt-", "print-", "retro-"] {
                    let artwork = try XCTUnwrap(RemileArtwork.image(prefix + scene.rawValue, dark: dark))
                    XCTAssertEqual(artwork.size.width / artwork.size.height, scene.aspectRatio, accuracy: 0.001)
                }
            }
        }
    }

    @MainActor func testSharedBannerScalesWithTheSidebar() throws {
        _ = NSApplication.shared
        let suite = "remile.test.banner." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        store.set(true, forKey: "editor.sidebarArtwork")
        func bannerHeight(at width: CGFloat, theme: WorkspaceVisualTheme) -> CGFloat {
            let host = NSHostingController(rootView: RemileBrandCard().defaultAppStorage(store)
                .environment(\.workspaceVisualTheme, theme))
            return host.sizeThatFits(in: CGSize(width: width, height: 200)).height
        }
        let narrow = bannerHeight(at: 180, theme: .retro)
        let wide = bannerHeight(at: 320, theme: .retro)
        XCTAssertGreaterThan(wide, narrow + 16)
        XCTAssertLessThan(wide, 80)
        for theme in WorkspaceVisualTheme.allCases where theme != .retro {
            XCTAssertEqual(narrow, bannerHeight(at: 180, theme: theme), accuracy: 0.1)
            XCTAssertEqual(wide, bannerHeight(at: 320, theme: theme), accuracy: 0.1)
        }
    }

    @MainActor func testSidebarBeamStaysOffInDaylightAndClearOfWordmarkAtNight() throws {
        _ = NSApplication.shared
        try checkSidebarBeam(dark: false)
        try checkSidebarBeam(dark: true)
    }

    @MainActor private func checkSidebarBeam(dark: Bool) throws {
        let host = NSHostingView(rootView: Color.black
            .overlay { BeaconLight(scene: .sidebar, animates: false) }
            .environment(\.colorScheme, dark ? .dark : .light))
        host.frame = NSRect(x: 0, y: 0, width: 250, height: 58)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let row = Int(CGFloat(bitmap.pixelsHigh) * CoastScene.sidebar.anchor.y)
        func red(at fraction: CGFloat) throws -> CGFloat {
            let column = Int(CGFloat(bitmap.pixelsWide) * fraction)
            return try XCTUnwrap(bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB)).redComponent
        }
        XCTAssertLessThan(try red(at: 0.39), 0.02)
        if dark {
            let core = try red(at: 0.75)
            let middle = try red(at: 0.64)
            let fringe = try red(at: 0.50)
            XCTAssertGreaterThan(core, 0.2)
            XCTAssertGreaterThan(core, middle)
            XCTAssertGreaterThan(middle, fringe)
            XCTAssertLessThan(fringe, 0.10)
        } else {
            XCTAssertLessThan(try red(at: 0.75), 0.02)
        }
    }

    @MainActor func testSharedLabelWidthsFitEachWorkspaceTypeface() {
        _ = NSApplication.shared
        let themes = WorkspaceVisualTheme.allCases
        XCTAssertEqual(Set(themes.map { $0.typeface.appKit.rawValue }).count, themes.count)
        for theme in themes {
            for label in ["Home", "Reference", "Extensions", "Writer document", "WWW", "Move to Trash"] {
                for weight in [Font.Weight.regular, .semibold] {
                    let text = Text(label).font(theme.controlFont.weight(weight)).fixedSize()
                    let size = NSHostingController(rootView: text).sizeThatFits(in: CGSize(width: 500, height: 100))
                    XCTAssertLessThanOrEqual(size.width, RemileControl.labelWidth(label), "\(theme) \(label)")
                    XCTAssertLessThanOrEqual(size.height, RemileControl.height)
                }
            }
        }
    }

    @MainActor func testMenuIndicatorKeepsItsSlotWhileImporting() {
        _ = NSApplication.shared
        let label = "Import PDFs"
        var restingSize: CGSize?
        for theme in WorkspaceVisualTheme.allCases {
            for busy in [false, true] {
                let trigger = RemileMenuLabel(busy: busy) {
                    Text(label).frame(minWidth: RemileControl.labelWidth(label))
                }
                let host = NSHostingController(rootView: trigger.environment(\.workspaceVisualTheme, theme).fixedSize())
                let size = host.sizeThatFits(in: CGSize(width: 350, height: 100))
                XCTAssertEqual(size.height, RemileControl.height)
                if let restingSize {
                    XCTAssertEqual(size, restingSize, "\(theme) import menu shifted")
                } else { restingSize = size }
            }
        }
    }

    @MainActor func testTabsAndHomeBannerKeepTheirGeometryAcrossThemes() {
        _ = NSApplication.shared
        for width: CGFloat in [156, 250] {
            func tabSize(_ theme: WorkspaceVisualTheme, _ selected: String) -> CGSize {
                let tabs = WorkspaceTabs(title: "Project navigator", selection: .constant(selected),
                                         options: ["Files", "Groups", "Outline"], label: { $0 })
                return NSHostingController(rootView: tabs.environment(\.workspaceVisualTheme, theme))
                    .sizeThatFits(in: CGSize(width: width, height: 60))
            }
            let baseline = tabSize(.retro, "Files")
            for theme in WorkspaceVisualTheme.allCases where theme != .retro {
                XCTAssertEqual(tabSize(theme, "Outline"), baseline, "\(theme) tabs at width \(width)")
            }
        }
        // Check both sides of the layout and inset changes, then full width.
        for width: CGFloat in [639, 640, 739, 740, 1120] {
            func bannerHeight(_ theme: WorkspaceVisualTheme) -> CGFloat {
                let banner = HomePanorama(showsArtwork: true, width: width) {
                    Color.clear.frame(width: 100, height: RemileControl.height)
                }.fixedSize(horizontal: false, vertical: true) // Match Home's vertical scroll view.
                return NSHostingController(rootView: banner.environment(\.workspaceVisualTheme, theme))
                    .sizeThatFits(in: CGSize(width: width, height: 400)).height
            }
            let baseline = bannerHeight(.retro)
            // Only the stacked banner needs room for a full-width coast plus the actions.
            XCTAssertEqual(baseline > width / CoastScene.home.aspectRatio, width < 640, "Banner layout at width \(width)")
            for theme in WorkspaceVisualTheme.allCases where theme != .retro {
                XCTAssertEqual(bannerHeight(theme), baseline, accuracy: 0.5, "\(theme) banner at width \(width)")
            }
        }
    }

    @MainActor func testSettingsAndSidebarArtworkRenderInBothThemes() throws {
        _ = NSApplication.shared
        let suite = "remile.test.settings-style." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(AIConfiguration.Mode.manual.rawValue, forKey: "assistant.provider")
        let pages: [ReaderSettings.Page] = ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] == nil
            ? [.general, .surf] : ReaderSettings.Page.allCases
        for theme in WorkspaceVisualTheme.allCases {
            defaults.set(theme.rawValue, forKey: WorkspaceVisualTheme.preference)
            for dark in [false, true] {
                let name = theme.rawValue.lowercased() + (dark ? "-dark" : "-light")
                for page in pages {
                    let settings = theme.canvas.frame(width: 820, height: 660)
                        .readerSettings(isPresented: .constant(true), initialPage: page)
                    let prefix = page == .general ? "settings" : "settings-" + page.rawValue.lowercased()
                    try capture(settings.defaultAppStorage(defaults), theme: theme, dark: dark,
                                name: prefix + "-" + name, size: CGSize(width: 820, height: 660))
                }
                try capture(RemileBrandCard().defaultAppStorage(defaults), theme: theme, dark: dark,
                            name: "sidebar-" + name, size: CGSize(width: 248, height: 67))
                let harbour = ReferenceHarbour(size: CGSize(width: 230, height: 64), bottomInset: 0,
                                               canDrop: true, isDragging: false, expanded: .constant(true),
                                               dropTarget: .constant(false), receive: { _ in false })
                try capture(harbour.defaultAppStorage(defaults), theme: theme, dark: dark,
                            name: "harbour-" + name, size: CGSize(width: 230, height: 108))
                if ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] != nil {
                    let compactSize = CGSize(width: 440, height: 550)
                    for page in pages {
                        let compact = ReaderSettings(initialPage: page, windowSize: compactSize)
                        try capture(compact.defaultAppStorage(defaults), theme: theme, dark: dark,
                                    name: "settings-\(page.rawValue.lowercased())-compact-" + name, size: compactSize)
                    }
                    let illustratedHarbour = ReferenceHarbour(size: CGSize(width: 230, height: 230), bottomInset: 0,
                        canDrop: true, isDragging: false, expanded: .constant(true),
                        dropTarget: .constant(false), receive: { _ in false })
                    try capture(illustratedHarbour.defaultAppStorage(defaults), theme: theme, dark: dark,
                                name: "harbour-artwork-" + name, size: CGSize(width: 230, height: 274))
                }
            }
        }
    }

    @MainActor func testLibraryDialogFitsCompactWindowsInEveryAppearance() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = HomeModel(index: LibraryIndex(location: root.appendingPathComponent("search.sqlite")),
                              overleaf: OverleafLibrary(directory: root.appendingPathComponent("Overleaf")))
        model.summary = LibrarySummary(folders: (1...6).map { number in
            .init(id: String(number), path: "/Library/Folder \(number)", bookmark: Data())
        }, documents: 36, needsOCR: 2)
        let stages: [(String, LibraryProgress?)] = [
            ("idle", nil),
            ("ocr", .init(completed: 18, total: 29, name: "Scanned document.pdf", recognisingScans: true)),
            ("preparing", .init(completed: 0, total: 1, name: "Preparing search…", preparingSearch: true)),
        ]
        for dark in [false, true] {
            for size in [CGSize(width: 350, height: 240), CGSize(width: 760, height: 540)] {
                var heights: [String: CGFloat] = [:]
                for theme in WorkspaceVisualTheme.allCases {
                    for (stage, progress) in stages {
                        model.indexing = progress != nil
                        model.progress = progress
                        let library = LibraryManager(model: model, open: { _ in }, availableSize: size)
                        let host = NSHostingController(rootView: library.environment(\.workspaceVisualTheme, theme)
                            .environment(\.colorScheme, dark ? .dark : .light))
                        let fitted = host.sizeThatFits(in: size)
                        XCTAssertEqual(fitted.width, RemileDialogSize.management.width(in: size.width), accuracy: 1)
                        XCTAssertLessThanOrEqual(fitted.height, size.height - 31)
                        XCTAssertGreaterThan(fitted.height, 60)
                        if let previous = heights[stage] {
                            XCTAssertEqual(fitted.height, previous, accuracy: 0.5, "Library \(stage) shifts when switching theme")
                        } else {
                            heights[stage] = fitted.height
                        }
                        if ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] != nil {
                            let name = "library-\(stage)-" + theme.rawValue.lowercased()
                                + (dark ? "-dark-" : "-light-") + String(Int(size.width))
                            let modal = theme.canvas.frame(width: size.width, height: size.height)
                                .remileModal(presented: true) { _ in library }
                            try capture(modal, theme: theme, dark: dark, name: name, size: size)
                        }
                    }
                }
            }
        }
    }

    @MainActor func testAttachmentReviewFitsBothThemesAndWindowSizes() throws {
        _ = NSApplication.shared
        let paths = ["section-results-and-discussion.tex", "mesh-export.zip"]
        let review = OverleafFileChanges.Review(
            path: paths[0], entity: "fixture", local: Data("Results\nThe mean error was 4.1%.\n".utf8),
            overleaf: Data("Results\nThe mean error was 4.8%.\n".utf8), queued: nil
        )
        let previews = OverleafAttachmentPreviews(review)
        XCTAssertEqual(previews.source?.changeStarts.count, 1)
        let archive = OverleafAttachmentReviewLayout(paths: ["mesh-export.zip"], path: "mesh-export.zip",
            availableSize: CGSize(width: 1200, height: 740), choice: .constant(nil), review: nil,
            previews: nil, message: nil, applying: false, selectFile: { _ in }, close: {}, apply: {})
        XCTAssertEqual(NSHostingController(rootView: archive).view.fittingSize.width, RemileDialogSize.management.rawValue, accuracy: 1)
        for size in [CGSize(width: 1200, height: 740), CGSize(width: 520, height: 430)] {
            var baseline: CGSize?
            for theme in WorkspaceVisualTheme.allCases {
                for dark in [false, true] {
                    let settings = OverleafAttachmentReviewLayout(paths: paths, path: review.path, availableSize: size,
                        choice: .constant(.local), review: review, previews: previews, message: nil, applying: false,
                        selectFile: { _ in }, close: {}, apply: {})
                    let host = NSHostingController(rootView: settings.environment(\.workspaceVisualTheme, theme)
                        .environment(\.colorScheme, dark ? .dark : .light))
                    let fitted = host.view.fittingSize
                    XCTAssertEqual(fitted.width, RemileDialogSize.review.width(in: size.width), accuracy: 1)
                    XCTAssertLessThanOrEqual(fitted.height, size.height - 44)
                    if let baseline { XCTAssertEqual(fitted.height, baseline.height, accuracy: 2) }
                    else { baseline = fitted }
                    let name = "attachment-review-\(theme.rawValue.lowercased())-\(dark ? "dark" : "light")-\(Int(size.width))"
                    try capture(theme.canvas.frame(width: size.width, height: size.height)
                        .remileModal(presented: true) { _ in settings },
                        theme: theme, dark: dark, name: name, size: size)
                    let workspace = OverleafAttachmentReviewLayout(paths: paths, path: review.path, availableSize: size,
                        choice: .constant(.local), review: review, previews: previews, message: nil, applying: false,
                        selectFile: { _ in }, close: {}, apply: {}, workspace: true, stagedChoices: [review.path: .local])
                    try capture(workspace.frame(width: size.width, height: size.height),
                                theme: theme, dark: dark, name: "sync-" + name, size: size)
                }
            }
        }
    }

    @MainActor func testImportReviewRendersInBothThemes() throws {
        _ = NSApplication.shared
        let paper = ReferenceRecord(key: "Pitsch_nd_Large", fields: [
            "title": "Large-Eddy Simulation of Turbulent Combustion", "author": "Pitsch, Heinz"
        ], attachments: [ReferenceAttachment(name: "pitsch-2006.pdf", sha256: "", bytes: 0)])
        let book = ReferenceRecord(key: "Pope_2000_Turbulent", type: "book", fields: [
            "title": "Turbulent Flows", "author": "Pope, Stephen B.", "year": "2000"
        ])
        let items = [
            ReferenceImportReview.Item(record: paper, duplicateIDs: [], missing: ["year", "journal"]),
            ReferenceImportReview.Item(record: book, duplicateIDs: [UUID()], missing: [])
        ]
        let layouts: [(CGSize, RemileDialogSize)] = [
            (CGSize(width: 940, height: 560), .splitBrowser),
            (CGSize(width: 760, height: 500), .splitBrowser),
            (CGSize(width: 490, height: 450), .splitBrowser),
            (CGSize(width: 940, height: 560), .management)
        ]
        for (viewport, size) in layouts {
            for theme in WorkspaceVisualTheme.allCases {
                for dark in [false, true] {
                    let queue = size == .management ? Array(items.prefix(1)) : items
                    let pane = ReferenceImportReviewPane(model: ReferenceModel(), items: queue, size: size, viewport: viewport,
                                                         close: {}, edit: { _ in }, reviewDuplicates: { _ in })
                    let host = NSHostingController(rootView: pane.environment(\.workspaceVisualTheme, theme)
                        .environment(\.colorScheme, dark ? .dark : .light))
                    XCTAssertEqual(host.view.fittingSize.width, size.width(in: viewport.width), accuracy: 1)
                    let height: CGFloat = size == .management ? 344 : 376
                    XCTAssertEqual(host.view.fittingSize.height, size.height(height, in: viewport.height), accuracy: 1)
                    let label = size == .management ? "single" : "queue"
                    let name = "import-review-\(label)-\(theme.rawValue.lowercased())-\(dark ? "dark" : "light")-\(Int(viewport.width))"
                    try capture(theme.canvas.frame(width: viewport.width, height: viewport.height)
                        .remileModal(presented: true) { _ in pane }, theme: theme, dark: dark, name: name, size: viewport)
                }
            }
        }
    }

    @MainActor func testSearchRecoveryRendersInBothThemes() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] != nil else {
            throw XCTSkip("Set REMILE_SETTINGS_CAPTURES to capture Search recovery.")
        }
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "Hydrogen diffusion".write(to: folder.appendingPathComponent("Methods.md"), atomically: true, encoding: .utf8)
        let index = LibraryIndex(location: root.appendingPathComponent("search.sqlite"))
        try await index.add(folder)
        try await index.refresh { _ in }
        let model = HomeModel(index: index, overleaf: OverleafLibrary(directory: root.appendingPathComponent("Overleaf")))
        await model.load()
        func waitForResults() async throws {
            for _ in 0..<150 {
                if model.hasSubmittedSearch && !model.searching { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(model.hasSubmittedSearch)
        }
        model.query = "hydrogen"
        model.search()
        try await waitForResults()
        XCTAssertFalse(model.results.isEmpty)
        let filter = LibrarySearchFilter(fileName: "Unrelated")
        XCTAssertTrue(model.applySearchFilter(filter))
        try await waitForResults()
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertTrue(model.applySearchFilter(.init()))
        try await waitForResults()
        XCTAssertFalse(model.results.isEmpty)
        XCTAssertTrue(model.applySearchFilter(filter))
        try await waitForResults()
        XCTAssertTrue(model.results.isEmpty)
        for evidence in [false, true] {
            model.showingEvidence = evidence
            for width in [560, 1100] {
                for theme in WorkspaceVisualTheme.allCases {
                    for dark in [false, true] {
                        let name = "search-\(evidence ? "evidence" : "filtered")-\(theme.rawValue.lowercased())-\(dark ? "dark" : "light")-\(width)"
                        try capture(LibrarySearchView(model: model, open: { _ in }, goHome: {}),
                                    theme: theme, dark: dark, name: name, size: CGSize(width: width, height: 500))
                    }
                }
            }
        }
    }

    @MainActor func testOverleafAccountDialogFitsNarrowAndWideWindows() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let accounts = [
            OverleafLibrary.Account(id: UUID(), name: "University account"),
            OverleafLibrary.Account(id: UUID(), name: "Personal account", plan: .free)
        ]
        try JSONEncoder().encode(accounts).write(to: root.appendingPathComponent("accounts.json"))
        let library = OverleafLibrary(directory: root)
        for viewport in [CGSize(width: 380, height: 400), CGSize(width: 490, height: 420), CGSize(width: 950, height: 600)] {
            for theme in WorkspaceVisualTheme.allCases {
                for dark in [false, true] {
                    let pane = OverleafAccountManager(library: library, selected: accounts.first?.id, prepareRemoval: { _ in false }, close: {})
                        .environment(\.remileDialogViewport, viewport)
                    let controller = NSHostingController(rootView: pane.environment(\.workspaceVisualTheme, theme)
                        .environment(\.colorScheme, dark ? .dark : .light))
                    let fitted = controller.sizeThatFits(in: viewport)
                    XCTAssertEqual(fitted.width, RemileDialogSize.splitBrowser.width(in: viewport.width), accuracy: 1)
                    XCTAssertEqual(fitted.height, RemileDialogSize.splitBrowser.height(500, in: viewport.height), accuracy: 1)
                    let name = "overleaf-accounts-\(theme.rawValue.lowercased())-\(dark ? "dark" : "light")-\(Int(viewport.width))"
                    try capture(theme.canvas.frame(width: viewport.width, height: viewport.height)
                        .remileModal(presented: true) { _ in pane }, theme: theme, dark: dark, name: name, size: viewport)
                    if viewport.width < 640, ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] != nil {
                        let empty = OverleafLibrary(directory: root.appendingPathComponent("empty"))
                        for (suffix, source) in [("-free", library), ("-new", empty)] {
                            let dialog = OverleafAccountManager(library: source, selected: source.accounts.last?.id,
                                                                 prepareRemoval: { _ in false }, close: {})
                            try capture(theme.canvas.frame(width: viewport.width, height: viewport.height)
                                .remileModal(presented: true) { _ in dialog }, theme: theme, dark: dark,
                                name: name + suffix, size: viewport)
                        }
                    }
                }
            }
        }
    }

    @MainActor private func capture<Content: View>(_ content: Content, theme: WorkspaceVisualTheme,
                                                   dark: Bool, name: String, size: CGSize) throws {
        let host = NSHostingView(rootView: content.environment(\.workspaceVisualTheme, theme)
            .environment(\.colorScheme, dark ? .dark : .light))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let directory = ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] {
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }
    }

    @MainActor func testWorkspacesRenderAtCompactAndStandardWidths() throws {
        guard ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] != nil else {
            throw XCTSkip("Set REMILE_SETTINGS_CAPTURES to capture Home and Writer.")
        }
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = HomeModel(index: LibraryIndex(location: root.appendingPathComponent("search.sqlite")),
                             overleaf: OverleafLibrary(directory: root.appendingPathComponent("Overleaf")))
        home.recent = ["Paper3/method.md", "Notes/Field notes.md", "Reports/Annual report.docx",
                       "Paper3/Manuscript.tex", "Downloads/Workshop.pdf", "Notes/Meeting minutes.md",
                       "Reading/References.pdf", "Paper3/Appendix.tex", "Reading/Reading list.md"]
            .map { URL(fileURLWithPath: "/Documents").appendingPathComponent($0) }
        let dashboard = HomeDashboard(model: home, open: { _ in }, copyLocalID: { _, _ in }, clearHistory: {})
        // Compare the same Home viewport without triggering its short-window layout.
        for dark in [false, true] {
            let banners = VStack(spacing: 0) {
                ForEach(WorkspaceVisualTheme.allCases, id: \.rawValue) { theme in
                    dashboard.environment(\.workspaceVisualTheme, theme)
                        .frame(width: 1200, height: 720)
                        .frame(height: 272, alignment: .top).clipped()
                }
            }
            try capture(banners, theme: .retro, dark: dark, name: dark ? "banners-dark" : "banners-light",
                        size: CGSize(width: 1200, height: 272 * WorkspaceVisualTheme.allCases.count))
        }
        let texRoot = root.appendingPathComponent("LaTeX")
        try FileManager.default.createDirectory(at: texRoot, withIntermediateDirectories: false)
        try "\\documentclass{article}\n\\begin{document}A quiet page.\\end{document}"
            .write(to: texRoot.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        let tex = try TeXProject(texRoot, historyEnabled: false)
        for theme in WorkspaceVisualTheme.allCases {
            for dark in [false, true] {
                for (width, height) in [(560, 760), (640, 740), (850, 620), (1200, 620), (1200, 760)] {
                    let suffix = theme.rawValue.lowercased() + (dark ? "-dark-" : "-light-") + "\(width)x\(height)"
                    let size = CGSize(width: width, height: height)
                    let homeView = VStack(spacing: 0) {
                        WorkspaceNavigation(model: home)
                        dashboard
                    }
                    try capture(homeView, theme: theme, dark: dark, name: "home-" + suffix, size: size)
                    if height == 760 {
                        try capture(WriterWorkspace(model: WriterModel(), goHome: {}), theme: theme, dark: dark,
                                    name: "writer-" + suffix, size: size)
                        for compiling in [false, true] {
                            tex.compiling = compiling
                            try capture(TeXWorkspace(project: tex, close: {}), theme: theme, dark: dark,
                                        name: (compiling ? "latex-busy-" : "latex-idle-") + suffix,
                                        size: CGSize(width: width, height: 380))
                        }
                        tex.compiling = false
                    }
                }
            }
        }
    }

    @MainActor func testHomeWithoutArtworkAndWithLongNames() throws {
        guard ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] != nil else {
            throw XCTSkip("Set REMILE_SETTINGS_CAPTURES to capture Home.")
        }
        let suite = UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let home = RemileWindows().makeHome(recordRecent: false)
        let dashboard = HomeDashboard(model: home, open: { _ in }, copyLocalID: { _, _ in }, clearHistory: {})
            .defaultAppStorage(store)
        for theme in WorkspaceVisualTheme.allCases {
            for empty in [true, false] {
                store.set(!empty, forKey: "editor.sidebarArtwork")
                home.recent = empty ? [] : [URL(fileURLWithPath: "/Documents/Research/Convergence of a numerical method for turbulent flows — revised manuscript.tex")]
                let name = (empty ? "empty-" : "long-") + theme.rawValue.lowercased()
                try capture(dashboard, theme: theme, dark: theme == .retro, name: name,
                            size: CGSize(width: 640, height: 640))
            }
        }
    }

    @MainActor func testLaTeXTitleStaysInWindowMenu() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "Hello".write(to: root.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        let home = RemileWindows().makeHome(recordRecent: false)
        home.texProject = try TeXProject(root, historyEnabled: false)
        home.resumeEditor()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.title = "My paper"
        let host = NSHostingView(rootView: WindowCloseGuard(reader: home.reader, home: home))
        window.contentView = host
        defer {
            RemileWindows.shared.remove(window)
            window.contentView = nil
        }
        host.layoutSubtreeIfNeeded()
        for _ in 0..<20 where window.titleVisibility != .hidden { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(window.titleVisibility, .hidden)
        XCTAssertEqual(window.title, "My paper")
        home.takeTour()
        host.rootView = WindowCloseGuard(reader: home.reader, home: home)
        host.layoutSubtreeIfNeeded()
        for _ in 0..<20 where window.titleVisibility != .visible { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(window.titleVisibility, .visible)
    }

    @MainActor func testCompileControlKeepsItsSizeAcrossThemesAndStates() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try "\\documentclass{article}\n\\begin{document}Hello.\\end{document}"
            .write(to: root.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        let proposal = CGSize(width: 350, height: 60)
        for compact in [false, true] {
            var reference: CGSize?
            for theme in WorkspaceVisualTheme.allCases {
                for compiling in [false, true] {
                    project.compiling = compiling
                    let control = TeXCompileControl(project: project, compact: compact,
                                                    recompile: .init(title: "Recompile from scratch"), compile: {})
                    let host = NSHostingController(rootView: control.environment(\.workspaceVisualTheme, theme))
                    let measured = host.sizeThatFits(in: proposal)
                    XCTAssertEqual(measured.height, RemileControl.toolHit, accuracy: 0.1)
                    if let reference {
                        XCTAssertEqual(measured.width, reference.width, accuracy: 0.1)
                    } else { reference = measured }
                }
            }
        }
    }

    @MainActor func testDropdownTriggerDismissesOnceAndOutsideClickPassesThrough() async throws {
        _ = NSApplication.shared
        let frame = CGRect(x: -3000, y: -3000, width: 400, height: 300)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let container = NSView(frame: CGRect(origin: .zero, size: frame.size))
        let trigger = NSView(frame: CGRect(x: 34, y: 180, width: 32, height: 32))
        container.addSubview(trigger)
        window.contentView = container
        defer { window.close() }

        let menu = RemileDropdownPanel<Text>.Coordinator()
        var presented = false
        menu.isPresented = Binding(get: { presented }, set: { presented = $0 })
        defer { menu.close() }

        func click(in window: NSWindow, at point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                            timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }

        for theme in WorkspaceVisualTheme.allCases {
            for closeOnTrigger in [true, false] {
                presented = true
                menu.present(Text("Example"), from: trigger, edge: .bottom, nativeShadow: theme != .pop,
                             dismissOnTriggerClick: true)
                await Task.yield()
                let panel = try XCTUnwrap(window.childWindows?.first)
                XCTAssertEqual(window.childWindows?.count, 1)
                XCTAssertEqual(panel.styleMask, .borderless)
                XCTAssertFalse(panel.isOpaque)
                XCTAssertEqual(panel.backgroundColor?.alphaComponent, 0)
                let inside = try click(in: panel, at: CGPoint(x: 5, y: 5))
                XCTAssertTrue(menu.routeClick(inside) === inside)
                XCTAssertTrue(presented)

                let point = closeOnTrigger ? CGPoint(x: trigger.bounds.midX, y: trigger.bounds.midY) : CGPoint(x: 150, y: 80)
                let event = try click(in: window, at: trigger.convert(point, to: nil))
                let routed = menu.routeClick(event)
                if closeOnTrigger { XCTAssertNil(routed) }
                else { XCTAssertTrue(routed === event) }
                XCTAssertFalse(presented)
                XCTAssertTrue(window.childWindows?.isEmpty != false)
            }
        }
    }

    @MainActor func testTourRestartsOnlyInTheChosenWindow() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = OverleafLibrary(directory: root.appendingPathComponent("Overleaf"))
        let index = LibraryIndex(location: root.appendingPathComponent("search.sqlite"))
        let first = HomeModel(index: index, overleaf: library)
        let second = HomeModel(index: index, overleaf: library)
        first.showWorkspace(.search)
        second.showWorkspace(.search)
        first.tour.step = 2
        first.takeTour()
        XCTAssertEqual(first.page, .home)
        XCTAssertEqual(first.tour.step, 0)
        XCTAssertTrue(first.tour.replay)
        XCTAssertEqual(second.page, .search)
        XCTAssertFalse(second.tour.replay)
    }

    @MainActor func testTourOutlineFitsAtBothWindowEdges() throws {
        let viewport = CGRect(x: 0, y: 0, width: 560, height: 450)
        let leading = CGRect(x: 12, y: 4, width: 76, height: 34)
        let trailing = CGRect(x: 526, y: 4, width: 32, height: 34)
        for target in [leading, trailing] {
            let outline = try XCTUnwrap(WelcomeTour.highlightRect(for: target, in: viewport))
            XCTAssertTrue(viewport.insetBy(dx: 1, dy: 1).contains(outline))
            XCTAssertEqual(outline, target)
        }
        let clipped = try XCTUnwrap(WelcomeTour.highlightRect(for: trailing.offsetBy(dx: 12, dy: 0), in: viewport))
        XCTAssertEqual(clipped.maxX, viewport.maxX - 1)
        XCTAssertNil(WelcomeTour.highlightRect(for: trailing.offsetBy(dx: 60, dy: 0), in: viewport))
    }

    @MainActor func testTourCardFollowsTheTargetAndStaysInsideTheWindow() {
        let viewport = CGRect(x: 0, y: 0, width: 560, height: 450)
        let card = CGSize(width: 360, height: 158)
        let first = CGRect(x: 25, y: 253, width: 168, height: 34)
        let settings = CGRect(x: 506, y: 5, width: 32, height: 38)
        let source = CGRect(origin: WelcomeTour.cardOrigin(for: first, card: card, in: viewport), size: card)
        let destination = CGRect(origin: WelcomeTour.cardOrigin(for: settings, card: card, in: viewport), size: card)
        XCTAssertEqual(source.maxY, first.minY - 12)
        XCTAssertEqual(destination.minY, settings.maxY + 12)
        XCTAssertLessThan(source.minX, destination.minX)
        XCTAssertTrue(viewport.insetBy(dx: 16, dy: 16).contains(source))
        XCTAssertTrue(viewport.insetBy(dx: 16, dy: 16).contains(destination))
    }

    @MainActor func testRestoringPreferencesKeepsStorageAndFirstRunState() throws {
        let suite = "remile.test.restore-preferences." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let width = WorkspaceLayout.key("LaTeX source")
        let nonPortableWidth = WorkspaceLayout.key("conversion files")
        store.set("Dark", forKey: ReaderAppearance.preference)
        store.set(250, forKey: width)
        store.set(205, forKey: nonPortableWidth)
        store.set(true, forKey: WelcomeTour.completedPreference)
        store.set("/fixture/shared/remile", forKey: StorageLocation.preference)

        PortableSettings.restoreDefaults(in: store)

        XCTAssertEqual(PortableSettings.snapshot(store).preferences[ReaderAppearance.preference], .string("System"))
        XCTAssertNil(store.object(forKey: width))
        XCTAssertNil(store.object(forKey: nonPortableWidth))
        XCTAssertTrue(store.bool(forKey: WelcomeTour.completedPreference))
        XCTAssertEqual(store.string(forKey: StorageLocation.preference), "/fixture/shared/remile")
    }
}
