import Foundation

// Standalone checks use explicit fixture databases and must never open the user's index.
enum StoragePaths {
    static func restoreLocalSearch(to _: URL) throws {
        preconditionFailure("Provide an isolated index for standalone checks.")
    }
}
