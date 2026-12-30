import AppKit
import SwiftUI
import XCTest
@testable import Remile

private final class UnavailableZoteroProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)) }
    override func stopLoading() {}
}

final class ExtensionPanelTests: XCTestCase {
    @MainActor func testManagePanelsStayInsideWorkspaceWindow() async throws {
        let suite = "ExtensionPanelTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: AnimationPolicy.preference)
        let devices = RemarkableDevices(defaults: defaults)
        devices.save("test-tablet.local")
        let cloud = RemarkableExtensionModel(devices: devices)
        cloud.loadDevices()
        cloud.busy = true
        cloud.phase = "Loading documents…"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UnavailableZoteroProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let zotero = ZoteroExtensionModel(client: ZoteroLocalClient(session: session))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let references = ReferenceModel(repository: ReferenceRepository(root: root))
        let sizes = [CGSize(width: 560, height: 500), CGSize(width: 1000, height: 660)]

        for size in sizes {
            let loading = try await capture(
                ExtensionsWorkspace(references: references, showReference: {}, initialPanel: .remarkable, cloud: cloud),
                defaults: defaults, size: size, name: "remarkable-loading-\(Int(size.width))")
            let indicator = try progressInk(in: loading, size: size)
            let hasSidebar = RemileDialogSize.splitBrowser.width(in: size.width) >= RemileDialogSize.splitBrowser.rawValue
            let detailCentre = hasSidebar ? (size.width + 200 + 2 * RemileControl.rowSpacing + 1) / 2 : size.width / 2
            XCTAssertEqual(indicator.midX, detailCentre, accuracy: 6, "Centre the spinner in the detail pane")
            XCTAssertGreaterThan(indicator.midY, size.height * 0.38, "Keep loading away from the top of the pane")
            XCTAssertLessThan(indicator.midY, size.height * 0.60, "Keep loading near the centre of the pane")

            _ = try await capture(
                ExtensionsWorkspace(references: references, showReference: {}, initialPanel: .zotero, zotero: zotero),
                defaults: defaults, size: size, name: "zotero-connection-\(Int(size.width))")
        }
        for (theme, dark) in [(WorkspaceVisualTheme.pop, false), (.retro, false), (.retro, true)] {
            let size = sizes[0]
            let appearance = theme.rawValue.lowercased() + (dark ? "-dark" : "-light")
            _ = try await capture(
                ExtensionsWorkspace(references: references, showReference: {}, initialPanel: .remarkable, cloud: cloud),
                defaults: defaults, size: size, name: "remarkable-loading-\(appearance)-560", theme: theme, dark: dark)
            _ = try await capture(
                ExtensionsWorkspace(references: references, showReference: {}, initialPanel: .zotero, zotero: zotero),
                defaults: defaults, size: size, name: "zotero-connection-\(appearance)-560", theme: theme, dark: dark)
        }
    }

    @MainActor private func capture(_ workspace: ExtensionsWorkspace, defaults: UserDefaults, size: CGSize,
                                    name: String, theme: WorkspaceVisualTheme = .pop,
                                    dark: Bool = true) async throws -> NSBitmapImageRep {
        _ = NSApplication.shared
        let frame = CGRect(origin: CGPoint(x: -3000, y: -3000), size: size)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: workspace
            .environment(\.workspaceVisualTheme, theme).environment(\.colorScheme, dark ? .dark : .light)
            .defaultAppStorage(defaults))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(origin: .zero, size: size)
        window.contentView = host
        window.setContentSize(size)
        window.setFrameOrigin(frame.origin)
        window.orderFront(nil)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(130))
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.sheets.isEmpty, "\(name) should not open an AppKit sheet")
        XCTAssertTrue(window.childWindows?.isEmpty ?? true, "\(name) should stay in the workspace window")

        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let directory = ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] {
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }
        return bitmap
    }

    private func progressInk(in bitmap: NSBitmapImageRep, size: CGSize) throws -> CGRect {
        let scale = CGFloat(bitmap.pixelsWide) / size.width
        let scan = CGRect(x: size.width * 0.45, y: size.height * 0.20,
                          width: size.width * 0.42, height: size.height * 0.58)
        var ink: CGRect?
        for y in Int(scan.minY * scale)..<Int(scan.maxY * scale) {
            for x in Int(scan.minX * scale)..<Int(scan.maxX * scale) {
                guard let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      colour.blueComponent > 0.9, colour.greenComponent > 0.65,
                      colour.blueComponent - colour.redComponent > 0.17 else { continue }
                let point = CGRect(x: CGFloat(x) / scale, y: CGFloat(y) / scale, width: 1 / scale, height: 1 / scale)
                ink = ink?.union(point) ?? point
            }
        }
        return try XCTUnwrap(ink, "Expected the themed progress indicator in the connection detail pane")
    }
}
