import SwiftUI
import WebKit

struct ReferencePublisherSource {
    let article: URL
    private static let sessionKey = "reference.publisher.scienceDirect.webStore"

    static func automaticPDFURL(_ pdf: URL, on page: URL) -> URL? {
        guard pdf.scheme?.lowercased() == "https", page.scheme?.lowercased() == "https",
              ReferencePaperLookup.publicURL(pdf), ReferencePaperLookup.publicURL(page),
              let pdfHost = pdf.host?.lowercased(), let pageHost = page.host?.lowercased(),
              pdf.port == page.port else { return nil }
        if pdfHost == pageHost { return pdf }

        // Hosted EZproxy encodes the publisher hostname in its first label.
        // Only map back to the exact proxy already displaying this article.
        guard let publisher = hostedProxyPublisher(pageHost),
              publisher == pdfHost || publisher == pdfHost.replacingOccurrences(of: ".", with: "-"),
              var components = URLComponents(url: pdf, resolvingAgainstBaseURL: false) else { return nil }
        components.host = pageHost
        return components.url
    }

    private static func hostedProxyPublisher(_ host: String) -> String? {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 5, labels.allSatisfy({ !$0.isEmpty }),
              labels.suffix(3).elementsEqual(["idm", "oclc", "org"]) else { return nil }
        return labels.dropLast(4).joined(separator: ".")
    }

    init?(_ url: URL?) {
        guard let url, ReferencePaperLookup.publicURL(url),
              let pii = ReferencePaperLookup.scienceDirectPII(url),
              let article = URL(string: "https://www.sciencedirect.com/science/article/pii/" + pii) else { return nil }
        self.article = article
    }

    init?(surfURL: URL) {
        guard ReferencePaperLookup.publicURL(surfURL) else { return nil }
        article = surfURL
    }

    var supportsSavedSignIn: Bool {
        article.host()?.lowercased() == "www.sciencedirect.com"
    }

    var savedSession: UUID? {
        supportsSavedSignIn ? UserDefaults.standard.string(forKey: Self.sessionKey).flatMap(UUID.init(uuidString:)) : nil
    }

    func rememberSession() -> UUID {
        if let savedSession { return savedSession }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: Self.sessionKey)
        return id
    }

    @MainActor func forgetSession() async throws {
        guard let id = savedSession else { return }
        try await WKWebsiteDataStore.remove(forIdentifier: id)
        UserDefaults.standard.removeObject(forKey: Self.sessionKey)
    }

    static func isOpenLicense(_ url: URL) -> Bool {
        guard url.host()?.lowercased() == "creativecommons.org", ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            return false
        }
        let path = url.path.split(separator: "/")
        guard path.count == 3 else { return false }
        let cc = ["by", "by-sa", "by-nd", "by-nc", "by-nc-sa", "by-nc-nd"]
        return (path[0] == "licenses" && cc.contains(String(path[1]))) ||
            (path[0] == "publicdomain" && path[1] == "zero")
    }

    static func openArticle(_ record: ReferenceRecord) -> URL? {
        guard ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "").hasPrefix("10.1016/"),
              let license = record.fields["license"].flatMap({ URL(string: $0) }), isOpenLicense(license),
              let pii = record.fields["pii"].flatMap(ReferencePaperLookup.normalisePII) else { return nil }
        return URL(string: "https://www.sciencedirect.com/science/article/pii/" + pii)
    }

    static func browserArticle(forPublicPDF url: URL) -> URL? {
        guard ReferencePaperLookup.publicURL(url),
              ["www.sciencedirect.com", "sciencedirect.com"].contains(url.host()?.lowercased() ?? "") else { return nil }
        var path = url.pathComponents
        if let suffix = path.last, ["pdf", "pdfft"].contains(suffix) { path.removeLast() }
        let route = path.dropLast()
        guard route.elementsEqual(["/", "science", "article", "pii"]) ||
              route.elementsEqual(["/", "science", "article", "am", "pii"]),
              let id = path.last, let pii = ReferencePaperLookup.normalisePII(id) else { return nil }
        return URL(string: "https://www.sciencedirect.com/science/article/pii/" + pii)
    }

    static func directBrowserPDF(_ url: URL) -> URL? {
        guard url.query == nil, url.fragment == nil else { return nil }
        if browserArticle(forPublicPDF: url) != nil {
            if ["pdf", "pdfft"].contains(url.lastPathComponent) ||
                url.pathComponents.dropLast().elementsEqual(["/", "science", "article", "am", "pii"]) {
                return url
            }
            return nil
        }
        return url
    }

    static func requiresManualPDFDownload(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        let publisher = hostedProxyPublisher(host) ?? host
        return ["sciencedirect.com", "www.sciencedirect.com", "www-sciencedirect-com",
                "pdf.sciencedirectassets.com", "pdf-sciencedirectassets-com"].contains(publisher)
    }

    static func isPDFResponse(_ response: URLResponse, filename: String? = nil) -> Bool {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.url.map(ReferencePaperLookup.publicURL) == true else { return false }
        let mime = response.mimeType?.lowercased()
        return mime == "application/pdf" ||
            (mime == "application/octet-stream" && (filename ?? response.suggestedFilename)?.lowercased().hasSuffix(".pdf") == true)
    }
}

@MainActor
final class ReferencePublisherSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    @Published private(set) var web: WKWebView?
    @Published private(set) var loading = false
    @Published private(set) var hasPage = false
    @Published private(set) var receiving = false
    @Published private(set) var issue: String?
    @Published private(set) var host = ""
    @Published private(set) var canGoBack = false
    private let article: URL
    private let record: ReferenceRecord
    private let autoDetectPDF: Bool
    private let receive: (ReferencePDFResolver.Found) async throws -> Void
    private var inspectedPages: Set<URL> = []
    private var lease: UUID?
    private var transfer: WKDownload?
    private var destination: URL?
    private var progress: NSKeyValueObservation?
    private var timeout: Task<Void, Never>?
    private var validation: Task<Void, Never>?

    init(article: URL, record: ReferenceRecord, autoDetectPDF: Bool = false,
         receive: @escaping (ReferencePDFResolver.Found) async throws -> Void) {
        self.article = article
        self.record = record
        self.autoDetectPDF = autoDetectPDF
        self.receive = receive
    }

    func start(dataStore: WKWebsiteDataStore) {
        guard web == nil else { return }
        do {
            lease = try NetworkAccess.gate.watch { [weak self] in
                Task { @MainActor in self?.stop() }
            }
        } catch {
            issue = error.localizedDescription
            return
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        issue = nil
        host = article.host() ?? ""
        canGoBack = false
        hasPage = false
        loading = true
        web = view
        view.load(URLRequest(url: article))
    }

    func stop() {
        validation?.cancel()
        validation = nil
        endDownload()
        if let lease { NetworkAccess.gate.release(lease); self.lease = nil }
        web?.stopLoading()
        web?.navigationDelegate = nil
        web?.uiDelegate = nil
        web?.loadHTMLString("", baseURL: nil)
        web = nil
        loading = false
    }

    private func endDownload() {
        progress = nil
        timeout?.cancel()
        timeout = nil
        transfer?.delegate = nil
        transfer?.cancel(nil)
        transfer = nil
        if let destination { try? FileManager.default.removeItem(at: destination.deletingLastPathComponent()) }
        destination = nil
        receiving = false
    }

    private func failDownload(_ message: String) {
        endDownload()
        issue = message
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard web === webView, !NetworkAccess.offline, let url = action.request.url,
              ReferencePaperLookup.publicURL(url) || ["about:blank", "about:srcdoc"].contains(url.absoluteString) else { return .cancel }
        return action.shouldPerformDownload ? .download : .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard web === webView, !NetworkAccess.offline, let url = response.response.url else { return .cancel }
        if !response.isForMainFrame, ["about:blank", "about:srcdoc"].contains(url.absoluteString) { return .allow }
        guard ReferencePaperLookup.publicURL(url) else { return .cancel }
        if ReferencePublisherSource.isPDFResponse(response.response) {
            guard response.isForMainFrame || url.host() == webView.url?.host() else { return .allow }
            return receiving ? .cancel : .download
        }
        return response.canShowMIMEType ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if web === webView, !NetworkAccess.offline, action.targetFrame == nil,
           action.request.url.map(ReferencePaperLookup.publicURL) == true {
            webView.load(action.request)
        }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        issue = nil
        loading = true
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        host = webView.url?.host() ?? ""
        hasPage = true
        canGoBack = webView.canGoBack
        loading = false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard autoDetectPDF, web === webView, !receiving, !NetworkAccess.offline,
              let page = webView.url, !inspectedPages.contains(page) else { return }
        let expectedDOI = ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "")
        guard !expectedDOI.isEmpty else { return }
        let script = """
        (() => {
          const value = name => document.querySelector(`meta[name="${name}"]`)?.content || "";
          const link = [...document.querySelectorAll('a[href]')].find(a =>
            /^download pdf$/i.test(a.textContent.trim()) && a.href.includes('/doi/pdf/'));
          return { doi: value("citation_doi"), pdf: value("citation_pdf_url"), link: link?.href || "" };
        })()
        """
        webView.evaluateJavaScript(script) { [weak self, weak webView] result, _ in
            guard let self, let webView, self.web === webView, webView.url == page,
                  !self.receiving, !NetworkAccess.offline,
                  let fields = result as? [String: String] else { return }
            let metadataMatches = ReferenceDuplicates.normaliseDOI(fields["doi"] ?? "") == expectedDOI
            let pageMatches = (page.path.removingPercentEncoding ?? page.path).lowercased().contains(expectedDOI.lowercased())
            let metadataPDF = metadataMatches ? fields["pdf"] : nil
            let linkPDF = pageMatches ? fields["link"] : nil
            guard let raw = [metadataPDF, linkPDF].compactMap({ $0 }).first(where: { !$0.isEmpty }),
                  let candidate = URL(string: raw, relativeTo: page)?.absoluteURL,
                  let pdf = ReferencePublisherSource.automaticPDFURL(candidate, on: page),
                  self.inspectedPages.insert(page).inserted else { return }
            webView.startDownload(using: URLRequest(url: pdf)) { [weak self, weak webView] download in
                guard let self, let webView, self.web === webView, webView.url == page else {
                    download.cancel(nil)
                    return
                }
                self.accept(download, from: webView)
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loading = false
        if receiving || (error as? URLError)?.code == .cancelled { return }
        issue = "This page couldn’t open."
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        accept(download, from: webView)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        accept(download, from: webView)
    }

    private func accept(_ download: WKDownload, from view: WKWebView) {
        guard web === view, !receiving, !NetworkAccess.offline else { download.cancel(nil); return }
        issue = nil
        loading = false
        receiving = true
        transfer = download
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        guard download === transfer, !NetworkAccess.offline else { return nil }
        guard ReferencePublisherSource.isPDFResponse(response, filename: suggestedFilename) else {
            failDownload("The publisher did not return a PDF.")
            return nil
        }
        let limit = Int64(ReferencePaperLookup.pdfLimit)
        guard response.expectedContentLength <= limit else {
            failDownload("Choose a PDF smaller than 50 MB.")
            return nil
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("remile-paper-" + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            failDownload("The PDF could not be saved.")
            return nil
        }
        let file = folder.appendingPathComponent("paper.pdf")
        destination = file
        let id = ObjectIdentifier(download)
        progress = download.progress.observe(\.completedUnitCount, options: [.new]) { [weak self] progress, _ in
            guard progress.completedUnitCount > limit else { return }
            Task { @MainActor in
                guard let self, self.transfer.map(ObjectIdentifier.init) == id else { return }
                self.failDownload("Choose a PDF smaller than 50 MB.")
            }
        }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            self?.failDownload("The download timed out. Try downloading the PDF again.")
        }
        return file
    }

    func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest) async -> WKDownload.RedirectPolicy {
        download === transfer && !NetworkAccess.offline && request.url.map(ReferencePaperLookup.publicURL) == true ? .allow : .cancel
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard download === transfer, let file = destination, !NetworkAccess.offline else { return }
        progress = nil
        timeout?.cancel()
        timeout = nil
        transfer = nil
        let record = record
        let article = article
        validation = Task { [weak self] in
            do {
                let data = try await DocumentWorkerPool.shared.run { try ReferencePDFResolver.readLocal(file, for: record) }
                try Task.checkCancellation()
                guard let self, !NetworkAccess.offline else { return }
                try await self.receive(.init(data: data, source: article, version: "Publisher PDF"))
                self.endDownload()
            } catch {
                guard !Task.isCancelled else { return }
                self?.failDownload(error.localizedDescription)
            }
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if download === transfer { failDownload("The download stopped. Try downloading the PDF again.") }
    }
}

struct ReferencePublisherAccess: View {
    let source: ReferencePublisherSource
    let backTitle: String
    let close: () -> Void
    let dataStore: WKWebsiteDataStore?
    let temporarySession: Bool
    let chromeFallback: (() -> Void)?
    @ObservedObject private var network = NetworkAccessState.shared
    @Environment(\.openURL) private var openURL
    @StateObject private var session: ReferencePublisherSession
    @State private var clearing = false
    @State private var clearError: String?
    @State private var sessionChange: Task<Void, Never>?

    init(source: ReferencePublisherSource, record: ReferenceRecord, dataStore: WKWebsiteDataStore? = nil, temporarySession: Bool = false,
         autoDetectPDF: Bool = false, chromeFallback: (() -> Void)? = nil,
         backTitle: String = "Back to results", close: @escaping () -> Void,
         receive: @escaping (ReferencePDFResolver.Found) async throws -> Void) {
        self.source = source
        self.backTitle = backTitle
        self.close = close
        self.dataStore = dataStore
        self.temporarySession = temporarySession
        self.chromeFallback = chromeFallback
        _session = StateObject(wrappedValue: ReferencePublisherSession(article: source.article, record: record,
                                                                        autoDetectPDF: autoDetectPDF, receive: receive))
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            WorkspaceRule()
            if let web = session.web {
                ZStack {
                    PublisherWebView(web: web).id(ObjectIdentifier(web))
                        .opacity(session.hasPage ? 1 : 0)
                        .accessibilityHidden(!session.hasPage)
                    if !session.hasPage && (session.loading || session.receiving) {
                        RemileProgress(session.receiving ? "Preparing PDF…" : "Opening paper…", layout: .stacked)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if clearing {
                RemileProgress("Clearing saved sign-in…", layout: .stacked).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("This page is unavailable.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let issue = clearError ?? session.issue {
                HStack {
                    Text(issue).font(RemileType.caption).foregroundStyle(RemileStyle.warning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let chromeFallback {
                        Button("Get PDF with Chrome", action: chromeFallback)
                            .buttonStyle(RemileActionStyle()).disabled(network.offline)
                    }
                }.padding(12)
            }
        }
        .onAppear { startSession() }
        .onDisappear {
            sessionChange?.cancel()
            session.stop()
        }
    }

    private var toolbar: some View {
        HStack(spacing: RemileControl.spacing) {
            Button(action: close) { SymbolIcon(systemName: "chevron.left") }
                .buttonStyle(RemileToolStyle()).keyboardShortcut(.cancelAction)
                .accessibilityLabel(backTitle).remileHelp(backTitle)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.host).font(RemileType.callout).lineLimit(1).textSelection(.enabled)
                if temporarySession {
                    Text("Temporary session · Separate from your browser")
                        .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                        .lineLimit(1).truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(-1)
            if session.hasPage && (session.receiving || session.loading) {
                RemileProgress().controlSize(.small)
                    .accessibilityLabel(session.receiving ? "Preparing PDF" : "Loading page")
            }
            Button("Open in browser") {
                openURL(source.article)
                close()
            }
            .buttonStyle(RemileActionStyle())
            .fixedSize()
            .remileHelp("Open in your default browser")
            .disabled(clearing || network.offline || session.receiving)
            RemileCommandMenu(title: "More actions", iconOnly: true, commands: browserCommands) {
                SymbolIcon(systemName: "ellipsis")
            }.remileHelp("More actions").disabled(clearing || network.offline || session.receiving)

        }
        .padding(.horizontal, 16).padding(.vertical, 6)
    }

    private var browserCommands: [RemileMenuCommand] {
        var items: [RemileMenuCommand] = []
        if session.canGoBack {
            items.append(.init(title: "Previous web page") { session.web?.goBack() })
        }
        items.append(.init(title: "Reload page") {
            if let web = session.web { web.reload() }
            else { startSession() }
        })
        if let chromeFallback { items.append(.init(title: "Get PDF with Chrome", action: chromeFallback)) }
        if dataStore == nil, source.savedSession != nil {
            items.append(.init(title: "Forget sign-in", startsGroup: true, action: forget))
        } else if dataStore == nil, source.supportsSavedSignIn {
            items.append(.init(title: "Remember sign-in on this Mac", startsGroup: true) {
                session.stop()
                session.start(dataStore: WKWebsiteDataStore(forIdentifier: source.rememberSession()))
            })
        }
        return items
    }

    private func startSession() {
        let store = dataStore ?? source.savedSession.map { WKWebsiteDataStore(forIdentifier: $0) } ?? .nonPersistent()
        session.start(dataStore: store)
    }

    private func forget() {
        clearing = true
        clearError = nil
        session.stop()
        sessionChange = Task { @MainActor in
            defer { clearing = false }
            do {
                try await source.forgetSession()
            } catch {
                clearError = "Close any other ScienceDirect windows and try again."
            }
            if !Task.isCancelled && !NetworkAccess.offline {
                startSession()
            }
        }
    }
}

struct PublisherWebView: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
