import Foundation
import Darwin
import XCTest
@testable import Remile

@MainActor final class TeXSavedFileCommandsTests: XCTestCase {
    func testManagesSavedProjectFilesWithoutOpeningAnEditor() async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        let root = directory.appendingPathComponent("Research project", isDirectory: true)
        try TeXProjectCreation.create(at: root)
        let supporting = directory.appendingPathComponent("Figures", isDirectory: true)
        try manager.createDirectory(at: supporting, withIntermediateDirectories: false)
        let asset = Data("Figure content".utf8)
        try asset.write(to: supporting.appendingPathComponent("Chart.pdf"))
        let unrecognised = root.appendingPathComponent("legacy.tex")
        try Data([0xff]).write(to: unrecognised)

        let initial = await TeXFileCommands.saved(.init(operation: "files", length: 1, inputPath: root.path))
        XCTAssertEqual(initial["origin"] as? String, "disk")
        XCTAssertEqual((initial["items"] as? [[String: String]])?.first?["path"], "legacy.tex")
        XCTAssertEqual(initial["nextOffset"] as? Int, 1)

        let createArchive = EditorBridge.Request(operation: "mkdir", file: "Archive", inputPath: root.path)
        do {
            let lock = try XCTUnwrap(TeXFileCommands.lockWrites(createArchive, root: root))
            defer { close(lock) }
            let busy = await TeXFileCommands.saved(createArchive)
            XCTAssertEqual(busy["code"] as? String, "project_busy")
            XCTAssertFalse(manager.fileExists(atPath: root.appendingPathComponent("Archive").path))
        }
        let archive = await TeXFileCommands.saved(createArchive)
        XCTAssertEqual(archive["ok"] as? Bool, true, "\(archive)")
        let created = await TeXFileCommands.saved(.init(operation: "create-file", file: "Archive/Notes.tex",
                                                        source: "Draft", inputPath: root.path))
        XCTAssertEqual(created["saved"] as? Bool, true, "\(created)")
        XCTAssertEqual(created["sha256"] as? String, SourceDigest.sha256("Draft"))

        var copying = EditorBridge.Request(operation: "add-files", output: "Archive", dryRun: true,
                                           inputPath: root.path, paths: [supporting.path])
        let importPlan = await TeXFileCommands.saved(copying)
        XCTAssertEqual(importPlan["files"] as? [String], ["Archive/Figures"])
        let added = root.appendingPathComponent("Archive/Figures/Chart.pdf")
        XCTAssertFalse(manager.fileExists(atPath: added.path))
        copying.dryRun = false
        let imported = await TeXFileCommands.saved(copying)
        XCTAssertEqual(imported["ok"] as? Bool, true, "\(imported)")
        XCTAssertEqual(try Data(contentsOf: added), asset)
        let collision = await TeXFileCommands.saved(copying)
        XCTAssertEqual(collision["ok"] as? Bool, false)
        XCTAssertEqual(try Data(contentsOf: added), asset)

        try "Now valid".write(to: unrecognised, atomically: true, encoding: .utf8)
        var moving = EditorBridge.Request(operation: "move", name: "Notes.tex", dryRun: true,
                                          inputPath: root.path, paths: ["Archive/Notes.tex"])
        let movePlan = await TeXFileCommands.saved(moving)
        XCTAssertEqual(movePlan["moves"] as? [[String: String]], [["from": "Archive/Notes.tex", "to": "Notes.tex"]])
        XCTAssertFalse(manager.fileExists(atPath: root.appendingPathComponent("Notes.tex").path))
        moving.dryRun = false
        let moved = await TeXFileCommands.saved(moving)
        XCTAssertEqual(moved["files"] as? [String], ["Notes.tex"])
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Notes.tex"), encoding: .utf8), "Draft")
        let protected = await TeXFileCommands.saved(.init(operation: "trash", dryRun: true, inputPath: root.path,
                                                          paths: ["main.tex"]))
        XCTAssertEqual(protected["ok"] as? Bool, false)
        let trash = await TeXFileCommands.saved(.init(operation: "trash", dryRun: true, inputPath: root.path,
                                                      paths: ["Archive", "Archive/Figures/Chart.pdf"]))
        XCTAssertEqual(trash["files"] as? [String], ["Archive"])
        XCTAssertTrue(manager.fileExists(atPath: added.path))
    }
}
