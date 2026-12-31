import CryptoKit
import Foundation

enum CopilotRuntime {
    static let version = "1.578.0"
    private static let installation = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/local.remile.app/Extensions/Copilot", isDirectory: true)
    private static let runtime = installation.appendingPathComponent(version, isDirectory: true)
    static let executable = runtime.appendingPathComponent("copilot-language-server")
    static var installed: Bool { FileManager.default.isExecutableFile(atPath: executable.path) }

    static let sdkVersion = "2.0.16"
    #if arch(arm64)
    private static let sdkArch = "arm64"
    private static let integrity = "u4HI+WyZCZh80S/hYpiTzsBZ0yzkjFEz2vhLcCJIYHVZDcJ8QkMmEFlCFnBT5byGc0VctrPBr9wzc3pGBpv4nQ=="
    #elseif arch(x86_64)
    private static let sdkArch = "x64"
    private static let integrity = "yStb+HwFXHv8p9zAQVKC0wd4syI/7MeKbwxqYUeDffP1wTIN95Q7STb7nJoD3YMsqwPKH+tvEpSIr1H2PrDssQ=="
    #endif
    private static let sdkPath = "prebuilds/darwin-\(sdkArch)/copilot-runtime"
    static let sdkDirectory = installation.appendingPathComponent("sdk-\(sdkVersion)-\(sdkArch)")
    static func sdkExecutable(in directory: URL) -> URL { directory.appendingPathComponent(sdkPath) }
    static func sdkInstalled(in directory: URL) -> Bool {
        let file = sdkExecutable(in: directory)
        return FileManager.default.isExecutableFile(atPath: file.path) &&
            FileManager.default.fileExists(atPath: file.deletingLastPathComponent().appendingPathComponent("runtime.node").path)
    }

    static func installSDK(in directory: URL = sdkDirectory) async throws {
        if sdkInstalled(in: directory) { return }
        let name = "copilot-sdk-darwin-\(sdkArch)"
        let url = URL(string: "https://registry.npmjs.org/@microsoft/\(name)/-/\(name)-\(sdkVersion).tgz")!
        try await download(url, to: directory, installed: { sdkInstalled(in: directory) }) { archive, staging in
            var digest = SHA512()
            try read(archive) { digest.update(data: $0) }
            guard Data(digest.finalize()).base64EncodedString() == integrity else {
                throw ReferenceFailure("The Copilot SDK download failed its integrity check.")
            }
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            process.arguments = ["-xzf", archive.path, "-C", staging.path, "--strip-components", "1"]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0, sdkInstalled(in: staging) else {
                throw ReferenceFailure("Could not unpack the Copilot SDK.")
            }
        }
    }

    static func install(at executable: URL) async throws {
        let manager = FileManager.default
        if manager.isExecutableFile(atPath: executable.path) { return }
        let runtime = executable.deletingLastPathComponent()
        #if arch(arm64)
        let architecture = "arm64"
        let checksum = "845c8a55de6ecb52a94991dd6469f595393a440d9eb64e7e0a43e0c874322154"
        #elseif arch(x86_64)
        let architecture = "x64"
        let checksum = "86ed8f38213d007b68f313a6af55f154bb9d9b0eeac647cefd577b6e0eb136bf"
        #endif
        let name = "copilot-language-server-darwin-\(architecture)-\(version).zip"
        let url = URL(string: "https://github.com/github/copilot-language-server-release/releases/download/\(version)/\(name)")!
        try await download(url, to: runtime, installed: { FileManager.default.isExecutableFile(atPath: executable.path) }) { archive, staging in
            let manager = FileManager.default
            try verify(archive, checksum: checksum)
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
        }
    }

    private static func download(_ url: URL, to runtime: URL, installed: @escaping @Sendable () -> Bool,
                                 unpack: @escaping @Sendable (URL, URL) throws -> Void) async throws {
        try Task.checkCancellation()
        let session = URLSession(configuration: .ephemeral)
        let ticket = try NetworkAccess.gate.watch(session)
        defer { NetworkAccess.gate.release(ticket); session.invalidateAndCancel() }
        let (archive, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: archive) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ReferenceFailure("Could not download the Copilot extension.")
        }
        let task = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let manager = FileManager.default
            let installation = runtime.deletingLastPathComponent()
            try manager.createDirectory(at: installation, withIntermediateDirectories: true)
            let staging = installation.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? manager.removeItem(at: staging) }
            try unpack(archive, staging)
            try Task.checkCancellation()
            try NetworkAccess.requireOnline()
            if !installed() {
                if manager.fileExists(atPath: runtime.path) { _ = try manager.replaceItemAt(runtime, withItemAt: staging) }
                else { try manager.moveItem(at: staging, to: runtime) }
            }
        }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private static func read(_ archive: URL, consume: (Data) -> Void) throws {
        let handle = try FileHandle(forReadingFrom: archive)
        defer { try? handle.close() }
        while let block = try handle.read(upToCount: 1_048_576), !block.isEmpty {
            try Task.checkCancellation()
            consume(block)
        }
    }

    static func verify(_ archive: URL, checksum: String) throws {
        var digest = SHA256()
        try read(archive) { digest.update(data: $0) }
        guard digest.finalize().map({ String(format: "%02x", $0) }).joined() == checksum else {
            throw ReferenceFailure("The Copilot download did not match GitHub’s checksum.")
        }
    }
}
