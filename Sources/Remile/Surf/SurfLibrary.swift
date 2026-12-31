import Foundation

enum SurfLibrary: String {
    static let directoryURL = URL(string: "https://libproxy-db.org/")!

    // Keep saved connections which predate setup by address.
    case none, aalto, kth, ntnu, dtu, hhu, kit, custom, address

    private var resolver: String? {
        switch self {
        case .aalto: "https://primo.aalto.fi/nde/openurl?institution=358AALTO_INST&vid=358AALTO_INST:MAIN"
        case .kth: "https://kth-ch.alma.exlibrisgroup.com/view/uresolver/46KTH_INST/openurl"
        case .ntnu: "https://bibsys-ntnu-ub.primo.exlibrisgroup.com/discovery/openurl?institution=47BIBSYS_NTNU_UB&vid=47BIBSYS_NTNU_UB:NTNU_UB"
        case .hhu: "https://hbz-ulbd.userservices.exlibrisgroup.com/view/uresolver/49HBZ_DUE/openurl"
        case .kit: "https://www.redi-bw.de/links/unika"
        case .none, .dtu, .custom, .address: nil
        }
    }

    static func connection(for address: String) -> Self {
        guard validResolver(address), let host = URL(string: address)?.host?.lowercased() else { return .none }
        if host == "primo.aalto.fi" { return .aalto }
        if host == "findit.dtu.dk" { return .dtu }
        return .address
    }

    func savedAddress(_ custom: String) -> String {
        if self == .custom || self == .address { return custom }
        if self == .dtu { return "https://findit.dtu.dk" }
        return resolver ?? ""
    }

    static func validResolver(_ value: String) -> Bool {
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return ReferencePaperLookup.publicURL(url) && url.fragment == nil
    }

    static func openAthensAddress(domain: String) -> String? {
        let domain = domain.lowercased()
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard domain.count <= 253, labels.count > 1, labels.allSatisfy({
            !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-"
                && $0.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }) else { return nil }
        return "https://go.openathens.net/redirector/" + domain
    }

    private static func openAthensURL(_ base: URLComponents, paper: ReferenceRecord, doi: String) -> URL? {
        let path = base.path.split(separator: "/")
        guard base.host?.lowercased() == "go.openathens.net", base.port == nil,
              path.count == 2, path[0] == "redirector",
              let address = openAthensAddress(domain: String(path[1])),
              let redirect = URLComponents(string: address),
              let target = articleTarget(paper, doi: doi, excludingHost: "go.openathens.net") else { return nil }
        let query = (base.percentEncodedQueryItems ?? []).filter { $0.name.lowercased() != "url" }
        return withEncodedTarget(redirect: redirect, query: query, name: "url", target: target)
    }

    private static func articleTarget(_ paper: ReferenceRecord, doi: String, excludingHost host: String) -> URL? {
        if doi.hasPrefix("10.1016/"), host != "www.sciencedirect.com",
           let pii = paper.fields["pii"].flatMap(ReferencePaperLookup.normalisePII) {
            return URL(string: "https://www.sciencedirect.com/science/article/pii/" + pii)
        }
        if let source = paper.fields["url"].flatMap({ URL(string: $0) }),
           ReferencePaperLookup.citableWebURL(source),
           let sourceHost = source.host()?.lowercased(), sourceHost != host,
           !["doi.org", "dx.doi.org", "www.doi.org"].contains(sourceHost) { return source }
        guard doi.hasPrefix("10."), doi.contains("/") else { return nil }
        var resolver = URLComponents(string: "https://doi.org")!
        let pathCharacters = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "+"))
        guard let encoded = ("/" + doi).addingPercentEncoding(withAllowedCharacters: pathCharacters) else { return nil }
        resolver.percentEncodedPath = encoded
        return resolver.url
    }

    private static func withEncodedTarget(redirect: URLComponents, query: [URLQueryItem],
                                          name: String, target: URL) -> URL? {
        var redirect = redirect
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let encoded = target.absoluteString.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
        redirect.percentEncodedQueryItems = query + [.init(name: name, value: encoded)]
        return redirect.url
    }

    private static func proxyURL(_ base: URLComponents, paper: ReferenceRecord, doi: String) -> URL? {
        guard let host = base.host?.lowercased() else { return nil }
        let labels = host.split(separator: ".")
        let hosted = host.hasSuffix(".idm.oclc.org")
            && (labels.count == 4 || (labels.count == 5 && labels.first == "login"))
        let knownProxy = hosted || labels.first == "ezproxy"
        let path = base.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let items = base.queryItems ?? []
        if let field = items.first(where: { ["dest", "proxyurl"].contains($0.name.lowercased()) && $0.value == "$@" }),
           let target = articleTarget(paper, doi: doi, excludingHost: host) {
            let query = (base.percentEncodedQueryItems ?? []).filter { $0.name != field.name }
            return withEncodedTarget(redirect: base, query: query, name: field.name, target: target)
        }
        let targetKeys: Set<String> = ["url", "qurl"]
        let slot = items.firstIndex(where: { targetKeys.contains($0.name.lowercased()) })
        let isLogin = path == "login" || path.hasSuffix("/login")
        let hasTemplate = slot.map {
            let value = items[$0].value ?? ""
            return value.isEmpty || ["$@", "{url}", "%u"].contains(value)
        } == true
        guard hasTemplate || (isLogin && (knownProxy || slot != nil)) || (knownProxy && path.isEmpty) else { return nil }

        guard let target = articleTarget(paper, doi: doi, excludingHost: host) else { return nil }

        var proxy = base
        if path.isEmpty && slot == nil { proxy.path = "/login" }
        if knownProxy || slot.map({ items[$0].name.lowercased() == "qurl" }) == true {
            let query = (proxy.percentEncodedQueryItems ?? []).filter { !targetKeys.contains($0.name.lowercased()) }
            return withEncodedTarget(redirect: proxy, query: query, name: "qurl", target: target)
        } else if let slot {
            let query = (proxy.percentEncodedQueryItems ?? []).filter { !targetKeys.contains($0.name.lowercased()) }
            return withEncodedTarget(redirect: proxy, query: query, name: items[slot].name, target: target)
        }
        return proxy.url
    }

    func publishedVersionURL(for paper: ReferenceRecord, customResolver: String) -> URL? {
        let doi = ReferenceDuplicates.normaliseDOI(paper.fields["doi"] ?? "")
        guard ReferenceKind.classify(paper) == .article, doi.hasPrefix("10."),
              !doi.hasPrefix("10.48550/arxiv."), !doi.hasPrefix("10.21203/rs.") else { return nil }
        var published = paper
        for key in ["url", "eprint", "archiveprefix", "pmcid"] { published.fields.removeValue(forKey: key) }
        return articleRoute(for: published, customResolver: customResolver)?.url
    }

    func articleRoute(for paper: ReferenceRecord, customResolver: String) -> (title: String, url: URL)? {
        if self == .aalto, let base = URLComponents(string: "https://login.aalto-libproxy.idm.oclc.org/login"),
           let proxy = Self.proxyURL(base, paper: paper, doi: ReferenceDuplicates.normaliseDOI(paper.fields["doi"] ?? "")) {
            return ("Open via Aalto Library", proxy)
        }
        if let library = accessURL(for: paper, customResolver: customResolver) {
            return ("Open in library", library)
        }
        if let source = ReferencePDFResolver.seeds(paper).first?.url {
            let title = ReferenceKind.classify(paper) == .article ? "Open article" : "Open source"
            return (title, source)
        }
        if paper.type == "book", var search = URLComponents(string: "https://openlibrary.org/search") {
            let query = ReferenceBookLookup.isbn(paper.fields["isbn"] ?? "").map { "isbn:" + $0 } ?? paper.displayTitle
            search.queryItems = [.init(name: "q", value: query)]
            if !query.isEmpty, let url = search.url { return ("Search Open Library", url) }
        }
        return nil
    }

    func browserRoute(for paper: ReferenceRecord, browser: ReferencePDFResolver.BrowserPDF,
                      customResolver: String) -> (title: String, url: URL) {
        if self != .none {
            var article = paper
            article.fields["url"] = browser.article.absoluteString
            if let route = articleRoute(for: article, customResolver: customResolver) { return route }
        }
        return (browser.actionTitle, browser.actionURL)
    }

    func accessURL(for paper: ReferenceRecord, customResolver: String = "") -> URL? {
        let doi = ReferenceDuplicates.normaliseDOI(paper.fields["doi"] ?? "")
        if self == .dtu {
            var url = URLComponents(string: "https://findit.dtu.dk/en/catalog")!
            url.queryItems = [.init(name: "q", value: doi.isEmpty ? paper.title : "doi:" + doi)]
            return url.url
        }
        let base = savedAddress(customResolver).trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validResolver(base), var url = URLComponents(string: base) else { return nil }
        if self == .address || self == .custom {
            if url.host?.lowercased() == "go.openathens.net", url.path.hasPrefix("/redirector/") {
                return Self.openAthensURL(url, paper: paper, doi: doi)
            }
            if let proxy = Self.proxyURL(url, paper: paper, doi: doi) { return proxy }
            let query = url.queryItems ?? []
            let looksLikeOpenURL = url.path.localizedCaseInsensitiveContains("openurl") || url.path.localizedCaseInsensitiveContains("/sfx") ||
                query.contains { $0.name.hasPrefix("rft") || $0.name == "ctx_ver" }
            guard looksLikeOpenURL else { return url.url }
        }

        let kind = ReferenceKind.classify(paper)
        let isBook = kind == .book
        let isChapter = paper.type == "inbook" || paper.type == "incollection"
        let bookFormat = isBook || isChapter
        var items: [URLQueryItem] = [
            .init(name: "ctx_ver", value: "Z39.88-2004"),
            .init(name: "rft_val_fmt", value: "info:ofi/fmt:kev:mtx:" + (bookFormat ? "book" : "journal")),
            .init(name: "rft.genre", value: isBook ? "book" : isChapter ? "bookitem" : "article")
        ]
        if !doi.isEmpty { items.append(.init(name: "rft_id", value: "info:doi/" + doi)) }
        let publicationKey = bookFormat ? "rft.btitle" : "rft.jtitle"
        let publicationTitle = isBook ? paper.title : (paper.fields["journal"] ?? paper.fields["booktitle"] ?? "")
        for (name, value) in [(publicationKey, publicationTitle), ("rft.atitle", isBook ? "" : paper.title),
                              ("rft.date", paper.year), ("rft.issn", paper.fields["issn"] ?? ""),
                              ("rft.isbn", paper.fields["isbn"] ?? ""),
                              ("rft.aulast", ReferenceText.firstAuthorFamily(in: paper.authors)),
                              ("rft.volume", paper.fields["volume"] ?? ""), ("rft.issue", paper.fields["number"] ?? "")] where !value.isEmpty {
            items.append(.init(name: name, value: value))
        }
        let supplied = Set(items.map(\.name))
        url.queryItems = (url.queryItems ?? []).filter { !supplied.contains($0.name) } + items
        return url.url
    }
}
