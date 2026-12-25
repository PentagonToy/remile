import AppKit
import SwiftUI
import XCTest
@testable import Remile

final class UIRegressionTests: XCTestCase {
    private var output: URL? {
        ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
    }

    @MainActor func testNavigationHighlightsFollowVisibleInk() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = HomeModel(index: LibraryIndex(location: root.appendingPathComponent("search.sqlite")),
                             overleaf: OverleafLibrary(directory: root.appendingPathComponent("Overleaf")))
        let destinations: [(String, HomeModel.Page, Bool)] = [
            ("home", .home, false), ("search", .search, false), ("reference", .reference, false),
            ("overleaf", .home, true), ("shelter", .shelter, false), ("extensions", .extensions, false),
        ]
        let rowHeight = RemileControl.workspaceBarHeight
        let widths: [CGFloat] = [560, 1200]
        var measurements: [String: NavigationOptics] = [:]
        for theme in WorkspaceVisualTheme.allCases {
            for dark in [false, true] {
                let appearance = theme.rawValue.lowercased() + (dark ? "-dark" : "-light")
                for width in widths {
                    var captures: [String: NSBitmapImageRep] = [:]
                    let size = CGSize(width: width, height: rowHeight + 1.5)
                    for (name, page, overleaf) in destinations {
                        home.page = page
                        home.overleaf.browsing = overleaf
                        let bitmap = try renderNavigation(home, theme: theme, dark: dark, size: size)
                        try save(bitmap, name: "navigation-\(name)-\(appearance)-\(Int(width))")
                        captures[name] = bitmap
                    }
                    for (name, _, _) in destinations {
                        let id = "\(name)-\(appearance)-\(Int(width))"
                        let idle = try XCTUnwrap(captures[name == "home" ? "search" : "home"])
                        do {
                            let measurement = try NavigationOptics.measure(
                                selected: XCTUnwrap(captures[name]), idle: idle, width: width,
                                barHeight: rowHeight, inset: RemileControl.tabVerticalInset)
                            measurements[id] = measurement
                            XCTAssertTrue(measurement.issues.isEmpty, id + " " + measurement.issues.joined(separator: ". "))
                        } catch {
                            XCTFail(id + " " + error.localizedDescription)
                        }
                    }
                }
            }
        }
        if let output {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(measurements).write(to: output.appendingPathComponent("navigation-optics.json"))
        }
        XCTAssertEqual(measurements.count, destinations.count * widths.count * WorkspaceVisualTheme.allCases.count * 2)
    }

    @MainActor private func renderNavigation(_ home: HomeModel, theme: WorkspaceVisualTheme, dark: Bool,
                                             size: CGSize) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: WorkspaceNavigation(model: home)
            .environment(\.workspaceVisualTheme, theme).environment(\.colorScheme, dark ? .dark : .light))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    private func save(_ bitmap: NSBitmapImageRep, name: String) throws {
        guard let output else { return }
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: output.appendingPathComponent(name + ".png"))
    }

    func testOpticalCheckFlagsAnOffCentreLabel() throws {
        func bitmap(selected: Bool, shift: CGPoint) throws -> NSBitmapImageRep {
            let context = try XCTUnwrap(CGContext(data: nil, width: 120, height: 40, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 40))
            if selected {
                context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
                context.fill(CGRect(x: 25, y: 4, width: 70, height: 32))
            }
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(CGRect(x: 45 + shift.x, y: 14 + shift.y, width: 30, height: 12))
            return NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        }

        let idle = try bitmap(selected: false, shift: .zero)
        for shift in [CGPoint.zero, CGPoint(x: -6, y: 0), CGPoint(x: 6, y: 0), CGPoint(x: 0, y: 3)] {
            let measurement = try NavigationOptics.measure(selected: bitmap(selected: true, shift: shift),
                                                           idle: idle, width: 120, barHeight: 40, inset: 4)
            XCTAssertEqual(measurement.issues.isEmpty, shift == .zero)
        }
    }

    func testNativePopupEntryPointsStayInReviewedFiles() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/Remile")
        let manager = FileManager.default
        let files = try XCTUnwrap(manager.enumerator(at: root, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path }
        XCTAssertTrue(manager.fileExists(atPath: root.appendingPathComponent("App/RemileApp.swift").path),
                      "Expected the remile source checkout.")

        let rules: [(String, String, [String: Int])] = [
            ("SwiftUI sheet, alert, or tooltip", #"\.\s*(?:help|sheet|popover|alert|confirmationDialog|fullScreenCover)\s*[(\{]"#,
             ["App/RemileHelp.swift": 1]),
            ("AppKit alert or popover", #"\bNS(?:Alert|Popover)\s*\("#,
             ["App/AppInstallation.swift": 2, "App/AppUpdates.swift": 1, "App/RemileApp.swift": 2,
              "Documents/ReadingSession.swift": 3, "Home/HomeModel.swift": 1, "LaTeX/TeXProject.swift": 1,
              "Markdown/MarkdownEditor.swift": 2, "PDF/PDFImageDrag.swift": 1]),
            ("AppKit tooltip", #"\.\s*(?:toolTip\s*=(?!=)|addToolTip\s*\()"#,
             ["App/RemileHelp.swift": 3, "LaTeX/TeXFileTabSurface.swift": 2, "LaTeX/TeXFileTree.swift": 6,
              "Markdown/EditorCompletion.swift": 4, "PDF/PDFSelectionActions.swift": 1, "PDF/PDFTabDragSurface.swift": 1]),
            ("AppKit sheet", #"\.\s*begin(?:Critical)?Sheet\s*\("#, ["App/RemileSheet.swift": 1]),
        ]
        let checks = try rules.map { kind, pattern, allowances in
            (kind, try NSRegularExpression(pattern: pattern), allowances)
        }
        var entries: [String] = []
        for file in files {
            let relative = String(file.path.dropFirst(root.path.count + 1))
            let source = try String(contentsOf: file, encoding: .utf8)
            let nsSource = source as NSString
            for (kind, expression, allowances) in checks {
                let matches = expression.matches(in: source, range: NSRange(location: 0, length: nsSource.length))
                let count = allowances[relative, default: 0]
                let locations = matches.map { match in
                    let prefix = nsSource.substring(to: match.range.location)
                    return "\(relative):\(prefix.reduce(1) { $1 == "\n" ? $0 + 1 : $0 })"
                }
                entries += locations.map { "\($0)  \(kind)" }
                if locations.count > count {
                    XCTFail("\(kind) exceeds the reviewed count (\(count)) at \(locations.joined(separator: ", ")).")
                }
            }
        }
        if let output {
            try (entries.joined(separator: "\n") + "\n").write(
                to: output.appendingPathComponent("native-surfaces.txt"), atomically: true, encoding: .utf8)
        }
    }
}
