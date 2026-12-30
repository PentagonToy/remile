import Foundation

@MainActor enum SurfCLI {
    static func response(_ arguments: EditorCLIArguments.Parsed) async throws -> [String: Any] {
        let query = arguments.values["--query", default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
        let downloading = arguments.positionals.first == "download"
        let archive = SurfSearch.archiveIdentifier(query)
        let doi = SurfSearch.doiIdentifier(query)
        let hasDOI = ReferencePaperLookup.crossrefDOIURL(doi) != nil
        let folder = arguments.values["--folder"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if downloading {
            guard let folder, (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                throw ReferenceFailure("Choose an existing folder to save the PDF.")
            }
            if let input = URL(string: query), input.pathExtension.lowercased() == "pdf" {
                guard let url = directPDFURL(query) else {
                    throw ReferenceFailure("Choose a public PDF URL without temporary access credentials.")
                }
                let (record, found) = try await ReferencePDFResolver.fromLink(url, target: nil)
                guard let found else { throw ReferenceFailure("The PDF could not be opened.") }
                let saved = try SurfFolder.save(found.data, title: record.displayTitle, in: folder)
                return ["ok": true, "path": saved.path, "version": found.version, "paper": summary(record)]
            }
            if archive == nil && !hasDOI {
                guard let url = URL(string: query), ReferencePaperLookup.citableWebURL(url) else {
                    throw ReferenceFailure("Choose a DOI, arXiv ID, or article URL from surf search.")
                }
                let (record, found) = try await ReferencePDFResolver.fromLink(url, target: nil)
                guard let found else {
                    return ["ok": false, "error": "browser_required", "message": "Open source",
                            "url": url.absoluteString, "paper": summary(record)]
                }
                let saved = try SurfFolder.save(found.data, title: record.displayTitle, in: folder)
                return ["ok": true, "path": saved.path, "version": found.version, "paper": summary(record)]
            }
        }
        var failedSources: [String] = []
        let papers = try await ReferencePaperLookup.surfSearch(query, deadline: Date().addingTimeInterval(20), onFinished: {
            failedSources = $0
        })
        if !downloading {
            let results = papers.map { paper -> [String: String] in
                let record = paper.record
                var result = summary(record)
                result["doi"] = record.fields["doi"]
                result["isbn"] = ReferenceBookLookup.isbn(record.fields["isbn"] ?? "")
                result["arxiv"] = ReferencePDFResolver.archiveID(record)
                result["url"] = record.fields["url"]
                return result
            }
            var response: [String: Any] = ["ok": true, "results": results]
            if !failedSources.isEmpty { response["incomplete"] = true; response["failedSources"] = failedSources }
            return response
        }
        guard let record = papers.first?.record, let folder else { throw ReferenceFailure("No paper matched this identifier.") }
        guard !SurfSearch.opensAtSource(record) else { throw ReferenceFailure("Open the source URL from surf search.") }
        let found: ReferencePDFResolver.Found
        do {
            found = try await SurfDownloadTray.resolve(record)
        } catch {
            if error is CancellationError || NetworkAccess.offline { throw error }
            let route: (title: String, url: URL)?
            switch SurfDownloadTray.status(for: error) {
            case .browser(let browser):
                route = (browser.actionTitle, browser.actionURL)
            case .library:
                let defaults = UserDefaults.standard
                let library = defaults.string(forKey: "surf.library").flatMap(SurfLibrary.init(rawValue:)) ?? .none
                route = library.articleRoute(for: record, customResolver: defaults.string(forKey: "surf.resolver") ?? "")
            default:
                route = nil
            }
            guard let route else { throw error }
            return ["ok": false, "error": "browser_required", "message": route.title,
                    "url": route.url.absoluteString, "paper": summary(record)]
        }
        let saved = try SurfFolder.save(found.data, title: record.displayTitle, in: folder)
        return ["ok": true, "path": saved.path, "version": found.version, "paper": summary(record)]
    }

    static func directPDFURL(_ query: String) -> URL? {
        guard let url = URL(string: query), url.pathExtension.lowercased() == "pdf",
              url.fragment == nil, ReferencePaperLookup.stablePublicURL(url) else { return nil }
        return url
    }

    private static func summary(_ record: ReferenceRecord) -> [String: String] {
        ["title": record.displayTitle, "authors": record.displayContributors, "year": record.year,
         "publication": ReferenceColumn.publication.value(record), "type": SurfSearch.kindLabel(record),
         "version": record.fields["version"] ?? ""]
    }
}
