import Foundation

/// Baselines written by earlier Overleaf sync implementations.
enum OverleafSourceArchive {
    static func baseline(_ id: UUID, under library: URL) -> URL { library.appendingPathComponent("LiveSources/" + id.uuidString + ".json") }

    // v0.0.1 recorded a submission before installing it in the working copy.
    static func recoverWebSocketDrafts(for project: OverleafConnection, root: URL, under library: URL) throws {
        let path = "CloudWebSocket/\(project.profileID.uuidString)/\(project.projectID)"
        guard let directory = try? TeXFileSystem.url(path, root: library),
              let entries = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: .skipsHiddenFiles),
              entries.count <= 257 else { return }
        for file in entries where file.pathExtension == "json" && file.lastPathComponent != "download.json" {
            try Task.checkCancellation()
            let key = OverleafSource.Key(profile: project.profileID, project: project.projectID, document: file.deletingPathExtension().lastPathComponent)
            guard (try? key.validate()) != nil,
                  let draft = try? OverleafLiveJournal.load(from: file, for: key) else { continue }
            let text = draft.local
            guard text.utf8.count <= OverleafSource.textLimit, !text.utf8.elementsEqual(draft.base.text.utf8) else { continue }
            let source = draft.path ?? key.document + ".tex"
            guard OverleafSourceFiles.source(source), OverleafSourceFiles.validPath(source) else { continue }
            _ = try? OverleafDraft.keepRecoveryCopy(path: source, text: text, root: root)
        }
    }

    static func removeLegacyCopies(_ id: UUID, under library: URL) throws {
        let paths = [baseline(id, under: library), library.appendingPathComponent("LiveFiles/").appendingPathComponent(id.uuidString)]
        let manager = FileManager.default
        for path in paths {
            let parent = path.deletingLastPathComponent()
            guard manager.fileExists(atPath: parent.path) else { continue }
            let attributes = try manager.attributesOfItem(atPath: parent.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw OverleafGit.Failure("A cache folder is unavailable.")
            }
            if manager.fileExists(atPath: path.path) || (try? manager.destinationOfSymbolicLink(atPath: path.path)) != nil {
                try manager.removeItem(at: path)
            }
        }
    }
}
