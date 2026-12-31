import Foundation
import XCTest
@testable import Remile

private final class PDFDownloadFixture: URLProtocol {
    static let lock = NSLock()
    static var held: XCTestExpectation?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let path = url.path()
        if path == "/held" {
            Self.lock.withLock { Self.held?.fulfill() }
            return
        }
        let html = path.hasPrefix("/html") || path == "/xml" || path == "/json"
        let length = path == "/oversized" ? ReferencePaperLookup.pdfLimit + 1 : 3_400_000
        let headers = ["Content-Type": path == "/xml" ? "application/xml" : (path == "/json" ? "application/json" : (html ? "text/html" : "application/pdf")), "Content-Length": "\(length)"]
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if path == "/oversized" { client?.urlProtocolDidFinishLoading(self); return }
        if html {
            let prefix = Data("<html><head><title>Fixture</title></head><body>".utf8)
            client?.urlProtocol(self, didLoad: prefix)
            client?.urlProtocol(self, didLoad: Data(repeating: 65, count: path == "/html-oversized" ? 2_000_001 : 40_000))
        } else {
            let prefix = path == "/invalid" ? Data("wrong".utf8) : Data("%PDF-".utf8)
            client?.urlProtocol(self, didLoad: prefix)
            if path == "/progress" {
                client?.urlProtocol(self, didLoad: Data(repeating: 65, count: 300_000))
                Thread.sleep(forTimeInterval: 0.6)
            }
            for _ in 0..<13 { client?.urlProtocol(self, didLoad: Data(repeating: 65, count: 256_000)) }
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ReferencePDFDownloadTests: XCTestCase {
    private func download(_ path: String, allowedHosts: Set<String> = ["example.org"],
                          sensitiveHeaders: Set<String> = [], busyHosts: Set<String> = []) throws -> (ReferencePDFDownload, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let file = directory.appendingPathComponent("download")
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw URLError(.cannotCreateFile) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PDFDownloadFixture.self]
        let request = URLRequest(url: URL(string: "https://example.org" + path)!)
        return (try ReferencePDFDownload(request: request, configuration: configuration, file: file,
                                         allowedHosts: allowedHosts, sensitiveHeaders: sensitiveHeaders, busyHosts: busyHosts), directory)
    }

    func testAliasRedirectDoesNotRevisitBusyRepository() throws {
        let (download, directory) = try download("/pdf", allowedHosts: ["example.org", "busy.example.org"],
                                                 busyHosts: ["busy.example.org"])
        defer { download.cancel(); try? FileManager.default.removeItem(at: directory) }
        let source = URL(string: "https://example.org/article")!
        let task = URLSession.shared.dataTask(with: source)
        let response = try XCTUnwrap(HTTPURLResponse(url: source, statusCode: 302, httpVersion: nil, headerFields: nil))
        let next = URLRequest(url: URL(string: "https://busy.example.org/article")!)
        download.urlSession(.shared, task: task, willPerformHTTPRedirection: response, newRequest: next) { XCTAssertNil($0) }
    }

    func testPostRedirectCannotForwardBodyToAnotherHost() throws {
        let (download, directory) = try download("/pdf", allowedHosts: ["example.org", "other.example.org"],
                                                 sensitiveHeaders: ["Cookie", "X-Session"])
        defer { download.cancel(); try? FileManager.default.removeItem(at: directory) }
        let initial = try XCTUnwrap(URL(string: "https://example.org/search"))
        var original = URLRequest(url: initial)
        original.httpMethod = "POST"
        original.httpBody = Data("message=flow".utf8)
        original.setValue("session=example", forHTTPHeaderField: "Cookie")
        original.setValue("example", forHTTPHeaderField: "X-Session")
        let task = URLSession.shared.dataTask(with: original)
        let response = try XCTUnwrap(HTTPURLResponse(url: initial, statusCode: 307, httpVersion: nil, headerFields: nil))
        var crossHost = original
        crossHost.url = URL(string: "https://other.example.org/search")
        var result: URLRequest?
        download.urlSession(.shared, task: task, willPerformHTTPRedirection: response, newRequest: crossHost) { result = $0 }
        XCTAssertNil(result)
        var sameHost = original
        sameHost.url = URL(string: "https://example.org/next")
        download.urlSession(.shared, task: task, willPerformHTTPRedirection: response, newRequest: sameHost) { result = $0 }
        XCTAssertEqual(result?.url, sameHost.url)
        XCTAssertEqual(result?.value(forHTTPHeaderField: "X-Session"), "example")
        var get = crossHost
        get.httpMethod = "GET"
        get.httpBody = nil
        download.urlSession(.shared, task: task, willPerformHTTPRedirection: response, newRequest: get) { result = $0 }
        XCTAssertEqual(result?.url, get.url)
        XCTAssertNil(result?.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(result?.value(forHTTPHeaderField: "X-Session"))
        get.httpBody = original.httpBody
        download.urlSession(.shared, task: task, willPerformHTTPRedirection: response, newRequest: get) { result = $0 }
        XCTAssertNil(result)
    }

    func testReceivesPDFInChunksAndRejectsBadOrOversizedResponses() async throws {
        let (valid, directory) = try download("/pdf")
        defer { try? FileManager.default.removeItem(at: directory) }
        let resource = try await valid.run()
        XCTAssertFalse(resource.html)
        XCTAssertEqual(resource.data.count, 3_328_005)
        XCTAssertEqual(resource.data.prefix(5), Data("%PDF-".utf8))
        for path in ["/invalid", "/oversized"] {
            let (request, temporary) = try download(path)
            defer { try? FileManager.default.removeItem(at: temporary) }
            do { _ = try await request.run(); XCTFail("Expected rejection for \(path)") }
            catch is ReferenceFailure {}
        }
    }

    func testDiscoveryTimeoutAllowsOnlyAnActivePDFToFinish() async throws {
        let (active, folder) = try download("/progress")
        defer { active.cancel(); try? FileManager.default.removeItem(at: folder) }
        let result = try await active.run(discoveryDeadline: Date().addingTimeInterval(0.35))
        XCTAssertEqual(result.data.count, 3_628_005)
        let (stalled, other) = try download("/held")
        defer { stalled.cancel(); try? FileManager.default.removeItem(at: other) }
        do {
            _ = try await stalled.run(discoveryDeadline: Date().addingTimeInterval(0.1))
            XCTFail("No response before the deadline")
        } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
    }

    func testHTMLAndCancellationBeforeStart() async throws {
        let (html, directory) = try download("/html")
        defer { try? FileManager.default.removeItem(at: directory) }
        let resource = try await html.run()
        XCTAssertTrue(resource.html)
        XCTAssertGreaterThan(resource.data.count, 40_000)
        let (ordinaryXML, ordinaryDirectory) = try download("/xml")
        defer { try? FileManager.default.removeItem(at: ordinaryDirectory) }
        do { _ = try await ordinaryXML.run(); XCTFail("Expected rejection for non-PDF XML") }
        catch is ReferenceFailure {}
        let (largeHTML, largeDirectory) = try download("/html-oversized")
        defer { try? FileManager.default.removeItem(at: largeDirectory) }
        let largeResult = try await largeHTML.run()
        XCTAssertLessThanOrEqual(largeResult.data.count, 192_000)
        let (cancelled, temporary) = try download("/pdf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        cancelled.cancel()
        do { _ = try await cancelled.run(); XCTFail("Expected cancellation") }
        catch is CancellationError {}
    }

    func testPacingReleasesCancelledReservationsWithoutOvertakingActiveRequests() async throws {
        let pacing = ReferencePDFPacing()
        let initial = Date()
        try await pacing.wait("repository.example.org")
        let first = Task { try await pacing.wait("repository.example.org") }
        try await Task.sleep(for: .milliseconds(100))
        let second = Task { try await pacing.wait("repository.example.org") }
        try await Task.sleep(for: .milliseconds(100))
        first.cancel()
        do { try await first.value; XCTFail("Expected cancellation") }
        catch is CancellationError { }

        do {
            try await pacing.wait("repository.example.org", deadline: Date().addingTimeInterval(1.4))
            XCTFail("An active reservation must retain its place.")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        }
        try await pacing.wait("other.example.org", deadline: Date().addingTimeInterval(0.5))
        second.cancel()
        do { try await second.value; XCTFail("Expected cancellation") }
        catch is CancellationError { }

        try await pacing.wait("repository.example.org", deadline: Date().addingTimeInterval(1.4))
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(initial), 0.9)
    }

    func testCancellingAnActiveTransfer() async throws {
        let (download, directory) = try download("/held")
        defer { try? FileManager.default.removeItem(at: directory) }
        let started = expectation(description: "Transfer started")
        PDFDownloadFixture.lock.withLock { PDFDownloadFixture.held = started }
        defer { PDFDownloadFixture.lock.withLock { PDFDownloadFixture.held = nil } }
        let task = Task { try await download.run() }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch is CancellationError {}
    }

    func testLocalTransferBenchmarkWhenProvided() async throws {
        guard let raw = ProcessInfo.processInfo.environment["REMILE_LOCAL_TRANSFER_URL"],
              let url = URL(string: raw), url.host() == "127.0.0.1" else {
            throw XCTSkip("Set REMILE_LOCAL_TRANSFER_URL to a local PDF fixture.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("download")
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw URLError(.cannotCreateFile) }
        let download = try ReferencePDFDownload(request: URLRequest(url: url), configuration: .ephemeral,
                                                file: file, allowedHosts: nil)
        let start = Date()
        let result = try await download.run()
        XCTAssertEqual(result.data.prefix(5), Data("%PDF-".utf8))
        print("Local PDF transfer: \(result.data.count) bytes in \(Date().timeIntervalSince(start)) seconds")
    }
}
