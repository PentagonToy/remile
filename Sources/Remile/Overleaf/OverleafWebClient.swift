import Foundation
import WebKit

/// Read-only HTTP requests reuse only remile.'s own signed-in account store.
/// No editor page or collaboration socket is opened.
@MainActor enum OverleafWebClient {
    private static var webTransport = Set<UUID>()
    private static func webRequest(_ url: URL, profile: UUID, document: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        let bytes = try await OverleafJSONRequest(url: url, profile: profile, document: document).load()
        try Task.checkCancellation()
        await OverleafWebIdentity.remember(profile)
        try Task.checkCancellation()
        return bytes
    }
    struct Tag: Codable, Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let color: String?
    }
    struct Project: Codable, Identifiable, Equatable, Sendable {
        let id: String
        var name: String
        var tags: [Tag] = []
        var tagsLoaded = true
        var downloadID: UUID?
        var localName: String?
    }
    enum Failure: LocalizedError {
        case signIn, response, verification, permission, rateLimited, unavailable, sessionLocked
        var needsConnection: Bool { self == .signIn || self == .verification || self == .sessionLocked }
        var errorDescription: String? {
            switch self {
            case .signIn: return "Connect your Overleaf account to continue."
            case .response: return "Overleaf could not return this information. Try again shortly."
            case .verification: return "Overleaf needs browser verification. Open the connection screen to continue."
            case .permission: return "This Overleaf account does not have access to this information."
            case .rateLimited: return "Overleaf is receiving too many requests. Wait a moment, then retry."
            case .unavailable: return "Overleaf is temporarily unavailable. Try again shortly."
            case .sessionLocked: return "Allow access to the saved session in Connection, or sign in again."
            }
        }
    }
    nonisolated static func isLoginURL(_ url: URL) -> Bool {
        ["overleaf.com", "www.overleaf.com"].contains(url.host?.lowercased() ?? "") && ["/login", "/user/login"].contains(url.path)
    }
    nonisolated static func responseFailure(_ http: HTTPURLResponse) -> Failure? {
        if http.statusCode == 401 { return .signIn }
        if [301, 302, 303, 307, 308].contains(http.statusCode),
           let location = http.value(forHTTPHeaderField: "Location"),
           let url = URL(string: location, relativeTo: http.url)?.absoluteURL, isLoginURL(url) { return .signIn }
        if http.statusCode == 403 { return http.mimeType?.lowercased() == "application/json" ? .permission : .verification }
        if http.statusCode == 429 { return .rateLimited }
        if (500...599).contains(http.statusCode) { return .unavailable }
        guard http.statusCode == 200, http.mimeType?.lowercased() == "application/json" else { return .response }
        return nil
    }
    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    nonisolated static func reviewPath(_ path: String, document: Bool = false) -> Bool {
        let pattern = document ? "^/Project/[a-f0-9]{24}/doc/[a-f0-9]{24}/download$" : "^/project/[a-f0-9]{24}/(threads|ranges|changes/users)$"
        return path.range(of: pattern, options: .regularExpression) != nil
    }
    nonisolated static func allowedReadPath(_ path: String, document: Bool = false) -> Bool {
        (!document && ["/user/projects", "/tag"].contains(path)) || reviewPath(path, document: document)
    }
    static func request(_ path: String, profile: UUID, document: Bool = false) async throws -> Data {
        if reviewPath(path, document: document) { try OverleafReviewAccess.requireEnabled() }
        guard allowedReadPath(path, document: document) else {
            throw OverleafGit.Failure("This web connection only reads the project list and review notes. Source sync uses Git.")
        }
        try NetworkAccess.requireOnline()
        try Task.checkCancellation()
        do { try await OverleafWebIdentity.restore(profile) }
        catch Failure.sessionLocked {
            // WebKit may still hold a valid session even when the saved backup needs approval.
            do { return try await webRequest(URL(string: "https://www.overleaf.com" + path)!, profile: profile, document: document) }
            catch Failure.signIn { throw Failure.sessionLocked }
        }
        let store = OverleafWebIdentity.dataStore(profile).httpCookieStore
        let cookies = await store.allCookies()
        try Task.checkCancellation()
        let url = URL(string: "https://www.overleaf.com" + path)!
        if webTransport.contains(profile) { return try await webRequest(url, profile: profile, document: document) }
        let allowed = cookies.filter { cookie in
            let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            return ["overleaf.com", "www.overleaf.com"].contains(domain) && (cookie.expiresDate.map { $0 > Date() } ?? true) && url.path.hasPrefix(cookie.path)
        }
        guard !allowed.isEmpty else { return try await webRequest(url, profile: profile, document: document) }
        var request = URLRequest(url: url); request.timeoutInterval = 30
        for (key, value) in HTTPCookie.requestHeaderFields(with: allowed) { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("remile/\(RemileRelease.current) (Mozilla/5.0 compatible)", forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.overleaf.com/", forHTTPHeaderField: "Referer")
        let config = URLSessionConfiguration.ephemeral; config.httpCookieStorage = nil; config.urlCache = nil
        let session = URLSession(configuration: config, delegate: RedirectPolicy(), delegateQueue: nil)
        let lease = try NetworkAccess.gate.watch(session); defer { NetworkAccess.gate.release(lease) }
        defer { session.invalidateAndCancel() }
        let bytes: Data, response: URLResponse
        do { (bytes, response) = try await session.data(for: request) }
        catch let error as URLError where error.code == .badServerResponse {
            try Task.checkCancellation()
            webTransport.insert(profile); return try await webRequest(url, profile: profile, document: document)
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw Failure.response }
        if http.statusCode == 403 || responseFailure(http) == .signIn { webTransport.insert(profile); return try await webRequest(url, profile: profile, document: document) }
        if document, http.statusCode == 200 {
            return try documentPayload(bytes, response: http)
        }
        if let failure = responseFailure(http) { throw failure }
        guard bytes.count <= 8_000_000 else { throw Failure.response }
        let headers = http.allHeaderFields.reduce(into: [String: String]()) { result, field in if let key = field.key as? String, let value = field.value as? String { result[key] = value } }
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: headers, for: url) {
            try Task.checkCancellation()
            await store.setCookie(cookie)
        }
        await OverleafWebIdentity.remember(profile)
        try Task.checkCancellation()
        return bytes
    }
    nonisolated static func documentPayload(_ bytes: Data, response: HTTPURLResponse) throws -> Data {
        guard bytes.count <= 8_000_000, ["text/plain", "application/x-tex", "application/octet-stream"].contains(response.mimeType?.lowercased() ?? ""),
              let text = String(data: bytes, encoding: .utf8) else { throw Failure.response }
        return try JSONSerialization.data(withJSONObject: ["text": text, "disposition": response.value(forHTTPHeaderField: "Content-Disposition") ?? ""])
    }
    static func projects(_ profile: UUID, onList: (([Project]) -> Void)? = nil, onTags: (([Tag]) -> Void)? = nil, request: (String, UUID) async throws -> Data = {
        try await OverleafWebClient.request($0, profile: $1)
    }) async throws -> [Project] {
        let projectData = try await request("/user/projects", profile)
        try Task.checkCancellation()
        let projects = try await decodeCatalogue { try parseProjects(projectData) }
        try Task.checkCancellation()
        onList?(projects)
        try Task.checkCancellation()
        guard !projects.isEmpty || onTags != nil else { return projects }
        do {
            let tagData = try await request("/tag", profile)
            try Task.checkCancellation()
            let (listed, labels) = try await decodeCatalogue {
                let entries = try tagMemberships(tagData)
                let tags = try indexTags(entries)
                let listed = projects.map { Project(id: $0.id, name: $0.name, tags: tags[$0.id] ?? []) }
                var seen = Set<String>()
                let labels = entries.map(\.tag).filter { seen.insert($0.id).inserted }
                return (listed, labels)
            }
            onTags?(labels)
            return listed
        } catch {
            try Task.checkCancellation()
            return projects
        }
    }

    static func validateProjectList(_ data: Data) async throws {
        _ = try await decodeCatalogue { try parseProjects(data) }
    }

    private static func decodeCatalogue<Value: Sendable>(_ decode: @escaping @Sendable () throws -> Value) async throws -> Value {
        let worker = Task.detached(priority: .userInitiated, operation: decode)
        let result = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()
        return result
    }
    private nonisolated static func tagMemberships(_ data: Data) throws -> [TagMembership] {
        guard data.count <= 8_000_000, let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]], rows.count <= 10_000 else { throw Failure.response }
        var entries: [TagMembership] = []
        entries.reserveCapacity(rows.count)
        var occurrences: [String: Int] = [:]
        for row in rows {
            try Task.checkCancellation()
            guard let id = row["_id"] as? String, let name = row["name"] as? String, !name.isEmpty, let projects = row["project_ids"] as? [String], projects.count <= 10_000 else { throw Failure.response }
            let tag = Tag(id: id, name: String(name.prefix(200)), color: row["color"] as? String)
            entries.append(TagMembership(tag: tag, projects: projects))
            occurrences[id, default: 0] += 1
        }
        // Resolve repeated IDs in response order so the first row for each project still wins.
        var repeated: [String: Set<String>] = [:]
        for index in entries.indices where occurrences[entries[index].tag.id, default: 0] > 1 {
            let id = entries[index].tag.id
            entries[index].projects = entries[index].projects.filter { repeated[id, default: []].insert($0).inserted }
        }
        entries.sort { $0.tag.name.localizedStandardCompare($1.tag.name) == .orderedAscending }
        return entries
    }
    nonisolated static func parseTags(_ data: Data) throws -> [String: [Tag]] {
        try indexTags(tagMemberships(data))
    }
    private nonisolated static func indexTags(_ entries: [TagMembership]) throws -> [String: [Tag]] {
        var result: [String: [Tag]] = [:]
        for entry in entries {
            try Task.checkCancellation()
            for project in Set(entry.projects) { result[project, default: []].append(entry.tag) }
        }
        return result
    }
    static func tag(_ tagID: String, profile: UUID) async throws -> Tag? {
        let bytes = try await request("/tag", profile: profile)
        return try await decodeCatalogue { try tagMemberships(bytes).first { $0.tag.id == tagID }?.tag }
    }

    struct TagOption: Identifiable, Sendable {
        let tag: Tag
        var included: Bool
        var id: String { tag.id }
    }
    static func projectTagOptions(_ projectID: String, profile: UUID) async throws -> [TagOption] {
        let bytes = try await request("/tag", profile: profile)
        return try await decodeCatalogue { try parseTagOptions(bytes, projectID: projectID) }
    }
    nonisolated static func parseTagOptions(_ data: Data, projectID: String) throws -> [TagOption] {
        var options: [TagOption] = []
        var indices: [String: Int] = [:]
        for entry in try tagMemberships(data) {
            let included = entry.projects.contains(projectID)
            if let index = indices[entry.tag.id] {
                if included { options[index] = TagOption(tag: entry.tag, included: true) }
            } else {
                indices[entry.tag.id] = options.count
                options.append(TagOption(tag: entry.tag, included: included))
            }
        }
        return options
    }
    private struct TagMembership {
        let tag: Tag
        var projects: [String]
    }
    nonisolated static func parseProjects(_ data: Data) throws -> [Project] {
        guard data.count <= 8_000_000, let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let rows = object["projects"] as? [[String: Any]], rows.count <= 10_000 else { throw Failure.response }
        var seen = Set<String>()
        var projects: [Project] = []
        projects.reserveCapacity(rows.count)
        for row in rows {
            try Task.checkCancellation()
            guard let id = row["_id"] as? String, OverleafConnection.projectID("https://www.overleaf.com/project/" + id) != nil, let name = row["name"] as? String else { throw Failure.response }
            let key = id.lowercased()
            if seen.insert(key).inserted { projects.append(Project(id: key, name: name, tagsLoaded: false)) }
        }
        projects.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return projects
    }
    static func comments(_ project: OverleafConnection) async throws -> OverleafThreadArchive {
        let bytes = try await request("/project/" + project.projectID + "/threads", profile: project.profileID)
        return try OverleafThreadArchive.parse(bytes, project: project)
    }
}
