import Foundation
import WebKit

/// Download one project through remile's own signed-in Overleaf account.
@MainActor final class OverleafLiveDownload: NSObject, WKNavigationDelegate, WKDownloadDelegate {
    nonisolated static let maximumBytes = 64 * 1024 * 1024

    private enum Failure: LocalizedError {
        case status(Int), redirect(Int), invalidArchive, transfer(String, Int)

        var errorDescription: String? {
            switch self {
            case .status(let status): return "Overleaf declined the source download (HTTP \(status))."
            case .redirect(let status): return "Overleaf redirected the source download (HTTP \(status))."
            case .invalidArchive: return "Overleaf did not return a valid source archive."
            case .transfer(let domain, let code): return "The source download failed (\(domain) \(code))."
            }
        }
    }

    static func canRetryTransfer(_ error: Error) -> Bool {
        let code: URLError.Code
        if case Failure.transfer(let domain, let rawCode) = error, domain == NSURLErrorDomain {
            code = URLError.Code(rawValue: rawCode)
        } else if let urlError = error as? URLError {
            code = urlError.code
        } else {
            return false
        }
        switch code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost: return true
        default: return false
        }
    }

    private let web: WKWebView
    private let url: URL
    private let output: URL
    private var download: WKDownload?
    private var progress: NSKeyValueObservation?
    private var completion: CheckedContinuation<Void, Error>?
    private var timeout: Task<Void, Never>?
    private var convertingNavigation = false

    init(project: OverleafConnection, output: URL) {
        url = project.webURL.appendingPathComponent("download/zip")
        self.output = output
        let config = WKWebViewConfiguration()
        config.websiteDataStore = OverleafWebIdentity.dataStore(project.profileID)
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
    }

    static func attachments(_ paths: Set<String>, project: OverleafConnection) async throws -> [String: Data] {
        let stage = FileManager.default.temporaryDirectory.appendingPathComponent("remile-attachments-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: stage) }
        let archive = stage.appendingPathComponent("source.zip")
        try await Self(project: project, output: archive).fetch()
        let worker = Task.detached {
            try Task.checkCancellation()
            let extracted = stage.appendingPathComponent("source")
            try TeXSourceArchive.extract(Data(contentsOf: archive, options: .mappedIfSafe), at: extracted)
            let archivedPaths = try TeXFileSystem.paths(extracted)
            let root = paths.isSubset(of: archivedPaths) ? extracted : try TeXSourceArchive.projectRoot(in: extracted)
            var result: [String: Data] = [:]
            var total = 0
            for path in paths {
                try Task.checkCancellation()
                let url = try TeXFileSystem.url(path, root: root)
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true, let count = values.fileSize, count <= OverleafSourceFiles.fileLimit,
                      count <= OverleafSourceFiles.byteLimit - total else { throw OverleafSourceFiles.Failure.invalid }
                total += count
                result[path] = try Data(contentsOf: url)
            }
            return result
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    func fetch() async throws {
        try NetworkAccess.requireOnline()
        try Task.checkCancellation()
        let lease = try NetworkAccess.gate.watch { [weak self] in
            Task { @MainActor in self?.finish(.failure(NetworkAccessGate.Offline())) }
        }
        defer { NetworkAccess.gate.release(lease) }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
                completion = reply
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    self?.finish(.failure(URLError(.timedOut)))
                }
                web.load(URLRequest(url: url, timeoutInterval: 30))
            }
        } onCancel: { Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) } }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard completion != nil, !NetworkAccess.offline, action.targetFrame?.isMainFrame == true else {
            decisionHandler(.cancel)
            return
        }
        guard action.request.url == url else {
            decisionHandler(.cancel)
            let error: Error = action.request.url.map(OverleafWebClient.isLoginURL) == true
                ? OverleafWebClient.Failure.signIn : Failure.invalidArchive
            finish(.failure(error))
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigation: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard completion != nil, navigation.isForMainFrame, !NetworkAccess.offline else {
            decisionHandler(.cancel)
            return
        }
        if let error = responseIssue(navigation.response, filename: navigation.response.suggestedFilename) {
            decisionHandler(.cancel)
            finish(.failure(error))
        } else {
            convertingNavigation = true
            decisionHandler(.download)
        }
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        guard completion != nil, !NetworkAccess.offline else { download.cancel(nil); return }
        self.download = download
        download.delegate = self
        progress = download.progress.observe(\.completedUnitCount, options: [.new]) { [weak self] progress, _ in
            guard progress.completedUnitCount > Int64(Self.maximumBytes) else { return }
            Task { @MainActor in self?.finish(.failure(OverleafSourceFiles.Failure.invalid)) }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let transferError = error as NSError
        // WebKit ends the navigation with FrameLoadInterruptedByPolicyChange while taking ownership of the download.
        if convertingNavigation, transferError.domain == "WebKitErrorDomain", transferError.code == 102 { return }
        finish(.failure(Failure.transfer(transferError.domain, transferError.code)))
    }

    func download(_ transfer: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        guard transfer === download, !NetworkAccess.offline else { return nil }
        if let error = responseIssue(response, filename: suggestedFilename) {
            finish(.failure(error))
            return nil
        }
        return output
    }

    private func responseIssue(_ response: URLResponse, filename: String?) -> Error? {
        guard let http = response as? HTTPURLResponse, http.url == url else {
            return Failure.invalidArchive
        }
        guard http.statusCode == 200 else {
            if http.statusCode == 429 { return OverleafWebClient.Failure.rateLimited }
            return Failure.status(http.statusCode)
        }
        guard response.expectedContentLength <= Int64(Self.maximumBytes),
              ["application/zip", "application/x-zip-compressed"].contains(response.mimeType?.lowercased() ?? "")
                || ((filename ?? "") as NSString).pathExtension.lowercased() == "zip" else {
            return Failure.invalidArchive
        }
        return nil
    }

    func download(_ transfer: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest) async -> WKDownload.RedirectPolicy {
        let error: Error = OverleafWebClient.isLoginURL(request.url ?? url) ? OverleafWebClient.Failure.signIn : Failure.redirect(response.statusCode)
        finish(.failure(error))
        return .cancel
    }

    func downloadDidFinish(_ transfer: WKDownload) {
        guard transfer === download else { return }
        download?.delegate = nil
        download = nil
        do {
            try NetworkAccess.requireOnline()
            let size = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard size <= Self.maximumBytes else { throw OverleafSourceFiles.Failure.invalid }
            finish(.success(()))
        } catch { finish(.failure(error)) }
    }

    func download(_ transfer: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard transfer === download else { return }
        let transferError = error as NSError
        finish(.failure(Failure.transfer(transferError.domain, transferError.code)))
    }

    private func finish(_ result: Result<Void, Error>) {
        guard let reply = completion else { return }
        completion = nil
        timeout?.cancel(); timeout = nil
        progress?.invalidate(); progress = nil
        download?.delegate = nil
        download?.cancel(nil); download = nil
        web.stopLoading()
        web.navigationDelegate = nil
        reply.resume(with: result)
    }
}
