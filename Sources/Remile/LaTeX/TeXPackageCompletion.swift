import Foundation

/// A project-local cache of declarations from the configured TeX installation.
struct TeXPackageCompletion {
    private struct Result {
        let definitions: TeXCompletionDefinitions?
        let expires: ContinuousClock.Instant
    }

    private static let maximumFileBytes = 1_000_000
    private static let maximumPackages = 48
    private var directory: String?
    private var cache: [String: Result] = [:]

    mutating func definitions(for declared: [String], root: URL?) -> [(file: String, definitions: TeXCompletionDefinitions)] {
        guard !declared.isEmpty else { return [] }
        let configuration = TeXConfiguration.current
        if configuration.directory != directory {
            directory = configuration.directory
            cache.removeAll()
        }
        let direct = Array(Set(declared).sorted().prefix(Self.maximumPackages))
        let equivalents = cached(direct, configuration: configuration, root: root)
        let dependencies = Set(equivalents.flatMap { $0.definitions.dependencies }).subtracting(direct)
        let imports = Array(dependencies.sorted().prefix(Self.maximumPackages - direct.count))
        return equivalents + cached(imports, configuration: configuration, root: root)
    }

    private mutating func cached(_ files: [String], configuration: TeXConfiguration, root: URL?)
        -> [(file: String, definitions: TeXCompletionDefinitions)] {
        let now = ContinuousClock.now
        let missing = files.filter { file in cache[file].map { $0.expires <= now } ?? true }
        if !missing.isEmpty, !Task.isCancelled {
            if cache.count > 128 { cache = cache.filter { files.contains($0.key) } }
            let paths = Self.lookup(missing, configuration: configuration, root: root)
            for file in missing {
                if Task.isCancelled { break }
                let definitions = paths[file].flatMap(Self.read)
                cache[file] = Result(definitions: definitions, expires: now.advanced(by: .seconds(definitions == nil ? 30 : 300)))
            }
        }
        return files.compactMap { file in cache[file]?.definitions.map { (file, $0) } }
    }

    private static func read(_ url: URL) -> TeXCompletionDefinitions? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0, size <= maximumFileBytes,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: maximumFileBytes + 1), bytes.count <= maximumFileBytes else { return nil }
        return TeXCompletionDefinitions(TeXCompletionDefinitions.uncommented(String(decoding: bytes, as: UTF8.self)), publicOnly: true)
    }

    private static func lookup(_ files: [String], configuration: TeXConfiguration, root: URL?) -> [String: URL] {
        let bin = URL(fileURLWithPath: configuration.directory, isDirectory: true)
        let executable = bin.appendingPathComponent("kpsewhich")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { return [:] }
        let directory = root ?? bin
        let child = Process()
        let output = Pipe()
        child.executableURL = executable
        child.arguments = ["-no-mktex=fmt", "-no-mktex=tfm", "--"] + files
        child.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = configuration.executablePath
        child.environment = environment
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        guard (try? child.run()) != nil else { return [:] }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(500))
        while child.isRunning, !Task.isCancelled, ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.008)
        }
        if child.isRunning {
            child.terminate()
            return [:]
        }
        let expected = Set(files)
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline).reduce(into: [:]) { paths, path in
            let url = URL(fileURLWithPath: String(path), relativeTo: directory).resolvingSymlinksInPath()
            // Match the lookup name before resolving symlinks, which may have a different basename.
            let name = (String(path) as NSString).lastPathComponent
            if expected.contains(name) { paths[name] = url }
        }
    }
}
