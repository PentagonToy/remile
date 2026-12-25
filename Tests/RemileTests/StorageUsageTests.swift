import XCTest
@testable import Remile

final class StorageUsageTests: XCTestCase {
    func testCountsLocalFilesOnceByCategoryAndSkipsSymlinks() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        let support = directory.appendingPathComponent("Support")
        let reference = support.appendingPathComponent("Reference")
        let overleaf = support.appendingPathComponent("Overleaf/Projects")
        let application = directory.appendingPathComponent("remile.app")
        let locations = StorageUsage.Locations(application: application, data: support, reference: reference,
                                                support: support, overleaf: overleaf)
        let files: [(StorageUsage.Category, URL)] = [
            (.application, application.appendingPathComponent("Remile")),
            (.reference, reference.appendingPathComponent("Paper.pdf")),
            (.overleaf, overleaf.appendingPathComponent("main.tex")),
            (.other, reference.appendingPathComponent("Records.json")),
            (.other, support.appendingPathComponent("Reference Archive/Paper.pdf"))
        ]
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        var expected: [StorageUsage.Category: Int64] = [:]
        for (category, file) in files {
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 7, count: 8192).write(to: file)
            let values = try file.resourceValues(forKeys: keys)
            expected[category, default: 0] += Int64(try XCTUnwrap(values.totalFileAllocatedSize ?? values.fileAllocatedSize))
        }
        try manager.createSymbolicLink(at: reference.appendingPathComponent("Linked.pdf"), withDestinationURL: reference.appendingPathComponent("Paper.pdf"))
        let usage = StorageUsage.measure(locations)
        XCTAssertEqual(usage.bytes, expected)
        XCTAssertFalse(usage.incomplete)
    }
}
