import Foundation
import PDFKit
import XCTest
@testable import Remile

final class SurfTrayCorpusTests: XCTestCase {
    @MainActor func testLivePublicTray() async throws {
        guard let path = ProcessInfo.processInfo.environment["REMILE_TRAY_CORPUS"] else {
            throw XCTSkip("Set REMILE_TRAY_CORPUS to public reference metadata.")
        }
        struct Sample: Decodable {
            let label: String
            let type: String
            let fields: [String: String]
        }
        let samples = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let papers = samples.map { ReferenceRecord(type: $0.type, fields: $0.fields) }
        let suite = "remile.tray." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tray = SurfDownloadTray(defaults: defaults, prefetch: { $0.compactMap(ReferencePaperLookup.batchDOI) }) { paper in
            try await SurfDownloadTray.resolvePublic(paper, openAlexKey: { nil })
        }
        let ids = tray.add(papers)
        defer { for id in ids { tray.remove(id) } }
        let start = Date()
        tray.checkQueued()
        var pending = ids
        while !pending.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            for item in tray.items where pending.contains(item.id) {
                let status: String
                switch item.status {
                case .queued, .checking: continue
                case .ready(let file, _, _):
                    XCTAssertGreaterThan(PDFDocument(url: file)?.pageCount ?? 0, 0)
                    status = "pdf"
                case .browser: status = "browser"
                case .library: status = "library"
                case .retry: status = "retry"
                }
                let index = try XCTUnwrap(papers.firstIndex { $0.id == item.paper.id })
                print("TRAY \(samples[index].label) \(status) \(Date().timeIntervalSince(start))")
                pending.remove(item.id)
            }
            if Date().timeIntervalSince(start) > 600 { XCTFail("Tray stalled"); break }
        }
        XCTAssertEqual(tray.items.count, samples.count)
    }
}
