import Foundation
import PDFKit

/// One explicit search, shared by callers. Discovery never writes to the catalogue.
enum ReferencePDFResolver {
    struct Candidate: Sendable {
        let url: URL
        var version: String = ""
        var alternateDOI: String? = nil
        var relatedArchiveID: String? = nil
        var isPublicPDF = false
        var isOpenAlexContent = false
        var nvaPublication: URL?
    }

    // Reuse a search result once. Only a host preference survives the download.
    actor LocationIndex {
        private var batches: [String: (expires: Date, copies: [Candidate])] = [:]
        private var preferredHosts: [String: String] = [:]

        func store(_ locations: [String: [Candidate]], now: Date = Date()) {
            batches = batches.filter { $0.value.expires > now }
            if batches.count + locations.count > 60 { batches.removeAll() }
            for (doi, copies) in locations.prefix(60) {
                batches[doi] = (now.addingTimeInterval(180), copies)
            }
        }

        func take(_ doi: String, now: Date = Date()) -> [Candidate]? {
            guard let batch = batches.removeValue(forKey: doi), batch.expires > now else { return nil }
            return batch.copies
        }

        func contains(_ doi: String, now: Date = Date()) -> Bool {
            (batches[doi]?.expires ?? .distantPast) > now
        }

        func remember(_ host: String, for doi: String) {
            if preferredHosts.count >= 128 { preferredHosts.removeAll() }
            preferredHosts[doi] = host
        }

        func ordered(_ copies: [Candidate], for doi: String) -> [Candidate] {
            let preferred = preferredHosts[doi]
            func rank(_ copy: Candidate) -> Int {
                guard copy.isPublicPDF, !["doi.org", "dx.doi.org"].contains(copy.url.host() ?? "") else { return 6 }
                let version = copy.version == "Published version" ? 0 : copy.version == "Preprint" ? 4 : 2
                return version + (copy.url.host() == preferred ? 0 : 1)
            }
            return copies.sorted { rank($0) < rank($1) }
        }
    }
    static let index = LocationIndex()
    struct BrowserPDF: LocalizedError, Equatable, Sendable {
        let article: URL
        var directPDF: URL? = nil
        var actionTitle: String { directPDF == nil ? "Open source" : "Open PDF" }
        var actionURL: URL { directPDF ?? article }
        var errorDescription: String? {
            directPDF == nil ? "Open the source page to look for the PDF." : "Open the PDF in your browser."
        }
    }
    struct Found: Sendable {
        enum Origin: Equatable, Sendable { case download, reference, search }
        let data: Data
        let source: URL
        let version: String
        var origin: Origin = .download
        var isPreprint: Bool { version == "Preprint" }
    }
    struct Resource: Sendable {
        let data: Data
        let url: URL
        let html: Bool
    }
    typealias Loader = @Sendable (URL, Date) async throws -> Resource
    typealias Locations = @Sendable (String, Date) async throws -> [Candidate]
    typealias Metadata = @Sendable (ReferenceRecord, Date) async throws -> ReferenceRecord

    static func archiveID(_ record: ReferenceRecord) -> String? {
        ReferenceRecognition.archiveID(record) ?? ReferencePDFMetadata.arxivID(in: (record.fields["doi"] ?? "").replacingOccurrences(of: "10.48550/arXiv.", with: "arXiv:", options: .caseInsensitive))
    }

    static func seeds(_ record: ReferenceRecord) -> [Candidate] {
        var urls: [URL] = []
        if let id = archiveID(record), let url = URL(string: "https://arxiv.org/pdf/" + id) { urls.append(url) }
        if let id = record.fields["pmcid"], id.range(of: #"^PMC[0-9]{1,10}$"#, options: .caseInsensitive) != nil,
           let url = URL(string: "https://pmc.ncbi.nlm.nih.gov/articles/" + id.uppercased() + "/pdf/") { urls.append(url) }
        if let raw = record.fields["url"], let url = URL(string: raw), ReferencePaperLookup.publicURL(url) { urls.append(url) }
        let doi = ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "")
        if doi.hasPrefix("10.") {
            var source = URLComponents(string: "https://doi.org")!; source.path = "/" + doi
            if let url = source.url { urls.append(url) }
        }
        var seen = Set<URL>()
        return urls.filter { seen.insert($0).inserted }.map { Candidate(url: $0) }
    }

    static func resolve(_ record: ReferenceRecord, startingAt url: URL? = nil, preferOpenAccessIndex: Bool = false,
                        load: Loader? = nil, locations: Locations = openLocations,
                        metadata: Metadata = ReferencePaperLookup.pdfMetadata, preserveTransientFailure: Bool = false,
                        fallbackLocations: Locations? = nil, useArchiveFallback: Bool = false,
                        openAlexKey: @Sendable () -> String? = { nil }) async throws -> Found {
        guard let found = try await discover(record, startingAt: url, preferOpenAccessIndex: preferOpenAccessIndex,
                                             load: load, locations: locations, metadata: metadata,
                                             preserveTransientFailure: preserveTransientFailure, fallbackLocations: fallbackLocations,
                                             useArchiveFallback: useArchiveFallback, openAlexKey: openAlexKey).1 else {
            throw ReferenceFailure("No accessible PDF found.")
        }
        return found
    }

    static func fromLink(_ url: URL, target: ReferenceRecord?, load: Loader? = nil) async throws -> (ReferenceRecord, Found?) {
        try await discover(target, startingAt: url, includeRecordSources: false, load: load, locations: openLocations, metadata: ReferencePaperLookup.pdfMetadata)
    }

    private static func discover(_ record: ReferenceRecord?, startingAt url: URL?, includeRecordSources: Bool = true,
                                 preferOpenAccessIndex: Bool = false, load customLoad: Loader?, locations: Locations,
                                 metadata: Metadata, preserveTransientFailure: Bool = false,
                                 fallbackLocations: Locations? = nil, useArchiveFallback: Bool = false,
                                 openAlexKey: @Sendable () -> String? = { nil }) async throws -> (ReferenceRecord, Found?) {
        try Task.checkCancellation(); try NetworkAccess.requireOnline()
        let boundedLookup = fallbackLocations != nil
        let deadline = Date().addingTimeInterval(boundedLookup ? 35 : 90)
        var queue = url.map { [Candidate(url: $0)] } ?? []
        if includeRecordSources, let record { queue += seeds(record) }
        var seen: [URL: Set<String>] = [:]
        var blockedHosts = Set<String>(), timedOutHosts = Set<String>(), timedOutURLs = Set<URL>(), indexed = false, attempts = 0
        var identified = record ?? ReferenceRecord()
        var transientFailure: Error?
        var content: Candidate?
        func indexedLocations(_ doi: String, _ limit: Date) async throws -> [Candidate] {
            var copies = try await locations(doi, limit)
            if let index = copies.firstIndex(where: \.isOpenAlexContent) {
                content = copies.remove(at: index)
            }
            return boundedLookup ? await index.ordered(copies, for: doi) : copies
        }
        var browserPDF = record.flatMap(ReferencePublisherSource.openArticle).map { BrowserPDF(article: $0) }
        var prefetchedFallback: Task<[Candidate], Error>?
        defer { prefetchedFallback?.cancel() }
        func rememberTransientFailure(_ error: Error) {
            if isTransient(error) { transientFailure = error }
        }
        if preferOpenAccessIndex, let record, archiveID(record) == nil {
            let doi = ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "")
            if doi.hasPrefix("10.") {
                if let lookup = fallbackLocations {
                    prefetchedFallback = Task {
                        try await Task.sleep(for: .milliseconds(200))
                        return try await lookup(doi, min(deadline, Date().addingTimeInterval(4)))
                    }
                }
                indexed = true
                let indexDeadline = min(deadline, Date().addingTimeInterval(6))
                do { queue.insert(contentsOf: try await indexedLocations(doi, indexDeadline), at: 0) }
                catch is CancellationError { throw CancellationError() }
                catch { rememberTransientFailure(error) }
            }
        }
        var fallback = fallbackLocations
        let attemptLimit = fallback == nil ? 8 : 10
        var archivePending = useArchiveFallback
        var freeDeadline: Date?
        var retriedPDF = false
        var backup: (url: URL, task: Task<Resource, Error>)?
        defer { backup?.task.cancel() }
        var landingReference: ReferenceRecord?
        var last: Error = ReferenceFailure("No accessible PDF found. You can add a local PDF.")
        while Date() < deadline {
            try Task.checkCancellation()
            let nextCandidate = queue.first { !timedOutHosts.contains($0.url.host() ?? "") } ?? queue.first
            if indexed, queue.isEmpty || attempts >= 2 || nextCandidate?.url.host() == "doi.org", let lookup = fallback {
                fallback = nil
                let doi = ReferenceDuplicates.normaliseDOI(identified.fields["doi"] ?? "")
                if doi.hasPrefix("10.") {
                    do {
                        let found: [Candidate]
                        if let prefetchedFallback { found = try await prefetchedFallback.value }
                        else { found = try await lookup(doi, min(deadline, Date().addingTimeInterval(4))) }
                        queue.insert(contentsOf: await index.ordered(found, for: doi), at: 0)
                    } catch is CancellationError { throw CancellationError() }
                    catch { try Task.checkCancellation(); rememberTransientFailure(error) }
                }
            }
            // A slow repository must not use the entire lookup budget when another copy is available.
            if boundedLookup, content != nil, freeDeadline == nil, deadline.timeIntervalSinceNow <= 21 {
                freeDeadline = openAlexKey()?.isEmpty == false ? deadline.addingTimeInterval(-8) : deadline
            }
            if let freeDeadline, Date() >= freeDeadline, let fallback = content {
                archivePending = false
                content = nil
                queue = [fallback]
            } else if attempts >= attemptLimit || (queue.isEmpty && indexed) {
                if archivePending, let archive = archiveCandidate(for: identified) {
                    archivePending = false
                    queue = [archive]
                } else if let fallback = content {
                    content = nil
                    queue = [fallback]
                } else { break }
            }
            if queue.isEmpty {
                guard includeRecordSources, !indexed else { break }
                indexed = true
                if record != nil && (identified.fields["doi"] ?? "").isEmpty && archiveID(identified) == nil && ReferenceRecognition.eligible(identified) {
                    do {
                        let found = try await metadata(identified, deadline)
                        if ReferencePaperLookup.matches(identified, fields: found.fields) {
                            for key in ["doi", "url", "eprint", "archiveprefix"] where identified.fields[key] == nil { identified.fields[key] = found.fields[key] }
                            queue = seeds(identified)
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch { rememberTransientFailure(error) }
                }
                var doi = ReferenceDuplicates.normaliseDOI(identified.fields["doi"] ?? "")
                if doi.isEmpty, let id = archiveID(identified) { doi = "10.48550/arxiv." + ReferenceArxiv.base(id) }
                if doi.hasPrefix("10.") {
                    let indexDeadline = preferOpenAccessIndex ? min(deadline, Date().addingTimeInterval(6)) : deadline
                    do { queue += try await indexedLocations(doi, indexDeadline) }
                    catch is CancellationError { throw CancellationError() }
                    catch { rememberTransientFailure(error) }
                }
                if queue.isEmpty { continue }
                if Date() >= deadline { break }
            }
            let next = queue.firstIndex { !timedOutHosts.contains($0.url.host() ?? "") } ?? queue.startIndex
            let candidate = queue.remove(at: next)
            if boundedLookup, let article = browserPDF?.article, ReferencePublisherSource.requiresManualPDFDownload(article),
               candidate.url.host() == "doi.org", ReferenceDuplicates.normaliseDOI(candidate.url.absoluteString)
                   == ReferenceDuplicates.normaliseDOI(identified.fields["doi"] ?? "") { continue }
            if candidate.isPublicPDF, let article = ReferencePublisherSource.browserArticle(forPublicPDF: candidate.url) {
                let directPDF = ReferencePublisherSource.directBrowserPDF(candidate.url)
                if browserPDF?.directPDF == nil { browserPDF = BrowserPDF(article: article, directPDF: directPDF) }
                continue
            }
            var requestKey = candidate.url
            if candidate.url.host()?.lowercased() == "dx.doi.org", candidate.url.query == nil, candidate.url.fragment == nil,
               var components = URLComponents(url: candidate.url, resolvingAgainstBaseURL: false) {
                components.host = "doi.org"
                requestKey = components.url ?? candidate.url
            }
            let evidence = (candidate.alternateDOI ?? "") + "|" + (candidate.relatedArchiveID ?? "")
            guard ReferencePaperLookup.publicURL(candidate.url),
                  seen[candidate.url, default: []].insert(evidence).inserted else { continue }
            func rememberPublicLink() {
                guard preserveTransientFailure, browserPDF?.directPDF == nil, candidate.isPublicPDF,
                      let directPDF = ReferencePublisherSource.directBrowserPDF(candidate.url) else { return }
                let article = seeds(identified).last?.url ?? directPDF
                browserPDF = BrowserPDF(article: article, directPDF: directPDF)
            }
            if timedOutURLs.contains(requestKey) {
                rememberPublicLink()
                continue
            }
            if blockedHosts.contains(candidate.url.host ?? "") {
                rememberPublicLink()
                continue
            }
            attempts += 1
            do {
                let file = candidate.isPublicPDF || candidate.isOpenAlexContent || candidate.url.host() == "scholar.archive.org"
                let candidateBudget: TimeInterval = timedOutHosts.contains(candidate.url.host() ?? "") ? 3 : (file ? 12 : 5)
                let started = Date()
                let sourceDeadline = candidate.isOpenAlexContent ? deadline : freeDeadline ?? deadline
                let transferDeadline = boundedLookup ? min(sourceDeadline, started.addingTimeInterval(candidateBudget)) : deadline
                // A DOI redirect can otherwise spend a second full timeout on the same repository.
                let redirectExclusions = boundedLookup ? blockedHosts.union(timedOutHosts) : blockedHosts
                let load: Loader = customLoad ?? { url, limit in
                    try await ReferencePDFTransfer.fetchRestricted(url, deadline: limit, allowedHosts: nil,
                                                                  busyHosts: redirectExclusions, finishActivePDF: boundedLookup)
                }
                let resource: Resource
                if candidate.isOpenAlexContent {
                    guard let key = openAlexKey(), !key.isEmpty else { continue }
                    do {
                        resource = try await openAlexPDF(candidate.url, key: key, deadline: transferDeadline, load: load)
                    } catch is CancellationError { throw CancellationError() }
                    catch { try Task.checkCancellation(); continue }
                } else if let pending = backup, pending.url == candidate.url {
                    backup = nil
                    resource = try await withTaskCancellationHandler { try await pending.task.value } onCancel: { pending.task.cancel() }
                } else {
                    do { resource = try await load(candidate.url, transferDeadline) }
                    catch let error as ReferencePDFTransfer.Busy
                        where boundedLookup && candidate.isPublicPDF && !retriedPDF && error.allowsQuickRetry
                            && (Date().timeIntervalSince(started) < 6 || candidate.version == "Published version")
                            && sourceDeadline.timeIntervalSinceNow > 4 {
                        retriedPDF = true
                        // Overlap one independent copy with the retry, keeping the publisher first.
                        if attempts < attemptLimit, let next = queue.first, next.isPublicPDF, !next.isOpenAlexContent,
                           let host = next.url.host(), host != error.host, host != candidate.url.host(),
                           !blockedHosts.contains(host), !timedOutHosts.contains(host), seen[next.url] == nil,
                           ReferencePaperLookup.publicURL(next.url), !ReferencePublisherSource.requiresManualPDFDownload(next.url) {
                            let limit = min(sourceDeadline, Date().addingTimeInterval(12))
                            backup = (next.url, Task { try await load(next.url, limit) })
                        }
                        try await Task.sleep(for: .seconds(1))
                        let retry = dspaceContentURL(candidate.url) ?? candidate.url
                        let retryBudget = Date().timeIntervalSince(started) > 6 ? 4.0 : 8.0
                        resource = try await load(retry, min(sourceDeadline, Date().addingTimeInterval(retryBudget)))
                    }
                }
                try Task.checkCancellation()
                guard Date() < deadline || (boundedLookup && !resource.html) else { break }
                if resource.html {
                    if candidate.url.host() == "scholar.archive.org" { continue }
                    if preserveTransientFailure, browserPDF == nil, !candidate.isPublicPDF,
                       seeds(identified).contains(where: { $0.url == candidate.url }),
                       ReferencePaperLookup.citableWebURL(candidate.url) {
                        browserPDF = BrowserPDF(article: candidate.url)
                    }
                    // Only explicit PDF metadata and PDF alternate links, never arbitrary page links.
                    let allowReference = record == nil && attempts == 1 && ReferencePaperLookup.citableWebURL(candidate.url)
                    let landing = ReferencePaperLookup.landing(resource.data, base: resource.url, includeReference: allowReference || record != nil)
                    if allowReference { landingReference = landing.reference }
                    if preserveTransientFailure, browserPDF?.directPDF == nil, !candidate.isPublicPDF,
                       ReferencePaperLookup.citableWebURL(candidate.url), let reference = landing.reference {
                        let expectedDOI = ReferenceDuplicates.normaliseDOI(identified.fields["doi"] ?? "")
                        let pageDOI = ReferenceDuplicates.normaliseDOI(reference.fields["doi"] ?? "")
                        var titleOnly = identified
                        titleOnly.fields.removeValue(forKey: "doi")
                        if !expectedDOI.isEmpty, expectedDOI == pageDOI,
                           ReferencePaperLookup.matches(titleOnly, fields: ["title": reference.title]) {
                            browserPDF = BrowserPDF(article: candidate.url)
                        }
                    }
                    queue.insert(contentsOf: landing.pdfs.map {
                        Candidate(url: $0, version: candidate.version, alternateDOI: candidate.alternateDOI,
                                  relatedArchiveID: candidate.relatedArchiveID, isPublicPDF: true)
                    }, at: 0)
                    if candidate.isPublicPDF, let content = dspaceContentURL(candidate.url) {
                        let alternative = Candidate(url: content, version: candidate.version, alternateDOI: candidate.alternateDOI,
                                                    relatedArchiveID: candidate.relatedArchiveID, isPublicPDF: true)
                        queue.insert(alternative, at: 0)
                    }
                    continue
                }
                let declaredPaper = landingReference.flatMap { $0.fields["doi"] == nil ? nil : $0 }
                let expected = record == nil ? declaredPaper : identified
                let matchingExistingRecord = record != nil
                let result = try await DocumentWorkerPool.shared.run { () throws -> (record: ReferenceRecord, version: String?)? in
                    try Task.checkCancellation()
                    guard let pdf = readablePDF(resource.data) else { return nil }
                    let extraction = ReferencePDFMetadata.extract(pdf, fallback: "")
                    var version = extraction.acceptedManuscript ? "Accepted manuscript" : nil
                    if let expected {
                        if let doi = candidate.alternateDOI {
                            guard matchesOpenAIREVersion(pdf, fields: extraction.fields, for: expected, doi: doi) else { return nil }
                        } else if !matchesPDF(extraction.fields, for: expected) {
                            let linkedArchive = candidate.relatedArchiveID.map {
                                matchesLinkedArchive(extraction.fields, for: expected, archiveID: $0)
                            } ?? false
                            guard linkedArchive || matchesArxivDownload(extraction.fields, for: expected, source: resource.url) else { return nil }
                            version = version ?? (linkedArchive ? "Preprint" : "arXiv copy")
                        }
                        if matchingExistingRecord { return (expected, version) }
                    }
                    var draft = extraction.draft
                    if draft.fields["title"] == "" {
                        draft.fields["title"] = resource.url.deletingPathExtension().lastPathComponent
                    }
                    return (draft, version)
                }
                try Task.checkCancellation()
                guard let result else { last = ReferenceFailure("The PDF could not be matched or opened. You can add it locally after checking."); continue }
                let version = result.version ?? copyVersion(candidate.version, source: resource.url, paper: expected)
                if boundedLookup, candidate.isPublicPDF, !candidate.isOpenAlexContent,
                   let host = candidate.url.host(), let doi = expected?.fields["doi"] {
                    await index.remember(host, for: ReferenceDuplicates.normaliseDOI(doi))
                }
                let source = candidate.url.host() == "api.nva.unit.no" ? candidate.url : resource.url
                return (result.record, Found(data: resource.data, source: source, version: version))
            } catch is CancellationError { throw CancellationError() }
            catch let busy as ReferencePDFTransfer.Busy {
                blockedHosts.insert(busy.host)
                last = busy
                rememberTransientFailure(busy)
                rememberPublicLink()
            } catch {
                last = error
                rememberTransientFailure(error)
                if (error as? URLError)?.code == .timedOut, let host = candidate.url.host() {
                    timedOutHosts.insert(host)
                    timedOutURLs.insert(requestKey)
                }
                if error is ReferencePDFTransfer.BrowserRequired, preserveTransientFailure, browserPDF == nil,
                   !candidate.isPublicPDF, ReferencePaperLookup.citableWebURL(candidate.url) {
                    browserPDF = BrowserPDF(article: candidate.url)
                }
                if error is ReferencePDFTransfer.BrowserRequired || (error as? URLError)?.code == .timedOut ||
                    (error as? ReferenceFailure)?.retryable == true { rememberPublicLink() }
            }
        }
        try Task.checkCancellation()
        try NetworkAccess.requireOnline()
        if let landingReference { return (landingReference, nil) }
        if preserveTransientFailure {
            if let browserPDF { throw browserPDF }
            if let transientFailure { throw transientFailure }
            if Date() >= deadline { throw ReferenceFailure("PDF lookup timed out. Try again.", retryable: true) }
        }
        throw last
    }

    // Keep credentials and temporary storage redirects out of the candidate list and the returned source.
    private static func openAlexPDF(_ url: URL, key: String, deadline: Date, load: Loader) async throws -> Resource {
        guard url.absoluteString.range(of: #"^https://content\.openalex\.org/works/W[0-9]+\.pdf$"#, options: .regularExpression) != nil,
              var request = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
        request.queryItems = [.init(name: "api_key", value: key)]
        guard let endpoint = request.url else { throw URLError(.badURL) }
        let response = try await load(endpoint, deadline)
        guard !response.html else { throw URLError(.badServerResponse) }
        return Resource(data: response.data, url: url, html: false)
    }

    private static func archiveCandidate(for paper: ReferenceRecord) -> Candidate? {
        let doi = ReferenceDuplicates.normaliseDOI(paper.fields["doi"] ?? "")
        guard ["article", "inproceedings", "conference"].contains(paper.type),
              ReferencePaperLookup.crossrefDOIURL(doi) != nil else { return nil }
        var lookup = URLComponents(string: "https://scholar.archive.org/api/fatcat/v2/release/lookup/fulltext")!
        lookup.queryItems = [.init(name: "id_type", value: "doi"), .init(name: "id_value", value: doi)]
        return lookup.url.map { Candidate(url: $0, version: "Archived copy") }
    }

    static func dspaceContentURL(_ url: URL) -> URL? {
        guard ReferencePaperLookup.publicURL(url), var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.query == nil, components.fragment == nil else { return nil }
        let parts = components.path.split(separator: "/")
        guard parts.count == 3, parts[0] == "bitstreams", parts[2] == "download",
              UUID(uuidString: String(parts[1])) != nil else { return nil }
        components.path = "/server/api/core/bitstreams/\(parts[1])/content"
        return components.url
    }

    static func isTransient(_ error: Error) -> Bool {
        error is URLError || error is ReferencePDFTransfer.Busy || (error as? ReferenceFailure)?.retryable == true
    }

    static func copyVersion(_ declared: String, source: URL, paper: ReferenceRecord?) -> String {
        if declared == "Published version" || declared == "Accepted manuscript" { return declared }
        let host = source.host() ?? ""
        if declared == "Preprint" || host == "arxiv.org" || host.hasSuffix(".arxiv.org")
            || host == "researchsquare.com" || host.hasSuffix(".researchsquare.com")
            || paper.map({ ReferenceKind.classify($0) == .preprint }) == true {
            return "Preprint"
        }
        return declared
    }

    static func readLocal(_ url: URL, for record: ReferenceRecord) throws -> Data {
        let data = try loadLocalPDF(url)
        guard try validate(data, for: record) else { throw ReferenceFailure("This PDF does not match the selected paper. Check the downloaded file.") }
        return data
    }

    static func loadLocalPDF(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard url.isFileURL, let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= ReferencePaperLookup.pdfLimit else { throw ReferenceFailure("Choose a PDF smaller than 50 MB.") }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: ReferencePaperLookup.pdfLimit + 1) ?? Data()
        guard data.count <= ReferencePaperLookup.pdfLimit else { throw ReferenceFailure("Choose a PDF smaller than 50 MB.") }
        return data
    }

    static func validate(_ data: Data, for record: ReferenceRecord) throws -> Bool {
        try matchingLocalPDF(data, among: [record]) == 0
    }

    static func matchingLocalPDF(_ data: Data, among records: [ReferenceRecord]) throws -> Int? {
        try Task.checkCancellation()
        guard let pdf = readablePDF(data) else { return nil }
        let evidence = ReferencePDFMetadata.extract(pdf, fallback: "")
        var match: Int?
        for (index, record) in records.enumerated() {
            try Task.checkCancellation()
            guard matchesLocalPDF(pdf, evidence: evidence, for: record) else { continue }
            guard match == nil else { return nil }
            match = index
        }
        return match
    }

    private static func matchesLocalPDF(_ pdf: PDFDocument, evidence: ReferencePDFMetadata.Extraction,
                                        for record: ReferenceRecord) -> Bool {
        if matchesPDF(evidence.fields, for: record) { return true }
        // Verify the edition independently when the embedded title describes the byline.
        guard record.type == "book", evidence.kind == .book || evidence.kind == .other,
              let isbn = ReferenceBookLookup.isbn(record.fields["isbn"] ?? ""),
              isbn == ReferenceBookLookup.isbn(evidence.fields["isbn"] ?? ""),
              let bookDOI = evidence.bookDOI,
              bookDOI == ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "") else { return false }
        return ReferenceBookLookup.hasPrintedTitle(record.title, in: pdf)
    }

    static func matchesArxivDownload(_ fields: [String: String], for record: ReferenceRecord, source: URL) -> Bool {
        guard let id = archiveID(record), fields["eprint"] == nil,
              source.absoluteString == "https://arxiv.org/pdf/" + id,
              let doi = fields["doi"].map(ReferenceDuplicates.normaliseDOI),
              doi.hasPrefix("10."), !doi.hasPrefix("10.48550/") else { return false }
        let expectedDOI = ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "")
        guard expectedDOI.isEmpty || expectedDOI.hasPrefix("10.48550/") || expectedDOI == doi else { return false }
        var title = record
        title.fields.removeValue(forKey: "doi")
        let printedTitle = (fields["title"] ?? "").lowercased()
        guard !["supplementary", "supplemental", "supporting information"].contains(where: printedTitle.contains) else { return false }
        return ReferencePaperLookup.matches(title, fields: fields)
    }

    static func matchesPDF(_ fields: [String: String], for record: ReferenceRecord) -> Bool {
        let extractedTitle = (fields["title"] ?? "").lowercased()
        if ["supplementary", "supplemental", "supporting information"].contains(where: extractedTitle.contains), !ReferencePaperLookup.matches(record, fields: ["title": fields["title"] ?? ""]) { return false }
        if let wanted = archiveID(record) {
            guard let actual = fields["eprint"], ReferenceArxiv.base(actual).lowercased() == ReferenceArxiv.base(wanted).lowercased() else { return false }
            return !wanted.contains("v") || wanted.lowercased() == actual.lowercased()
        }
        // A book DOI can appear in a chapter. Whole books require a matching title too.
        if ["book", "proceedings", "collection"].contains(record.type) {
            let wanted = ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? ""), actual = ReferenceDuplicates.normaliseDOI(fields["doi"] ?? "")
            if !wanted.isEmpty && !actual.isEmpty && wanted != actual { return false }
            if record.type == "book" { return ReferenceBookLookup.matchesPDF(fields, for: record) }
            var titleOnly = record; titleOnly.fields.removeValue(forKey: "doi")
            return ReferencePaperLookup.matches(titleOnly, fields: ["title": fields["title"] ?? ""])
        }
        return ReferencePaperLookup.matches(record, fields: fields)
    }

    static func matchesLinkedArchive(_ fields: [String: String], for record: ReferenceRecord, archiveID: String) -> Bool {
        guard ["article", "inproceedings", "conference"].contains(record.type),
              let actual = fields["eprint"],
              ReferenceArxiv.base(actual).lowercased() == ReferenceArxiv.base(archiveID).lowercased() else { return false }
        func titleKey(_ title: String) -> [Character] {
            Array(ReferenceText.display(title)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .filter { $0.isLetter || $0.isNumber })
        }
        let expected = titleKey(record.title)
        let actualTitle = titleKey(fields["title"] ?? "")
        guard expected.count >= 40 else { return false }
        if expected == actualTitle { return true }
        guard abs(expected.count - actualTitle.count) == 1 else { return false }
        let shorter = expected.count < actualTitle.count ? expected : actualTitle
        let longer = expected.count < actualTitle.count ? actualTitle : expected
        var position = 0
        while position < shorter.count && shorter[position] == longer[position] { position += 1 }
        return shorter[position...].elementsEqual(longer[(position + 1)...])
    }

    static func matchesOpenAIREVersion(_ pdf: PDFDocument, fields: [String: String], for record: ReferenceRecord, doi: String) -> Bool {
        guard ReferenceDuplicates.normaliseDOI(fields["doi"] ?? "") == doi,
              ["article", "inproceedings", "conference"].contains(record.type) else { return false }
        let extractedTitle = (fields["title"] ?? "").lowercased()
        guard !["supplementary", "supplemental", "supporting information"].contains(where: extractedTitle.contains) else { return false }
        var titleOnly = record
        titleOnly.fields.removeValue(forKey: "doi")
        return ReferencePaperLookup.matches(titleOnly, fields: fields) || ReferenceBookLookup.hasPrintedTitle(record.title, in: pdf)
    }

    private static func readablePDF(_ data: Data) -> PDFDocument? {
        guard data.count <= ReferencePaperLookup.pdfLimit, data.prefix(5) == Data("%PDF-".utf8),
              let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.pageCount > 0 else { return nil }
        if pdf.pageCount == 1, let text = pdf.page(at: 0)?.string?.lowercased(),
           text.contains("manuscript draft"), text.contains("manuscript number"),
           text.contains("first author") || text.contains("corresponding author") { return nil }
        return pdf
    }

    static func openLocations(_ doi: String, deadline: Date) async throws -> [Candidate] {
        var candidates: [Candidate]
        if let batch = await index.take(doi) {
            candidates = batch
        } else {
            let data = try await ReferencePaperLookup.openAccessData(doi: doi, deadline: deadline)
            candidates = try parseLocations(data, doi: doi)
        }
        if let publication = candidates.compactMap(\.nvaPublication).first {
            do {
                if let file = try await ReferencePaperLookup.nvaOpenPDF(publication, doi: doi,
                        deadline: min(deadline, Date().addingTimeInterval(4))) {
                    candidates.insert(file, at: 0)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
        }
        if let position = candidates.firstIndex(where: { ReferencePMCOpenAccess.identifier(in: $0.url) != nil }),
           let id = ReferencePMCOpenAccess.identifier(in: candidates[position].url) {
            do {
                let repositoryDeadline = min(deadline, Date().addingTimeInterval(3))
                if let copy = try await ReferencePaperLookup.pmcOpenPDF(id: id, doi: doi, deadline: repositoryDeadline) {
                    candidates.insert(copy, at: copy.version == "Published version" ? 0 : position)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
        }
        if let position = candidates.firstIndex(where: { ReferenceZenodoOpenAccess.recordID(for: $0.url) != nil }),
           let id = ReferenceZenodoOpenAccess.recordID(for: candidates[position].url) {
            do {
                let files = try await ReferencePaperLookup.zenodoOpenPDFs(id: id, doi: doi,
                    deadline: min(deadline, Date().addingTimeInterval(2)))
                let version = candidates[position].version
                let first = candidates.first?.url.host == "pmc-oa-opendata.s3.amazonaws.com" ? 1 : 0
                candidates.insert(contentsOf: files.map { Candidate(url: $0, version: version) }, at: first)
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
        }
        return candidates
    }
    static func additionalOpenLocations(_ doi: String, deadline: Date, contactEmail: String? = nil) async throws -> [Candidate] {
        async let published = ReferencePaperLookup.crossrefPublicPDFs(doi, deadline: deadline)
        let contact = (contactEmail ?? (Bundle.main.object(forInfoDictionaryKey: "RemileUnpaywallContactEmail") as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        async let unpaywall = ReferencePaperLookup.unpaywallPDFs(doi, email: contact, deadline: deadline)
        var repository: [Candidate] = []
        var repositoryError: Error?
        do { repository = try await openAIRERepositoryCopies(doi, deadline: deadline) }
        catch is CancellationError { throw CancellationError() }
        catch { repositoryError = error }
        let openCopies: [Candidate]
        var openError: Error?
        do { openCopies = try await unpaywall }
        catch is CancellationError { throw CancellationError() }
        catch { try Task.checkCancellation(); openCopies = []; openError = error }
        let publication: [Candidate]
        do { publication = try await published }
        catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            if !repository.isEmpty || !openCopies.isEmpty { return openCopies + repository }
            if let repositoryError, !isTransient(error) { throw repositoryError }
            throw error
        }
        let copies = openCopies + publication + repository
        if copies.isEmpty {
            if let repositoryError { throw repositoryError }
            if let openError { throw openError }
        }
        return copies
    }

    static func openAIRERepositoryCopies(_ doi: String, deadline: Date) async throws -> [Candidate] {
        let data = try await ReferencePaperLookup.openAIREData(doi: doi, deadline: deadline)
        return try parseOpenAIRERepositoryCopies(data, doi: doi)
    }

    static func parseOpenAIRERepositoryCopies(_ data: Data, doi: String) throws -> [Candidate] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let records = object["results"] as? [[String: Any]] else { return [] }
        let query = ReferenceDuplicates.normaliseDOI(doi)
        var seen = Set<URL>()
        var candidates: [Candidate] = []
        for record in records.prefix(3) {
            let identifiers = openAIREIdentifiers(record)
            guard identifiers.contains(query) else { continue }
            for instance in record["instances"] as? [[String: Any]] ?? [] {
                guard let right = instance["accessRight"] as? [String: Any],
                      (right["code"] as? String == "c_abf2" || right["label"] as? String == "OPEN") else { continue }
                let instanceIdentifiers = openAIREIdentifiers(instance)
                for address in instance["urls"] as? [String] ?? [] {
                    guard let url = URL(string: address), ReferencePaperLookup.publicURL(url) else { continue }
                    let publisher = ReferencePublisherSource.browserArticle(forPublicPDF: url)
                    if ReferencePublisherSource.requiresManualPDFDownload(url), publisher == nil { continue }
                    let alternate: String?
                    if ["doi.org", "dx.doi.org"].contains(url.host() ?? "") {
                        let doi = ReferenceDuplicates.normaliseDOI(String(url.path().dropFirst()))
                        guard doi != query, identifiers.contains(doi), instanceIdentifiers.contains(doi) else { continue }
                        alternate = doi
                    } else {
                        alternate = nil
                    }
                    guard seen.insert(url).inserted else { continue }
                    let archiveID = url.host()?.lowercased() == "arxiv.org"
                        ? ReferencePDFMetadata.arxivID(in: url.absoluteString) : nil
                    let archivePIDs = (record["pids"] as? [[String: String]] ?? []).filter { $0["scheme"]?.lowercased() == "arxiv" }
                    let instancePIDs = (instance["pids"] as? [[String: String]] ?? []).filter { $0["scheme"]?.lowercased() == "arxiv" }
                    let linkedArchive = archiveID.flatMap { id -> String? in
                        let base = ReferenceArxiv.base(id).lowercased()
                        let rootMatches = archivePIDs.contains { ReferenceArxiv.base($0["value"] ?? "").lowercased() == base }
                        let instanceMatches = instancePIDs.contains { ReferenceArxiv.base($0["value"] ?? "").lowercased() == base }
                        return rootMatches && instanceMatches ? id : nil
                    }
                    let host = url.host() ?? ""
                    let archiveFile = (host == "hal.science" || host.hasSuffix(".hal.science")) && url.lastPathComponent == "document"
                    let isPublicPDF = publisher != nil || archiveFile || url.pathExtension.lowercased() == "pdf"
                    let version = (instance["type"] as? String)?.lowercased() == "preprint" ? "Preprint" : "Open repository copy"
                    candidates.append(Candidate(url: url, version: version, alternateDOI: alternate,
                                                relatedArchiveID: linkedArchive, isPublicPDF: isPublicPDF))
                }
            }
        }
        return Array((candidates.filter(\.isPublicPDF) + candidates.filter { !$0.isPublicPDF }).prefix(6))
    }

    private static func openAIREIdentifiers(_ item: [String: Any]) -> Set<String> {
        let identifiers = item["pids"] as? [[String: String]] ?? []
        return Set(identifiers.compactMap { identifier in
            guard identifier["scheme"]?.lowercased() == "doi", let value = identifier["value"] else { return nil }
            let doi = ReferenceDuplicates.normaliseDOI(value)
            return doi.hasPrefix("10.") && doi.contains("/") ? doi : nil
        })
    }

    static func parseUnpaywallLocations(_ data: Data, doi: String) throws -> [Candidate] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              ReferenceDuplicates.normaliseDOI(object["doi"] as? String ?? "") == ReferenceDuplicates.normaliseDOI(doi),
              object["is_oa"] as? Bool == true else { return [] }
        var locations = object["oa_locations"] as? [[String: Any]] ?? []
        if let best = object["best_oa_location"] as? [String: Any] { locations.insert(best, at: 0) }
        var seen = Set<URL>()
        var candidates: [Candidate] = []
        for location in locations {
            let version = ["publishedVersion": "Published version", "acceptedVersion": "Accepted manuscript",
                           "submittedVersion": "Preprint"][location["version"] as? String ?? ""] ?? ""
            for key in ["url_for_pdf", "url_for_landing_page"] {
                guard let raw = location[key] as? String, var components = URLComponents(string: raw) else { continue }
                if components.scheme?.lowercased() == "http" { components.scheme = "https" }
                guard let url = components.url, ReferencePaperLookup.publicURL(url), seen.insert(url).inserted else { continue }
                let archive = url.host()?.lowercased() == "arxiv.org"
                    ? ReferencePDFMetadata.arxivID(in: url.absoluteString) : nil
                candidates.append(Candidate(url: url, version: version, relatedArchiveID: archive,
                                            isPublicPDF: key == "url_for_pdf"))
            }
            if candidates.count >= 12 { break }
        }
        return Array(candidates.prefix(12))
    }

    static func parseLocations(_ data: Data, doi: String? = nil) throws -> [Candidate] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return parseLocations(object, doi: doi)
    }

    static func parseLocations(_ object: [String: Any], doi: String?) -> [Candidate] {
        let matchesDOI = doi.map { ReferenceDuplicates.normaliseDOI($0) == ReferenceDuplicates.normaliseDOI(object["doi"] as? String ?? "") }
        if matchesDOI == false, object["doi"] is String { return [] }
        var locations = object["locations"] as? [[String: Any]] ?? []
        if let best = object["best_oa_location"] as? [String: Any] { locations.insert(best, at: 0) }
        func rank(_ item: [String: Any]) -> Int { item["version"] as? String == "publishedVersion" ? 0 : item["version"] as? String == "acceptedVersion" ? 1 : 2 }
        func publicLocation(_ raw: String) -> URL? {
            guard var components = URLComponents(string: raw) else { return nil }
            if components.scheme?.lowercased() == "http" { components.scheme = "https" }
            guard let url = components.url, ReferencePaperLookup.publicURL(url) else { return nil }
            return url
        }
        var seen = Set<URL>(), result: [Candidate] = []
        for item in locations.filter({ $0["is_oa"] as? Bool == true }).sorted(by: { rank($0) < rank($1) }) {
            let version = ["publishedVersion": "Published version", "acceptedVersion": "Accepted manuscript", "submittedVersion": "Preprint"][item["version"] as? String ?? ""] ?? ""
            for key in ["pdf_url", "landing_page_url"] {
                if let raw = item[key] as? String, let url = publicLocation(raw), seen.insert(url).inserted {
                    var archive: String?
                    if matchesDOI == true, doi?.isEmpty == false, url.host() == "arxiv.org",
                       let id = ReferencePDFMetadata.arxivID(in: url.absoluteString),
                       item["id"] as? String == "pmh:oai:arXiv.org:" + id,
                       url.path == "/pdf/" + id || url.path == "/abs/" + id {
                        archive = id
                    }
                    let publication = matchesDOI == true ? ReferenceNVAOpenAccess.publication(item["id"] as? String) : nil
                    result.append(Candidate(url: url, version: version, relatedArchiveID: archive, isPublicPDF: key == "pdf_url",
                                            nvaPublication: publication))
                }
            }
            if result.count >= 12 { break }
        }
        if let access = object["open_access"] as? [String: Any], access["is_oa"] as? Bool == true,
           let raw = access["oa_url"] as? String, let url = publicLocation(raw), seen.insert(url).inserted {
            result.append(Candidate(url: url, isPublicPDF: url.pathExtension.lowercased() == "pdf"))
        }
        // OpenAlex can mark a repository landing page closed even when its article is open.
        // Inspect only public HTTPS landing pages and verify any PDF they advertise.
        if locations.contains(where: { $0["is_oa"] as? Bool == true }) {
            for item in locations where item["is_oa"] as? Bool != true {
                guard (item["source"] as? [String: Any])?["type"] as? String == "repository",
                      let raw = item["landing_page_url"] as? String, let url = publicLocation(raw),
                      seen.insert(url).inserted else { continue }
                result.append(Candidate(url: url))
            }
        }
        var copies = Array(result.prefix(12))
        if matchesDOI == true, doi?.isEmpty == false,
           ["article", "review", "proceedings-article"].contains(object["type"] as? String ?? ""),
           (object["has_content"] as? [String: Any])?["pdf"] as? Bool == true,
           let id = object["id"] as? String, id.range(of: #"^https://openalex\.org/W[0-9]+$"#, options: .regularExpression) != nil,
           let work = id.split(separator: "/").last, let url = URL(string: "https://content.openalex.org/works/\(work).pdf") {
            copies.append(Candidate(url: url, version: "OpenAlex copy", isOpenAlexContent: true))
        }
        return copies
    }
}

/// Bounded, cookie-free retrieval. Partial downloads live only for this request.
enum ReferencePDFTransfer {
    struct Busy: LocalizedError {
        let host: String
        var statusCode: Int? = nil
        var hasRetryAfter = false
        var allowsQuickRetry: Bool { statusCode == 503 && !hasRetryAfter }
        var errorDescription: String? { "The source is busy. Try again later." }
    }
    struct BrowserRequired: LocalizedError {
        var errorDescription: String? { "The source refused access. Download the PDF in your browser and add the local file." }
    }

    static func fetch(_ url: URL, deadline: Date) async throws -> ReferencePDFResolver.Resource {
        try await fetchRestricted(url, deadline: deadline, allowedHosts: nil)
    }

    static func fetchRestricted(_ url: URL, deadline: Date, allowedHosts: Set<String>?, busyHosts: Set<String> = [],
                                finishActivePDF: Bool = false) async throws -> ReferencePDFResolver.Resource {
        try NetworkAccess.requireOnline()
        guard !ReferencePublisherSource.requiresManualPDFDownload(url) else {
            throw ReferenceFailure("Use ScienceDirect’s PDF button to download this article.")
        }
        guard ReferencePaperLookup.publicURL(url), allowedHosts.map({ hosts in url.host().map(hosts.contains) ?? false }) ?? true,
              deadline.timeIntervalSinceNow > 0 else { throw ReferenceFailure("PDF lookup timed out. Try again.", retryable: true) }
        try await ReferencePDFPacing.shared.wait(url.host ?? "", deadline: deadline)
        try Task.checkCancellation(); try NetworkAccess.requireOnline()
        guard deadline.timeIntervalSinceNow > 0 else { throw ReferenceFailure("PDF lookup timed out. Try again.", retryable: true) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil; configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false; configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = min(15, deadline.timeIntervalSinceNow)
        configuration.timeoutIntervalForResource = finishActivePDF ? 150 : min(allowedHosts == nil ? 30 : 50, deadline.timeIntervalSinceNow)
        var request = URLRequest(url: url)
        // Repository file APIs may require a wildcard even when the file is a PDF.
        request.setValue("application/pdf,text/html;q=0.9,*/*;q=0.1", forHTTPHeaderField: "Accept")
        request.setValue("remile/\(RemileRelease.current) Reference", forHTTPHeaderField: "User-Agent")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("remile-pdf-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("download")
        FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let download = try ReferencePDFDownload(request: request, configuration: configuration, file: file,
                                                allowedHosts: allowedHosts, busyHosts: busyHosts)
        defer { download.cancel() }
        let lease = try NetworkAccess.gate.watch { download.cancel() }; defer { NetworkAccess.gate.release(lease) }
        SurfSearch.trace("request=resource host=\(url.host ?? "-")")
        let result = try await download.run(discoveryDeadline: finishActivePDF ? deadline : nil)
        try Task.checkCancellation(); try NetworkAccess.requireOnline()
        guard Date() < deadline || (finishActivePDF && !result.html) else {
            throw ReferenceFailure("PDF lookup timed out. Try again.", retryable: true)
        }
        return result
    }
}

actor ReferencePDFPacing {
    static let shared = ReferencePDFPacing()

    private struct Reservation {
        let id: UUID
        let start: Date
        var cancelled = false
    }

    private var reservations: [String: [Reservation]] = [:]

    func wait(_ host: String, deadline: Date = .distantFuture) async throws {
        let now = Date()
        reservations = reservations.compactMapValues { entries in
            let active = entries.filter { $0.start.addingTimeInterval(1) > now }
            return active.isEmpty ? nil : active
        }
        let start = max(now, reservations[host]?.last?.start.addingTimeInterval(1) ?? now)
        guard start < deadline else { throw URLError(.timedOut) }
        let id = UUID()
        reservations[host, default: []].append(Reservation(id: id, start: start))
        do {
            let delay = start.timeIntervalSinceNow
            if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            try Task.checkCancellation()
        } catch {
            if var entries = reservations[host], let index = entries.firstIndex(where: { $0.id == id }) {
                entries[index].cancelled = true
                // Keep a cancelled slot while later requests still depend on its timing.
                while entries.last?.cancelled == true { entries.removeLast() }
                reservations[host] = entries.isEmpty ? nil : entries
            }
            throw error
        }
    }
}
