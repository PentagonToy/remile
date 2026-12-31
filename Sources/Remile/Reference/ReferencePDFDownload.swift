import Foundation

/// Writes bounded response chunks to a temporary file without per-byte async iteration.
final class ReferencePDFDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let allowedHosts: Set<String>?
    private let busyHosts: Set<String>
    private let sensitiveHeaders: Set<String>
    private let file: URL
    private let handle: FileHandle
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ReferencePDFResolver.Resource, Error>?
    private var cancelled = false
    private var redirects = 0
    private var failure: Error?
    private var responseURL: URL?
    private var html = false
    private var limit = 0
    private var count = 0
    private var head = Data()
    private var signature = Data()
    private var earlyFinish = false
    private(set) var session: URLSession!
    private var task: URLSessionDataTask!

    init(request: URLRequest, configuration: URLSessionConfiguration, file: URL,
         allowedHosts: Set<String>?, sensitiveHeaders: Set<String> = [], busyHosts: Set<String> = []) throws {
        self.allowedHosts = allowedHosts
        self.busyHosts = busyHosts
        self.sensitiveHeaders = sensitiveHeaders
        self.file = file
        self.handle = try FileHandle(forWritingTo: file)
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        task = session.dataTask(with: request)
    }

    func run(discoveryDeadline: Date? = nil) async throws -> ReferencePDFResolver.Resource {
        // Inspect progress on the serial delegate queue, alongside response and data callbacks.
        let timeout = discoveryDeadline.map { deadline in
            Task { [weak self] in
                try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                self?.session.delegateQueue.addOperation { [weak self] in
                    guard let self, failure == nil, !earlyFinish, html || count < 256 * 1024 else { return }
                    failure = URLError(.timedOut)
                    task.cancel()
                }
            }
        }
        defer { timeout?.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if cancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else {
                    self.continuation = continuation
                    task.resume()
                    lock.unlock()
                }
            }
        } onCancel: { cancel() }
    }

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
        task.cancel()
        session.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        let allowed = request.url.map { url in
            ReferencePaperLookup.publicURL(url) && !ReferencePublisherSource.requiresManualPDFDownload(url)
                && !busyHosts.contains(url.host() ?? "")
                && (allowedHosts.map { hosts in url.host().map(hosts.contains) ?? false } ?? true)
                && ((request.httpMethod?.uppercased() != "POST" && request.httpBody == nil && request.httpBodyStream == nil)
                    || url.host() == task.originalRequest?.url?.host())
        } == true
        guard redirects <= 8 && allowed else { completionHandler(nil); return }
        var redirected = request
        if let source = task.originalRequest?.url, let target = request.url {
            if source.host() == "content.openalex.org" {
                guard Self.allowsContentRedirect(from: source, to: target) else { completionHandler(nil); return }
                redirected.setValue(nil, forHTTPHeaderField: "Referer")
            }
            redirected.url = Self.archiveReplayURL(from: source, to: target)
        }
        if request.url?.host() != task.originalRequest?.url?.host() {
            for name in sensitiveHeaders { redirected.setValue(nil, forHTTPHeaderField: name) }
        }
        completionHandler(redirected)
    }

    static func allowsContentRedirect(from source: URL, to target: URL) -> Bool {
        guard let key = URLComponents(url: source, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "api_key" })?.value, !key.isEmpty else { return true }
        guard let decoded = target.absoluteString.removingPercentEncoding else { return false }
        return !decoded.contains(key) && !decoded.lowercased().contains("api_key=")
    }

    static func archiveReplayURL(from source: URL, to target: URL) -> URL {
        guard source.host() == "scholar.archive.org", source.path() == "/api/fatcat/v2/release/lookup/fulltext",
              target.host() == "web.archive.org",
              let capture = target.absoluteString.range(of: #"^https://web\.archive\.org/web/[0-9]{14}(?=/)"#,
                                                          options: .regularExpression) else { return target }
        var replay = target.absoluteString
        replay.insert(contentsOf: "id_", at: capture.upperBound)
        return URL(string: replay) ?? target
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if [401, 403].contains(http.statusCode) {
                let signed = (http.url ?? dataTask.originalRequest?.url).flatMap {
                    URLComponents(url: $0, resolvingAgainstBaseURL: false)
                }?.queryItems?.contains {
                    $0.name.caseInsensitiveCompare("X-Amz-Signature") == .orderedSame
                } == true
                if signed { throw ReferenceFailure("The signed PDF link was refused or expired. Copy a fresh link from the article page.") }
                throw ReferencePDFTransfer.BrowserRequired()
            }
            if http.statusCode == 429 || (500..<600).contains(http.statusCode) {
                throw ReferencePDFTransfer.Busy(host: response.url?.host ?? "", statusCode: http.statusCode,
                                               hasRetryAfter: http.value(forHTTPHeaderField: "Retry-After") != nil)
            }
            if (300..<400).contains(http.statusCode), let allowedHosts {
                if let location = http.value(forHTTPHeaderField: "Location"),
                   let target = URL(string: location, relativeTo: http.url)?.absoluteURL,
                   ReferencePaperLookup.publicURL(target), let host = target.host(), !allowedHosts.contains(host) {
                    throw ReferenceFailure("The PDF source redirected to an unapproved domain: \(host).")
                }
                throw ReferenceFailure("The PDF source redirected outside the allowed domains.")
            }
            guard http.statusCode == 200 else { throw ReferenceFailure("No accessible PDF found. You can add a local PDF.") }
            let mime = response.mimeType?.lowercased() ?? ""
            html = ["text/html", "application/xhtml+xml"].contains(mime)
            guard html || ["application/pdf", "application/octet-stream", "binary/octet-stream"].contains(mime) else {
                throw ReferenceFailure("The source did not return a PDF.")
            }
            limit = html ? 192_000 : ReferencePaperLookup.pdfLimit
            guard html || response.expectedContentLength <= Int64(limit) else { throw ReferenceFailure("Choose a PDF smaller than 50 MB.") }
            responseURL = response.url ?? dataTask.originalRequest?.url
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard failure == nil, !earlyFinish else { return }
        let remaining = max(0, limit - count)
        if chunk.count > remaining && !html {
            failure = ReferenceFailure("Choose a PDF smaller than 50 MB.")
            dataTask.cancel()
            return
        }
        let data = chunk.prefix(remaining)
        if !html && signature.count < 5 { signature.append(data.prefix(5 - signature.count)) }
        if !html && signature.count == 5 && signature != Data("%PDF-".utf8) {
            failure = ReferenceFailure("The source did not return a PDF.")
            dataTask.cancel()
            return
        }
        count += data.count
        if html {
            // Head parsing is limited to 192 KB, including pages without a closing head.
            head.append(data)
            let previous = count - data.count
            let start = previous < 32_768 ? 0 : previous - 6
            if count >= limit || (count >= 32_768 && String(decoding: head[start...], as: UTF8.self).lowercased().contains("</head>")) {
                earlyFinish = true
                dataTask.cancel()
            }
        } else {
            do { try handle.write(contentsOf: data) }
            catch { failure = error; dataTask.cancel() }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle.close()
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let wasCancelled = cancelled
        lock.unlock()
        defer { session.finishTasksAndInvalidate() }
        guard let continuation else { return }
        if wasCancelled { continuation.resume(throwing: CancellationError()); return }
        if let failure = failure ?? (earlyFinish ? nil : error) { continuation.resume(throwing: failure); return }
        do {
            guard let responseURL else { throw URLError(.badServerResponse) }
            let data = html ? head : try Data(contentsOf: file, options: .mappedIfSafe)
            continuation.resume(returning: .init(data: data, url: responseURL, html: html))
        } catch { continuation.resume(throwing: error) }
    }
}
