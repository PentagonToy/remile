import AppKit
import Darwin

/// A Chrome process and profile used only for Surf. DevTools traffic stays on private pipes.
actor SurfChromeSession {
    static let shared = SurfChromeSession()
    struct SignInRequired: Error {}
    private struct RateLimited: LocalizedError {
        var errorDescription: String? { "The publisher is limiting requests. Try again shortly." }
    }

    struct WebSession: Sendable {
        let page: URL
        let cookies: [ProxyCookie]
    }

    struct ProxyCookie: Sendable {
        let name: String
        let value: String
        let domain: String
        let path: String
        let secure: Bool
        let httpOnly: Bool
        let sameSite: String?
        let expires: Double

        init?(_ raw: [String: Any]) {
            guard raw["partitionKey"] == nil, raw["partitionKeyOpaque"] as? Bool != true,
                  let name = raw["name"] as? String, !name.isEmpty,
                  let value = raw["value"] as? String,
                  let domain = raw["domain"] as? String, let path = raw["path"] as? String, !path.isEmpty,
                  let secure = raw["secure"] as? Bool, let httpOnly = raw["httpOnly"] as? Bool,
                  let expires = raw["expires"] as? Double else { return nil }
            let host = domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            let suffix = "aalto-libproxy.idm.oclc.org"
            guard host == suffix || host.hasSuffix("." + suffix),
                  !name.contains(where: { "=;\r\n".contains($0) }),
                  !value.contains(where: { ";\r\n".contains($0) }),
                  !path.contains(where: { ";\r\n".contains($0) }) else { return nil }
            let sameSite = raw["sameSite"] as? String
            if let sameSite, !["Strict", "Lax", "None"].contains(sameSite) { return nil }
            guard sameSite != "None" || secure else { return nil }
            self.name = name; self.value = value; self.domain = domain; self.path = path
            self.secure = secure; self.httpOnly = httpOnly; self.sameSite = sameSite
            self.expires = expires
        }

        func httpCookie() -> HTTPCookie? {
            let host = domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard let origin = URL(string: "https://" + host + "/") else { return nil }
            var header = name + "=" + value + "; Path=" + path
            if domain.hasPrefix(".") { header += "; Domain=" + domain }
            if secure { header += "; Secure" }
            if httpOnly { header += "; HttpOnly" }
            if let sameSite, ["Strict", "Lax", "None"].contains(sameSite) { header += "; SameSite=" + sameSite }
            if expires > 0 {
                let format = DateFormatter()
                format.locale = Locale(identifier: "en_US_POSIX")
                format.timeZone = TimeZone(secondsFromGMT: 0)
                format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
                header += "; Expires=" + format.string(from: Date(timeIntervalSince1970: expires))
            }
            guard let cookie = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: origin).first,
                  cookie.isSecure == secure, cookie.isHTTPOnly == httpOnly else { return nil }
            if let sameSite, sameSite != "None", cookie.sameSitePolicy?.rawValue.lowercased() != sameSite.lowercased() { return nil }
            return cookie
        }
    }

    struct PDFNavigation {
        let article: URL
        let destination: URL
        let frameID: String
        private var receivedHTML = false
        private var redirects: Set<URL>
        private var htmlDocuments: Set<URL> = []
        private(set) var returnedToArticle = false

        init(article: URL, destination: URL, frameID: String) {
            self.article = article
            self.destination = destination
            self.frameID = frameID
            redirects = [Self.withoutFragment(destination)]
        }

        mutating func receiveRedirect(from: URL, to: URL, frameID: String, status: Int) {
            guard self.frameID == frameID, (300..<400).contains(status),
                  redirects.count < 12, ReferencePaperLookup.publicURL(from), ReferencePaperLookup.publicURL(to),
                  redirects.contains(Self.withoutFragment(from)) else { return }
            if Self.withoutFragment(to) == Self.withoutFragment(article),
               Self.withoutFragment(from) != Self.withoutFragment(article) {
                returnedToArticle = true
            }
            redirects.insert(Self.withoutFragment(to))
        }

        func permitsDownload(_ url: URL, frameID: String) -> Bool {
            self.frameID == frameID && ReferencePaperLookup.publicURL(url) && redirects.contains(Self.withoutFragment(url))
        }

        mutating func receiveScriptNavigation(from: URL, to: URL, frameID: String) {
            let source = Self.withoutFragment(from)
            guard self.frameID == frameID, redirects.count < 12,
                  htmlDocuments.contains(source), ReferencePaperLookup.publicURL(to),
                  from.scheme == to.scheme, from.host() == to.host(), from.port == to.port else { return }
            let target = Self.withoutFragment(to)
            if target == Self.withoutFragment(article), source != target { returnedToArticle = true }
            redirects.insert(target)
        }

        private static func withoutFragment(_ url: URL) -> URL {
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
            components.fragment = nil
            return components.url ?? url
        }

        mutating func receiveDocument(at url: URL, frameID: String, status: Int, mimeType: String) {
            guard self.frameID == frameID, (200..<300).contains(status),
                  mimeType == "text/html", Self.withoutFragment(article) != Self.withoutFragment(destination) else { return }
            let document = Self.withoutFragment(url)
            if redirects.contains(document) { htmlDocuments.insert(document) }
            if url == destination {
                receivedHTML = true
            } else if receivedHTML, Self.samePage(article, url) {
                returnedToArticle = true
            }
        }

        private static func samePage(_ lhs: URL, _ rhs: URL) -> Bool {
            lhs.scheme == rhs.scheme && lhs.host() == rhs.host() && lhs.port == rhs.port
                && lhs.path(percentEncoded: true) == rhs.path(percentEncoded: true)
        }
    }

    private var busy = false

    static func aaltoURL(for paper: ReferenceRecord) -> URL? {
        let doi = ReferenceDuplicates.normaliseDOI(paper.fields["doi"] ?? "")
        guard doi.hasPrefix("10."), doi.contains("/") else { return nil }
        var url = URLComponents(string: "https://doi-org.aalto-libproxy.idm.oclc.org")!
        url.path = "/" + doi
        return url.url
    }

    static func pdfCandidates(declared: [String], paths: [String], on page: URL, doi: String) -> [URL] {
        let matchingPaths = paths.filter {
            !doi.isEmpty && ($0.removingPercentEncoding ?? $0).localizedCaseInsensitiveContains(doi)
        }
        var seen = Set<URL>()
        return (declared + matchingPaths).compactMap { link in
            guard !link.isEmpty, link.utf8.count < 8192,
                  let resolved = URL(string: link, relativeTo: page)?.absoluteURL, resolved != page,
                  resolved.scheme == "https", resolved.user == nil, resolved.password == nil else { return nil }
            if resolved.host() == page.host() { return seen.insert(resolved).inserted ? resolved : nil }
            // Canonical PDF metadata can refer to the unproxied publisher host.
            guard let original = resolved.host(), let publisher = page.host(),
                  original.replacingOccurrences(of: ".", with: "-") + ".aalto-libproxy.idm.oclc.org" == publisher,
                  var components = URLComponents(url: resolved, resolvingAgainstBaseURL: true) else { return nil }
            components.host = publisher
            guard let rewritten = components.url else { return nil }
            return seen.insert(rewritten).inserted ? rewritten : nil
        }
    }

    private static func isAaltoPublisher(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, let host = url.host() else { return false }
        return host.hasSuffix(".aalto-libproxy.idm.oclc.org")
            && host != "login.aalto-libproxy.idm.oclc.org" && host != "doi-org.aalto-libproxy.idm.oclc.org"
    }

    func webSession(_ url: URL, allowSignIn: Bool) async throws -> WebSession {
        guard !busy else { throw ReferenceFailure("Finish the current Surf download first.") }
        guard url.host() == "doi-org.aalto-libproxy.idm.oclc.org", ReferencePaperLookup.publicURL(url) else {
            throw ReferenceFailure("This link couldn’t be opened through Aalto.")
        }
        try NetworkAccess.requireOnline()
        busy = true
        defer { busy = false }
        let pipe = try await openBrowser(interactive: true)
        defer { pipe.close() }
        let target = try pipe.command("Target.createTarget", ["url": "about:blank", "background": true])
        guard let targetID = target["targetId"] as? String else { throw pipe.unavailable }
        defer { _ = try? pipe.command("Target.closeTarget", ["targetId": targetID], timeout: .seconds(2)) }
        let attached = try pipe.command("Target.attachToTarget", ["targetId": targetID, "flatten": true])
        guard let session = attached["sessionId"] as? String else { throw pipe.unavailable }
        let window = try pipe.command("Browser.getWindowForTarget", ["targetId": targetID])
        guard let windowID = window["windowId"] as? Int else { throw pipe.unavailable }
        try pipe.setWindow(windowID, state: "minimized")
        try pipe.command("Network.enable", session: session)
        try pipe.navigate(url, session: session)
        var signingIn = false
        var deadline = ContinuousClock.now.advanced(by: .seconds(45))
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            try NetworkAccess.requireOnline()
            let info = try pipe.command("Target.getTargetInfo", ["targetId": targetID])
            let address = (info["targetInfo"] as? [String: Any])?["url"] as? String ?? ""
            if let page = URL(string: address), page.host() == "idp.aalto.fi", !signingIn {
                guard allowSignIn else { throw SignInRequired() }
                signingIn = true
                deadline = .now.advanced(by: .seconds(180))
                try pipe.setWindow(windowID, state: "normal")
                try pipe.command("Target.activateTarget", ["targetId": targetID])
                let pid = pipe.pid
                await MainActor.run { _ = NSRunningApplication(processIdentifier: pid)?.activate() }
            }
            if let page = URL(string: address), Self.isAaltoPublisher(page) {
                let result = try pipe.command("Network.getCookies", ["urls": [page.absoluteString, url.absoluteString]], session: session)
                let cookies = (result["cookies"] as? [[String: Any]] ?? []).compactMap(ProxyCookie.init)
                if !cookies.isEmpty {
                    if signingIn {
                        let pid = pipe.pid
                        let wasFrontmost = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
                        try pipe.setWindow(windowID, state: "minimized")
                        if wasFrontmost { await MainActor.run { NSApp?.activate() } }
                    }
                    return WebSession(page: page, cookies: cookies)
                }
            }
            try await Task.sleep(for: .milliseconds(350))
        }
        if signingIn { throw ReferenceFailure("Aalto sign-in took too long. Try again when you’re ready.") }
        throw ReferenceFailure("Surf couldn’t open this paper through Aalto.")
    }

    func acquire(_ url: URL, paper: ReferenceRecord, allowSignIn: Bool) async throws -> ReferencePDFResolver.Found {
        guard !busy else { throw ReferenceFailure("Finish the current Surf download first.") }
        guard url.host() == "doi-org.aalto-libproxy.idm.oclc.org",
              url.scheme == "https", url.user == nil, url.password == nil else {
            throw ReferenceFailure("This link couldn’t be opened through Aalto.")
        }
        try NetworkAccess.requireOnline()
        busy = true
        defer { busy = false }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("remile-surf-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temporary) }
        // Some publishers do not serve their normal article page in headless Chrome.
        // Keep a regular browser window hidden unless the user needs to sign in.
        let pipe = try await openBrowser(interactive: true)
        defer { pipe.close() }
        return try await acquire(url, paper: paper, allowSignIn: allowSignIn, using: pipe, temporary: temporary)
    }

    /// Reuse one Surf-only browser session, reporting each paper as it finishes.
    func acquireBatch(_ requests: [(id: UUID, paper: ReferenceRecord)], allowSignIn: Bool,
                      onResult: @Sendable (UUID, Result<ReferencePDFResolver.Found, Error>) async -> Void) async throws {
        guard !requests.isEmpty else { return }
        guard !busy else { throw ReferenceFailure("Finish the current Surf download first.") }
        try NetworkAccess.requireOnline()
        busy = true
        defer { busy = false }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("remile-surf-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temporary) }
        let pipe = try await openBrowser(interactive: true)
        defer { pipe.close() }
        // Keep one target alive between papers so Chrome retains its Surf session.
        let keeper = try pipe.command("Target.createTarget", ["url": "about:blank", "background": true])
        guard let keeperID = keeper["targetId"] as? String else { throw pipe.unavailable }
        defer { _ = try? pipe.command("Target.closeTarget", ["targetId": keeperID], timeout: .seconds(2)) }
        let window = try pipe.command("Browser.getWindowForTarget", ["targetId": keeperID])
        guard let windowID = window["windowId"] as? Int else { throw pipe.unavailable }
        try pipe.setWindow(windowID, state: "minimized")
        var processed: Set<UUID> = []
        for request in requests where processed.insert(request.id).inserted {
            try Task.checkCancellation()
            try NetworkAccess.requireOnline()
            guard let url = Self.aaltoURL(for: request.paper) else {
                await onResult(request.id, .failure(ReferenceFailure("This paper has no DOI for Aalto access.")))
                continue
            }
            do {
                let found = try await acquire(url, paper: request.paper, allowSignIn: allowSignIn,
                                              using: pipe, temporary: temporary)
                await onResult(request.id, .success(found))
            } catch is CancellationError {
                throw CancellationError()
            } catch is SignInRequired {
                throw SignInRequired()
            } catch let error as RateLimited {
                await onResult(request.id, .failure(error))
                throw error
            } catch {
                try NetworkAccess.requireOnline()
                guard pipe.isRunning else { throw error }
                await onResult(request.id, .failure(error))
            }
        }
    }

    private func acquire(_ url: URL, paper: ReferenceRecord, allowSignIn: Bool,
                         using pipe: SurfChromePipe, temporary: URL) async throws -> ReferencePDFResolver.Found {
        let target = try pipe.command("Target.createTarget", ["url": "about:blank", "background": true])
        guard let targetID = target["targetId"] as? String else { throw pipe.unavailable }
        defer { _ = try? pipe.command("Target.closeTarget", ["targetId": targetID], timeout: .seconds(2)) }
        let attached = try pipe.command("Target.attachToTarget", ["targetId": targetID, "flatten": true])
        guard let session = attached["sessionId"] as? String else { throw pipe.unavailable }
        let window = try pipe.command("Browser.getWindowForTarget", ["targetId": targetID])
        guard let id = window["windowId"] as? Int else { throw pipe.unavailable }
        try pipe.setWindow(id, state: "minimized")
        let windowID: Int? = allowSignIn ? id : nil
        try pipe.command("Network.enable", session: session)
        try pipe.command("Browser.setDownloadBehavior",
                         ["behavior": "allowAndName", "downloadPath": temporary.path, "eventsEnabled": true])
        pipe.resetNavigation()
        let navigation = try pipe.navigate(url, session: session)
        guard let frameID = navigation["frameId"] as? String else { throw pipe.unavailable }

        var signingIn = false
        let doi = ReferenceDuplicates.normaliseDOI(paper.fields["doi"] ?? "")
        var lastLanding: URL?
        var attempted = Set<URL>()
        var rejectedPDF = false
        var alternativeDeadline: ContinuousClock.Instant?
        var download: (id: String, source: URL)?
        var deadline = ContinuousClock.now.advanced(by: .seconds(45))
        retrieve: while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            try NetworkAccess.requireOnline()
            let info = try pipe.command("Target.getTargetInfo", ["targetId": targetID])
            let address = (info["targetInfo"] as? [String: Any])?["url"] as? String ?? ""
            let page = URL(string: address)
            let host = page?.host()
            if host == "idp.aalto.fi", !signingIn {
                guard let windowID else { throw SignInRequired() }
                signingIn = true
                deadline = .now.advanced(by: .seconds(180))
                try pipe.setWindow(windowID, state: "normal")
                try pipe.command("Target.activateTarget", ["targetId": targetID])
                let pid = pipe.pid
                await MainActor.run { _ = NSRunningApplication(processIdentifier: pid)?.activate() }
            }
            if let page, Self.isAaltoPublisher(page) {
                if signingIn, let windowID {
                    let pid = pipe.pid
                    let wasFrontmost = await MainActor.run {
                        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                    }
                    try pipe.setWindow(windowID, state: "minimized")
                    if wasFrontmost { await MainActor.run { NSApp?.activate() } }
                    signingIn = false
                    deadline = .now.advanced(by: .seconds(45))
                }
            }

            if let page, let status = pipe.takeRejection(for: page, frameID: frameID) {
                if status == 401 || status == 403 {
                    throw ReferenceFailure("The publisher couldn’t confirm access through the library.")
                }
                if status == 429 {
                    throw RateLimited()
                }
                throw ReferenceFailure("The publisher page is unavailable. You can check other sources in the library catalogue.")
            }

            for event in pipe.takeEvents() {
                let payload = event["params"] as? [String: Any] ?? [:]
                if event["method"] as? String == "Browser.downloadWillBegin",
                   payload["frameId"] as? String == frameID,
                   let id = payload["guid"] as? String, UUID(uuidString: id) != nil,
                   let raw = payload["url"] as? String, let source = URL(string: raw),
                   pipe.pdfNavigation?.permitsDownload(source, frameID: frameID) == true {
                    download = (id, source)
                } else if event["method"] as? String == "Browser.downloadProgress", let active = download,
                          payload["guid"] as? String == active.id {
                    if payload["state"] as? String == "canceled" {
                        throw ReferenceFailure("Chrome couldn’t complete the PDF download.")
                    }
                    if let size = payload["receivedBytes"] as? Int, size > ReferencePaperLookup.pdfLimit {
                        throw ReferenceFailure("This PDF is too large to open in Surf.")
                    }
                    if payload["state"] as? String == "completed" {
                        let file = temporary.appendingPathComponent(active.id)
                        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                        guard size <= ReferencePaperLookup.pdfLimit else {
                            throw ReferenceFailure("This PDF is too large to open in Surf.")
                        }
                        let data = try Data(contentsOf: file)
                        if try ReferencePDFResolver.validate(data, for: paper) {
                            return .init(data: data, source: active.source, version: "Aalto")
                        }
                        rejectedPDF = true
                        attempted.insert(active.source)
                        download = nil
                        try? FileManager.default.removeItem(at: file)
                        if let lastLanding {
                            try pipe.navigate(lastLanding, session: session)
                        }
                        try await Task.sleep(for: .milliseconds(350))
                        continue retrieve
                    }
                }
            }

            if download == nil, pipe.pdfNavigation?.returnedToArticle == true {
                pipe.pdfNavigation = nil
                alternativeDeadline = .now.advanced(by: .seconds(5))
            }
            if download == nil, attempted.count < 4, let page, Self.isAaltoPublisher(page),
               (alternativeDeadline == nil || (lastLanding?.host() == page.host()
                   && lastLanding?.path(percentEncoded: true) == page.path(percentEncoded: true))),
               let pdfURL = try pipe.pdfLinks(on: page, doi: doi, session: session).first(where: { !attempted.contains($0) }) {
                if lastLanding == nil || !attempted.contains(page) { lastLanding = page }
                attempted.insert(pdfURL)
                alternativeDeadline = nil
                pipe.pdfNavigation = .init(article: page, destination: pdfURL, frameID: frameID)
                try pipe.navigate(pdfURL, session: session)
            } else if let alternativeDeadline, ContinuousClock.now >= alternativeDeadline {
                throw ReferenceFailure("Surf couldn’t open this PDF through Aalto. Open the article in your browser and import the PDF.")
            }
            try await Task.sleep(for: .milliseconds(350))
        }

        if signingIn { throw ReferenceFailure("Aalto sign-in took too long. Try again when you’re ready.") }
        if rejectedPDF { throw ReferenceFailure("Surf couldn’t verify that the downloaded PDF was the selected paper.") }
        throw ReferenceFailure("Surf couldn’t find a PDF through Aalto for this paper.")
    }

    private func openBrowser(interactive: Bool) async throws -> SurfChromePipe {
        guard let executable = await SurfChromeSetup.chromeExecutable() else {
            throw ReferenceFailure("Install Google Chrome to use Surf.")
        }
        let profile = StoragePaths.support.appendingPathComponent("Surf Chrome")
        let settings = profile.appendingPathComponent("Default/Preferences")
        if !FileManager.default.fileExists(atPath: settings.path) {
            try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try Data(#"{"plugins":{"always_open_pdf_externally":true}}"#.utf8).write(to: settings, options: .withoutOverwriting)
        }
        return try SurfChromePipe(executable: executable, profile: profile, interactive: interactive)
    }
}

private final class SurfChromePipe {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var networkWatch: UUID?
    private var id = 0
    private var received = Data()
    var events: [[String: Any]] = []
    var pdfNavigation: SurfChromeSession.PDFNavigation?
    private var rejections: [String: (url: URL, status: Int)] = [:]

    var pid: pid_t { process.processIdentifier }
    var isRunning: Bool { process.isRunning }
    var unavailable: ReferenceFailure { ReferenceFailure("Surf couldn’t communicate with Chrome. Try again.") }

    init(executable: URL, profile: URL, interactive: Bool) throws {
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Chrome reads DevTools commands on descriptor 3 and writes replies on descriptor 4.
        var arguments = ["-c", #"exec "$@" 3<&0 4>&1"#, "surf-chrome", executable.path,
                         "--remote-debugging-pipe", "--user-data-dir=" + profile.path,
                         "--no-first-run", "--no-default-browser-check", "--no-startup-window",
                         "--restore-last-session"]
        if !interactive { arguments.append("--headless") }
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        networkWatch = try NetworkAccess.gate.start(process)
    }

    func close() {
        guard process.isRunning else { return }
        _ = try? command("Browser.close", timeout: .seconds(2))
        // A closed DevTools pipe can precede process exit while Chrome flushes the profile.
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while process.isRunning && ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.025)
        }
    }

    deinit {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        if let networkWatch { NetworkAccess.gate.release(networkWatch) }
    }

    @discardableResult
    func command(_ method: String, _ params: [String: Any] = [:], session: String? = nil,
                 timeout: Duration = .seconds(10)) throws -> [String: Any] {
        id += 1
        var request: [String: Any] = ["id": id, "method": method, "params": params]
        if let session { request["sessionId"] = session }
        var bytes = try JSONSerialization.data(withJSONObject: request)
        bytes.append(0)
        try input.fileHandleForWriting.write(contentsOf: bytes)
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if let end = received.firstIndex(of: 0) {
                let body = received.prefix(upTo: end)
                received.removeSubrange(...end)
                guard let response = try JSONSerialization.jsonObject(with: Data(body)) as? [String: Any] else { continue }
                if response["id"] as? Int == id {
                    guard response["error"] == nil else { throw unavailable }
                    return response["result"] as? [String: Any] ?? [:]
                }
                if let method = response["method"] as? String, method.hasPrefix("Browser.download") {
                    events.append(response)
                } else if response["method"] as? String == "Network.requestWillBeSent",
                          let payload = response["params"] as? [String: Any], payload["type"] as? String == "Document",
                          let frameID = payload["frameId"] as? String,
                          let request = payload["request"] as? [String: Any],
                          let to = (request["url"] as? String).flatMap(URL.init(string:)) {
                    if let previous = payload["redirectResponse"] as? [String: Any],
                       let status = previous["status"] as? Int,
                       let from = (previous["url"] as? String).flatMap(URL.init(string:)) {
                        pdfNavigation?.receiveRedirect(from: from, to: to, frameID: frameID, status: status)
                    } else if let initiator = payload["initiator"] as? [String: Any],
                              initiator["type"] as? String == "script",
                              let stack = initiator["stack"] as? [String: Any],
                              let frames = stack["callFrames"] as? [[String: Any]],
                              let from = (frames.first?["url"] as? String).flatMap(URL.init(string:)) {
                        pdfNavigation?.receiveScriptNavigation(from: from, to: to, frameID: frameID)
                    }
                } else if response["method"] as? String == "Network.responseReceived",
                          let payload = response["params"] as? [String: Any], payload["type"] as? String == "Document",
                          let frameID = payload["frameId"] as? String,
                          let document = payload["response"] as? [String: Any],
                          let status = document["status"] as? Int,
                          let address = document["url"] as? String, let url = URL(string: address) {
                    rejections[frameID] = status >= 400 ? (url, status) : nil
                    if let mimeType = document["mimeType"] as? String {
                        pdfNavigation?.receiveDocument(at: url, frameID: frameID, status: status, mimeType: mimeType)
                    }
                }
                continue
            }
            var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let status = poll(&descriptor, 1, 350)
            if status < 0 && errno == EINTR { continue }
            guard status >= 0 else { throw unavailable }
            if status > 0 {
                var next = [UInt8](repeating: 0, count: 16_384)
                let count = next.withUnsafeMutableBytes { Darwin.read(descriptor.fd, $0.baseAddress, $0.count) }
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw unavailable }
                received.append(contentsOf: next.prefix(count))
                guard received.count <= 1_048_576 else { throw unavailable }
            }
            guard !Task.isCancelled else { throw CancellationError() }
        }
        throw unavailable
    }

    @discardableResult
    func navigate(_ url: URL, session: String) throws -> [String: Any] {
        let result = try command("Page.navigate", ["url": url.absoluteString], session: session)
        if let error = result["errorText"] as? String, error != "net::ERR_ABORTED", result["isDownload"] as? Bool != true {
            throw ReferenceFailure("Chrome couldn’t open the publisher page. You can check access in the library catalogue.")
        }
        return result
    }

    func takeRejection(for page: URL, frameID: String) -> Int? {
        guard let rejection = rejections[frameID],
              var address = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return nil }
        address.fragment = nil
        guard address.url == rejection.url else { return nil }
        rejections.removeValue(forKey: frameID)
        return rejection.status
    }

    func setWindow(_ windowID: Int, state: String) throws {
        try command("Browser.setWindowBounds", ["windowId": windowID, "bounds": ["windowState": state]])
    }

    func takeEvents() -> [[String: Any]] {
        defer { events.removeAll() }
        return events
    }

    func resetNavigation() {
        events.removeAll()
        rejections.removeAll()
        pdfNavigation = nil
    }

    func pdfLinks(on page: URL, doi: String, session: String) throws -> [URL] {
        let expression = #"""
        (() => {
          if (document.readyState === "loading") return [];
          const metadata = [...document.querySelectorAll('meta[name="citation_pdf_url"], meta[name="eprints.document_url"]')]
            .map(element => element.content);
          const alternates = [...document.querySelectorAll('link[type="application/pdf"], embed[type="application/pdf"]')]
            .map(element => element.href || element.src);
          const pdfLabel = /^(?:(?:download|view|read|open)\s+(?:the\s+)?(?:full[- ]text\s+)?pdf|pdf(?:\s*\([^)]*\))?)$/i;
          const fullText = [...document.querySelectorAll('a[href], iframe[src]')]
            .map(node => ({
              url: node.href || node.src,
              label: (node.getAttribute('aria-label') || node.title || node.textContent || "").trim()
                .replace(/[.\s]+opens in a new (?:window|tab)\.?$/i, '')
            }))
            .filter(item => item.url && item.url.length < 8192);
          const pii = location.pathname.match(/\/science\/article\/pii\/([^/]+)/i)?.[1];
          const embedded = [];
          const details = window.__PRELOADED_STATE__?.article?.pdfDownload?.urlMetadata;
          const parameters = details?.queryParams;
          if (pii && /^[a-z0-9]+$/i.test(pii) && typeof details?.pii === 'string' &&
              details.pii.toLowerCase() === pii.toLowerCase() &&
              details.path === 'science/article/pii' && details.pdfExtension === '/pdfft' &&
              typeof parameters?.md5 === 'string' && parameters.md5.length > 0 && parameters.md5.length < 2048 &&
              typeof parameters?.pid === 'string' && parameters.pid.length > 0 && parameters.pid.length < 2048) {
            const query = new URLSearchParams({ md5: parameters.md5, pid: parameters.pid });
            embedded.push('/science/article/pii/' + pii + '/pdfft?' + query);
          }
          const links = fullText.filter(item => pdfLabel.test(item.label) && (!pii ||
            new URL(item.url, location.href).pathname.toLowerCase().includes('/science/article/pii/' + pii.toLowerCase() + '/')))
            .map(item => item.url);
          const paths = fullText.filter(item => /(?:[/.]pdf[a-z]*(?:[/?#]|$)|\.pdf$)/i.test(item.url))
            .map(item => item.url);
          return { declared: [...new Set([...metadata, ...alternates, ...links, ...embedded])].slice(0, 10),
                   paths: [...new Set(paths)].slice(0, 20) };
        })()
        """#
        let evaluation = try command("Runtime.evaluate", ["expression": expression, "returnByValue": true], session: session)
        guard let result = evaluation["result"] as? [String: Any],
              let candidates = result["value"] as? [String: [String]] else { return [] }
        return SurfChromeSession.pdfCandidates(declared: candidates["declared"] ?? [],
                                               paths: candidates["paths"] ?? [], on: page, doi: doi)
    }
}
