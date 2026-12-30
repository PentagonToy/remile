import Foundation
import WebKit

/// Issues supported writes from the authenticated Overleaf dashboard.
@MainActor final class OverleafReviewWrite: NSObject, WKNavigationDelegate {
    private let web: WKWebView
    private let project: String?
    private var ready: CheckedContinuation<Void, Error>?
    private var timer: Task<Void, Never>?
    private var loaded = false
    convenience init(_ connection: OverleafConnection) {
        self.init(profile: connection.profileID, project: connection.projectID)
    }
    private init(profile: UUID, project: String?) {
        self.project = project
        let config = WKWebViewConfiguration(); config.websiteDataStore = OverleafWebIdentity.dataStore(profile)
        config.preferences.inactiveSchedulingPolicy = .none
        web = WKWebView(frame: .zero, configuration: config)
        super.init(); web.navigationDelegate = self
    }
    func open() async throws {
        if let project {
            try OverleafReviewAccess.requireEnabled()
            guard Self.id(project) else { throw OverleafSourceFiles.Failure.invalid }
        }
        try NetworkAccess.requireOnline(); try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                ready = continuation
                timer = Task { [weak self] in do { try await Task.sleep(for: .seconds(20)); self?.finish(OverleafGit.Failure("Overleaf did not confirm the request. Try again.")) } catch { } }
                web.load(URLRequest(url: URL(string: "https://www.overleaf.com/project")!))
            }
        } onCancel: { Task { @MainActor [weak self] in self?.close() } }
    }
    func close() { finish(CancellationError()); web.stopLoading(); web.navigationDelegate = nil; web.loadHTMLString("", baseURL: nil); loaded = false }
    private func finish(_ error: Error? = nil) {
        timer?.cancel(); timer = nil
        guard let ready else { return }; self.ready = nil
        if let error { ready.resume(throwing: error) } else { loaded = true; ready.resume() }
    }
    @discardableResult
    private func request(path: String, method: String, body: [String: Any] = [:], resultID: String? = nil) async throws -> String? {
        if project != nil { try OverleafReviewAccess.requireEnabled() }
        try NetworkAccess.requireOnline(); try Task.checkCancellation()
        guard loaded, dashboard(web.url) else { throw OverleafWebClient.Failure.signIn }
        let lease = try NetworkAccess.gate.watch { [weak self] in Task { @MainActor in self?.close() } }
        defer { NetworkAccess.gate.release(lease) }
        let value = try await web.callAsyncJavaScript(
            Self.script, arguments: ["path": path, "method": method, "payload": body, "resultID": resultID as Any? ?? NSNull()], in: nil, contentWorld: .page
        )
        try NetworkAccess.requireOnline(); try Task.checkCancellation()
        guard let result = value as? [String: Any], let status = result["status"] as? Int else { throw OverleafSourceFiles.Failure.uncertain }
        if status == 401 { throw OverleafWebClient.Failure.signIn }
        if status == 403 { throw OverleafWebClient.Failure.permission }
        if status == 429 { throw OverleafWebClient.Failure.rateLimited }
        guard (200...299).contains(status) else {
            if resultID == "project_id" { throw OverleafGit.Failure("Overleaf did not confirm the copy. Refresh the project list before trying again.") }
            if project == nil { throw OverleafGit.Failure("Overleaf did not confirm the change. Try again.") }
            throw OverleafSourceFiles.Failure.uncertain
        }
        return result["projectID"] as? String
    }
    func acceptChange(document: String, change: String) async throws {
        guard let project, Self.id(document), !change.isEmpty, change.utf8.count <= 256, !change.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw OverleafSourceFiles.Failure.invalid }
        try await request(path: "/project/" + project + "/doc/" + document + "/changes/accept", method: "POST", body: ["change_ids": [change]])
    }

    func postReply(thread: String, text: String) async throws {
        guard let project else { throw OverleafSourceFiles.Failure.invalid }
        let path = try Self.replyPath(project: project, thread: thread)
        try await request(path: path, method: "POST", body: ["content": text])
    }

    nonisolated static func replyPath(project: String, thread: String) throws -> String {
        guard id(project), (1...128).contains(thread.utf8.count),
              thread.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) == thread.startIndex..<thread.endIndex else {
            throw OverleafSourceFiles.Failure.invalid
        }
        return "/project/" + project + "/thread/" + thread + "/messages"
    }

    enum TagChange {
        case rename(String)
        case color(name: String, value: OverleafTagMark.PaletteColor)
        case membership(projectID: String, included: Bool)

        func route(tagID: String) throws -> (path: String, method: String) {
            guard OverleafReviewWrite.id(tagID) else { throw OverleafGit.Failure("Invalid Overleaf tag.") }
            let base = "/tag/" + tagID
            switch self {
            case .rename(let name):
                guard OverleafReviewWrite.validTagName(name) else { throw OverleafGit.Failure("Invalid tag name.") }
                return (base + "/rename", "POST")
            case .color(let name, _):
                guard OverleafReviewWrite.validTagName(name) else { throw OverleafGit.Failure("Invalid tag name.") }
                return (base + "/edit", "POST")
            case .membership(let projectID, let included):
                guard OverleafReviewWrite.id(projectID) else { throw OverleafGit.Failure("Invalid Overleaf project.") }
                return (base + "/project/" + projectID, included ? "POST" : "DELETE")
            }
        }
    }

    nonisolated static func validTagName(_ name: String) -> Bool {
        name.utf16.count <= 50 && OverleafProjectRename.validName(name)
    }

    static func createTag(profile: UUID, name: String, color: OverleafTagMark.PaletteColor) async throws {
        guard validTagName(name) else { throw OverleafGit.Failure("Invalid tag name.") }
        try await withDashboard(profile) { writer in
            let result = try await writer.request(path: "/tag", method: "POST",
                body: ["name": name, "color": color.rawValue], resultID: "_id")
            guard let result, id(result) else { throw OverleafWebClient.Failure.response }
        }
    }

    static func recolorTag(_ tagID: String, profile: UUID, color: OverleafTagMark.PaletteColor) async throws {
        guard id(tagID), let tag = try await OverleafWebClient.tag(tagID, profile: profile) else {
            throw OverleafGit.Failure("This tag is no longer available.")
        }
        try await updateTag(tagID, profile: profile, change: .color(name: tag.name, value: color))
    }

    static func updateTag(_ tagID: String, profile: UUID, change: TagChange) async throws {
        try await withDashboard(profile) { writer in
            try await writer.writeTag(tagID, change: change)
        }
    }

    static func transferTags(projectIDs: [String], profile: UUID, destination: String, removing source: String?,
                             progress: (Int) -> Void) async throws {
        try await withDashboard(profile) { writer in
            try await applyTagTransfers(projectIDs: projectIDs, destination: destination, removing: source, progress: progress) { tagID, change in
                try await writer.writeTag(tagID, change: change)
            }
        }
    }

    static func applyTagTransfers(
        projectIDs: [String], destination: String, removing source: String?, progress: (Int) -> Void,
        write: (String, TagChange) async throws -> Void
    ) async throws {
        guard projectIDs.allSatisfy(id) else { throw OverleafGit.Failure("Invalid Overleaf project.") }
        for (index, projectID) in projectIDs.enumerated() {
            try await applyTagTransfer(projectID: projectID, destination: destination, removing: source, write: write)
            progress(index + 1)
        }
    }

    static func applyTagTransfer(
        projectID: String, destination: String, removing source: String?,
        write: (String, TagChange) async throws -> Void
    ) async throws {
        let add = TagChange.membership(projectID: projectID, included: true)
        let remove = TagChange.membership(projectID: projectID, included: false)
        _ = try add.route(tagID: destination)
        if let source { _ = try remove.route(tagID: source) }
        guard source != destination else { return }
        try await write(destination, add)
        if let source {
            do { try await write(source, remove) }
            catch { throw OverleafGit.Failure("The destination tag was added. Overleaf did not confirm removal of the original tag. " + error.localizedDescription) }
        }
    }

    static func writeAttachment(_ connection: OverleafConnection, entity: String, folder: String,
                                name: String, bytes: Data?) async throws {
        guard OverleafLiveSyncPreference.enabled, id(connection.projectID), id(entity), id(folder),
              OverleafSourceFiles.validPath(name), !name.contains("/") else { throw OverleafSourceFiles.Failure.invalid }
        let base = "/project/" + connection.projectID
        try await withDashboard(connection.profileID) { writer in
            if let bytes {
                guard bytes.count <= OverleafSourceFiles.fileLimit else { throw OverleafSourceFiles.Failure.invalid }
                let uploaded = try await writer.request(path: base + "/upload?folder_id=" + folder,
                    method: "POST", body: ["fileBase64": bytes.base64EncodedString(), "name": name, "targetFolderId": folder],
                    resultID: "entity_id")
                guard let uploaded, id(uploaded) else { throw OverleafSourceFiles.Failure.uncertain }
            } else {
                try await writer.request(path: base + "/file/" + entity, method: "DELETE")
            }
        }
    }

    nonisolated static func projectTrashRoute(_ projectID: String, trashed: Bool) throws -> (path: String, method: String) {
        guard id(projectID) else { throw OverleafGit.Failure("Invalid Overleaf project.") }
        return ("/project/" + projectID + "/trash", trashed ? "POST" : "DELETE")
    }

    static func setProjectTrashed(_ projectID: String, profile: UUID, trashed: Bool) async throws {
        let route = try projectTrashRoute(projectID, trashed: trashed)
        try await withDashboard(profile) { writer in
            _ = try await writer.request(path: route.path, method: route.method)
        }
    }

    static func renameProject(_ projectID: String, profile: UUID, name: String) async throws {
        let path = try OverleafProjectRename.path(projectID: projectID, name: name)
        do {
            try await withDashboard(profile) { writer in
                try await writer.request(path: path, method: "POST", body: ["newProjectName": name])
            }
        } catch OverleafWebClient.Failure.signIn {
            throw OverleafProjectRename.Failure.signIn
        } catch OverleafWebClient.Failure.permission {
            throw OverleafProjectRename.Failure.permission
        }
    }

    static func duplicateProject(_ projectID: String, profile: UUID, name: String, tags: [String]) async throws -> String {
        let path = try duplicatePath(projectID: projectID, name: name, tags: tags)
        return try await withDashboard(profile) { writer in
            let result = try await writer.request(path: path, method: "POST",
                body: ["projectName": name, "tags": tags.map { ["id": $0] }], resultID: "project_id")
            guard let result, Self.id(result), result != projectID else {
                throw OverleafGit.Failure("Overleaf did not return a new project. Refresh the project list before trying again.")
            }
            return result
        }
    }

    static func duplicatePath(projectID: String, name: String, tags: [String]) throws -> String {
        guard id(projectID), OverleafProjectRename.validName(name), tags.allSatisfy(id) else {
            throw OverleafGit.Failure("Invalid Overleaf project, name, or tag.")
        }
        return "/Project/" + projectID + "/clone"
    }

    private func writeTag(_ tagID: String, change: TagChange) async throws {
        let route = try change.route(tagID: tagID)
        var body: [String: Any] = [:]
        switch change {
        case .rename(let name): body["name"] = name
        case .color(let name, let value): body = ["name": name, "color": value.rawValue]
        case .membership: break
        }
        try await request(path: route.path, method: route.method, body: body)
    }

    private static func withDashboard<T>(_ profile: UUID, action: (OverleafReviewWrite) async throws -> T) async throws -> T {
        try NetworkAccess.requireOnline()
        do { try await OverleafWebIdentity.restore(profile) }
        catch OverleafWebClient.Failure.sessionLocked {} // The current WebKit session may still be valid.
        let writer = OverleafReviewWrite(profile: profile, project: nil)
        defer { writer.close() }
        try await writer.open()
        return try await action(writer)
    }

    private nonisolated static func id(_ value: String) -> Bool { value.utf8.count == 24 && value.range(of: "^[a-f0-9]{24}$", options: .regularExpression) != nil }
    static let script = """
    const csrf = document.querySelector('meta[name="ol-csrfToken"]')?.content;
    if (!csrf) return {status: 401};
    const headers = {'X-Csrf-Token': csrf, 'Accept': 'application/json'};
    let body;
    if (resultID === 'entity_id') {
        const binary = atob(payload.fileBase64);
        const bytes = Uint8Array.from(binary, byte => byte.charCodeAt(0));
        body = new FormData();
        body.append('name', payload.name);
        body.append('targetFolderId', payload.targetFolderId);
        body.append('qqfile', new Blob([bytes]), payload.name);
    } else if (method !== 'DELETE') {
        headers['Content-Type'] = 'application/json';
        body = JSON.stringify(payload);
    }
    const response = await fetch(path, {
        method, credentials: 'same-origin', redirect: 'error', signal: AbortSignal.timeout(resultID === 'project_id' || resultID === 'entity_id' ? 300000 : 30000),
        headers, body
    });
    if (resultID && response.ok) {
        const result = await response.json();
        return {status: result.redir ? 401 : result.success === false ? 422 : response.status, projectID: result[resultID] ?? null};
    }
    return {status: response.status};
    """
    private func dashboard(_ url: URL?) -> Bool { url?.scheme == "https" && url?.host == "www.overleaf.com" && ["/project", "/project/"].contains(url?.path ?? "") && url?.port == nil }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard !NetworkAccess.offline, dashboard(action.request.url) else { decisionHandler(.cancel); finish(OverleafWebClient.Failure.signIn); return }; decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { guard dashboard(web.url) else { finish(OverleafWebClient.Failure.signIn); return }; finish() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(error) }
}
