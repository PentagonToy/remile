import Foundation
import XCTest

@testable import Remile

final class NetworkAccessTests: XCTestCase {
    private final class HeldRequest: URLProtocol {
        static let lock = NSLock()
        private static var started: XCTestExpectation?

        static func signalStart(using expectation: XCTestExpectation?) {
            lock.withLock { started = expectation }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() { Self.lock.withLock { Self.started?.fulfill() } }
        override func stopLoading() {}
    }

    func testGoingOfflineCancelsAnInFlightURLSessionAndAllowsNewWorkWhenOnline() async throws {
        let suite = "remile.network-checks." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = NetworkAccessGate(defaults: defaults)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HeldRequest.self]
        configuration.timeoutIntervalForResource = 10
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let lease = try gate.watch(session)
        defer { gate.release(lease) }

        let started = expectation(description: "Fixture request started")
        HeldRequest.signalStart(using: started)
        defer { HeldRequest.signalStart(using: nil) }
        let request = Task {
            try await session.data(from: URL(string: "https://fixture.invalid/held")!)
        }
        await fulfillment(of: [started], timeout: 2)
        gate.setOffline(true)

        do {
            _ = try await request.value
            XCTFail("The request completed after the session was cancelled")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .cancelled)
        }
        XCTAssertThrowsError(try gate.requireOnline()) { XCTAssertTrue($0 is NetworkAccessGate.Offline) }
        gate.setOffline(false)
        XCTAssertNoThrow(try gate.requireOnline())
    }
}
