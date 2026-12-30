import Foundation

/// Limit simultaneous document decoding, validation and text processing across workspaces.
actor DocumentWorkerPool {
    static let limit = 3
    static let shared = DocumentWorkerPool()
    private var active = 0
    private var waiting: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    nonisolated func run<T: Sendable>(_ operation: @Sendable () throws -> T) async throws -> T {
        try await acquire()
        let result = Result {
            try Task.checkCancellation()
            return try autoreleasepool(invoking: operation)
        }
        await release()
        return try result.get()
    }

    private func acquire() async throws {
        try Task.checkCancellation()
        if active < Self.limit {
            active += 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if active < Self.limit {
                    active += 1
                    continuation.resume()
                } else {
                    waiting.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func release() {
        if waiting.isEmpty { active -= 1 }
        else { waiting.removeFirst().continuation.resume() }
    }

    private func cancel(_ id: UUID) {
        if let index = waiting.firstIndex(where: { $0.id == id }) {
            waiting.remove(at: index).continuation.resume(throwing: CancellationError())
        }
    }
}
