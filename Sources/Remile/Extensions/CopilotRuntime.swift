import CryptoKit
import Foundation

enum CopilotRuntime {
    static let version = "1.578.0"
    private static let installation = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/local.remile.app/Extensions/Copilot", isDirectory: true)
    private static let runtime = installation.appendingPathComponent(version, isDirectory: true)
    static let executable = runtime.appendingPathComponent("copilot-language-server")
    static var installed: Bool { FileManager.default.isExecutableFile(atPath: executable.path) }

    static func install(at executable: URL) async throws {
        let manager = FileManager.default
        if manager.isExecutableFile(atPath: executable.path) { return }
        let runtime = executable.deletingLastPathComponent()
        let installation = runtime.deletingLastPathComponent()
        #if arch(arm64)
        let architecture = "arm64"
        let checksum = "845c8a55de6ecb52a94991dd6469f595393a440d9eb64e7e0a43e0c874322154"
        #elseif arch(x86_64)
        let architecture = "x64"
        let checksum = "86ed8f38213d007b68f313a6af55f154bb9d9b0eeac647cefd577b6e0eb136bf"
        #endif
        let name = "copilot-language-server-darwin-\(architecture)-\(version).zip"
        let url = URL(string: "https://github.com/github/copilot-language-server-release/releases/download/\(version)/\(name)")!
        let session = URLSession(configuration: .ephemeral)
        let ticket = try NetworkAccess.gate.watch(session)
        defer { NetworkAccess.gate.release(ticket); session.invalidateAndCancel() }
        let (archive, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: archive) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ReferenceFailure("Could not download the Copilot server from GitHub.")
        }
        let task = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            try verify(archive, checksum: checksum)
            let manager = FileManager.default
            try manager.createDirectory(at: installation, withIntermediateDirectories: true)
            let staging = installation.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? manager.removeItem(at: staging) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", archive.path, staging.path]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  manager.isExecutableFile(atPath: staging.appendingPathComponent(executable.lastPathComponent).path) else {
                throw ReferenceFailure("Could not unpack the Copilot server.")
            }
            if let licence = Bundle.main.resourceURL?.appendingPathComponent("Licences/COPILOT-LANGUAGE-SERVER.txt"),
               manager.fileExists(atPath: licence.path) {
                try manager.copyItem(at: licence, to: staging.appendingPathComponent("LICENSE"))
            }
            try Task.checkCancellation()
            try NetworkAccess.requireOnline()
            if !manager.isExecutableFile(atPath: executable.path) {
                if manager.fileExists(atPath: runtime.path) { _ = try manager.replaceItemAt(runtime, withItemAt: staging) }
                else { try manager.moveItem(at: staging, to: runtime) }
            }
        }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    static func verify(_ archive: URL, checksum: String) throws {
        let handle = try FileHandle(forReadingFrom: archive)
        defer { try? handle.close() }
        var digest = SHA256()
        while let block = try handle.read(upToCount: 1_048_576), !block.isEmpty {
            try Task.checkCancellation()
            digest.update(data: block)
        }
        guard digest.finalize().map({ String(format: "%02x", $0) }).joined() == checksum else {
            throw ReferenceFailure("The Copilot download did not match GitHub’s checksum.")
        }
    }
}
