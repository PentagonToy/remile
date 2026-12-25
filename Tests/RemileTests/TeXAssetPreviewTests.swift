import AppKit
import SwiftUI
import XCTest
@testable import Remile

final class TeXAssetPreviewTests: XCTestCase {
    func testReadsLogsAndTextWithoutTreatingBinaryAsPlainText() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        try Data("\u{1B}[32mBuild succeeded\u{1B}[0m\n".utf8).write(to: directory.appendingPathComponent("build.log"))
        try XCTUnwrap("Résumé – 씨\n".data(using: .utf16)).write(to: directory.appendingPathComponent("notes.txt"))
        try Data([0, 0x7f, 65, 66]).write(to: directory.appendingPathComponent("graphic.dat"))
        XCTAssertEqual(try TeXAssetData.text(root: directory, path: "build.log")?.contents, "Build succeeded\n")
        XCTAssertEqual(try TeXAssetData.text(root: directory, path: "notes.txt")?.contents, "Résumé – 씨\n")
        XCTAssertNil(try TeXAssetData.text(root: directory, path: "graphic.dat"))
        XCTAssertThrowsError(try TeXAssetData.text(root: directory, path: "../outside.txt"))
    }

    func testLargeLogsShowTheEndWithinThePreviewBudget() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = "First line\n" + String(repeating: "à", count: TeXAssetData.textByteLimit) + "\nLast error\n"
        try Data(source.utf8).write(to: directory.appendingPathComponent("build.log"))
        try Data(source.utf8).write(to: directory.appendingPathComponent("notes.txt"))
        let log = try XCTUnwrap(TeXAssetData.text(root: directory, path: "build.log"))
        let notes = try XCTUnwrap(TeXAssetData.text(root: directory, path: "notes.txt"))
        XCTAssertLessThanOrEqual(log.contents.utf8.count, TeXAssetData.textByteLimit)
        XCTAssertEqual(log.portion, "Last 256 KB")
        XCTAssertTrue(log.contents.hasSuffix("Last error\n"))
        XCTAssertEqual(notes.portion, "First 256 KB")
        XCTAssertTrue(notes.contents.hasPrefix("First line\n"))
    }

    @MainActor func testProjectLogTabShowsSelectableReadOnlyText() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("\\documentclass{article}\n".utf8).write(to: directory.appendingPathComponent("main.tex"))
        let log = "Build complete.\nOutput written on main.pdf.\n"
        try Data(log.utf8).write(to: directory.appendingPathComponent("build.log"))
        let project = try TeXProject(directory, historyEnabled: false)
        project.selected = "build.log"
        let view = TeXAssetPreview(project: project)
            .environment(\.workspaceVisualTheme, .retro)
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 520, height: 220),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()

        func textView(in view: NSView) -> NSTextView? {
            if let text = view as? NSTextView { return text }
            return view.subviews.lazy.compactMap { textView(in: $0) }.first
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while textView(in: host)?.string != log, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded()
        }
        let text = try XCTUnwrap(textView(in: host))
        XCTAssertEqual(text.string, log)
        XCTAssertTrue(text.isSelectable)
        XCTAssertFalse(text.isEditable)
        if let folder = ProcessInfo.processInfo.environment["REMILE_OVERLEAF_BAR_CAPTURE"] {
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            try XCTUnwrap(image.representation(using: .png, properties: [:])).write(
                to: URL(fileURLWithPath: folder).appendingPathComponent("project-log-preview.png"))
        }
    }
}
