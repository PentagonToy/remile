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

    @MainActor func testSharedBannerScalesWithTheSidebar() throws {
        _ = NSApplication.shared
        let suite = "remile.test.banner." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        store.set(true, forKey: "editor.sidebarArtwork")
        let host = NSHostingController(rootView: RemileBrandCard(layout: .banner).defaultAppStorage(store))
        let narrow = host.sizeThatFits(in: CGSize(width: 180, height: 200))
        let wide = host.sizeThatFits(in: CGSize(width: 320, height: 200))
        XCTAssertGreaterThan(wide.height, narrow.height + 16)
        XCTAssertLessThan(wide.height, 80)
    }

    @MainActor func testTourOutlineFitsAtBothWindowEdges() throws {
        let viewport = CGRect(x: 0, y: 0, width: 560, height: 450)
        let leading = CGRect(x: 12, y: 4, width: 76, height: 34)
        let trailing = CGRect(x: 526, y: 4, width: 32, height: 34)
        for target in [leading, trailing] {
            let outline = try XCTUnwrap(WelcomeTour.highlightRect(for: target, in: viewport))
            XCTAssertTrue(viewport.insetBy(dx: 1, dy: 1).contains(outline))
            XCTAssertTrue(outline.contains(target))
            XCTAssertEqual(outline.minY, 1)
        }
        XCTAssertNil(WelcomeTour.highlightRect(for: trailing.offsetBy(dx: 60, dy: 0), in: viewport))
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
