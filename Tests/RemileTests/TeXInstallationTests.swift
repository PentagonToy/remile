import Foundation
import XCTest
@testable import Remile

final class TeXInstallationTests: XCTestCase {
    func testAutomaticEngineAndToolChecksRespectSourceAndSubmissionMode() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bin = try installation("test", under: root)
        var config = TeXConfiguration(directory: bin.path, engine: .automatic)
        let plain = ["main.tex": "Résumé 한글 \\input{body}"]
        XCTAssertEqual(config.resolvedEngine(buffers: plain, submissionCheck: false), .pdf)
        XCTAssertTrue(config.missingTools(buffers: plain).isEmpty)
        for marker in ["\\usepackage{fontspec}", "\\setmainfont{Serif}"] {
            var buffers = plain
            buffers["body.tex"] = "한글 " + marker
            XCTAssertEqual(config.resolvedEngine(buffers: buffers, submissionCheck: false), .xe)
            XCTAssertEqual(config.missingTools(buffers: buffers), ["xelatex"])
            XCTAssertTrue(config.missingTools(buffers: buffers, submissionCheck: true).isEmpty)
        }
        try FileManager.default.copyItem(at: bin.appendingPathComponent("pdflatex"), to: bin.appendingPathComponent("xelatex"))
        XCTAssertTrue(config.missingTools(buffers: plain).isEmpty)
        try FileManager.default.removeItem(at: bin.appendingPathComponent("latexmk"))
        XCTAssertEqual(config.missingTools(buffers: plain), ["latexmk"])
        config.engine = .lua
        XCTAssertEqual(config.missingTools(buffers: plain), ["latexmk", "lualatex"])
    }

    func testAlternativeRequiresTheEngineAndEveryMissingFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let active = try installation("2026basic", under: root)
        _ = try installation("2025", under: root, engine: "xelatex")
        let compatible = try installation("2024", under: root)
        let aliasURL = root.appendingPathComponent("texbin")
        try FileManager.default.createSymbolicLink(at: aliasURL, withDestinationURL: active)
        let configuration = TeXConfiguration(directory: aliasURL.path, engine: .pdf)

        let job = TeXCompileJob()
        XCTAssertEqual(job.alternative(for: ["one.sty", "two.sty"], configuration: configuration, buffers: [:], under: root)?.directory.path, compatible.resolvingSymlinksInPath().path)
        XCTAssertNil(job.alternative(for: ["one.sty", "missing.sty"], configuration: configuration, buffers: [:], under: root))
    }

    private func installation(_ release: String, under root: URL, engine: String = "pdflatex") throws -> URL {
        let directory = root.appendingPathComponent(release + "/bin/universal-darwin")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let probe = """
        #!/bin/sh
        [ "$1" = "-progname=pdflatex" ] || exit 1
        shift 4
        [ "$*" = "one.sty two.sty" ]
        """
        for (name, source) in [("kpsewhich", probe), ("latexmk", "#!/bin/sh\nexit 0"), (engine, "#!/bin/sh\nexit 0")] {
            let tool = directory.appendingPathComponent(name)
            try Data(source.utf8).write(to: tool)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        }
        return directory
    }
}
