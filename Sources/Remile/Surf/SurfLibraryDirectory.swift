import Foundation

actor SurfLibraryDirectory {
    static let shared = SurfLibraryDirectory()

    struct Entry: Decodable, Identifiable, Sendable {
        let name: String
        let url: String
        let country: String?

        var id: String { name + "\n" + url }
        var host: String { URL(string: url)?.host() ?? "" }
        var displayHost: String {
            host == "go.openathens.net" ? URL(string: url)?.lastPathComponent ?? host : host
        }

        var connectionLabel: String {
            if host == "go.openathens.net" { return "OpenAthens" }
            if url.localizedCaseInsensitiveContains("openurl") || host == "findit.dtu.dk" { return "Library" }
            if host.hasSuffix(".idm.oclc.org") || host.hasPrefix("ezproxy.") || url.contains("/login?") { return "EZproxy" }
            return "Library"
        }
    }

    private struct AthensResults: Decodable {
        struct Organisation: Decodable {
            let domain: String?
            let name: String?
            let redirectable: Bool?
        }
        let results: [Organisation]
    }

    private var proxies: (id: UUID, task: Task<[Entry], Error>)?
    private static let local: [Entry] = [
        .init(name: "Aalto University", url: SurfLibrary.aalto.savedAddress(""), country: "Finland"),
        .init(name: "KTH Royal Institute of Technology", url: SurfLibrary.kth.savedAddress(""), country: "Sweden"),
        .init(name: "NTNU Norwegian University of Science and Technology", url: SurfLibrary.ntnu.savedAddress(""), country: "Norway"),
        .init(name: "DTU Technical University of Denmark", url: SurfLibrary.dtu.savedAddress(""), country: "Denmark"),
        .init(name: "HHU Heinrich Heine University Düsseldorf", url: SurfLibrary.hhu.savedAddress(""), country: "Germany"),
        .init(name: "MIT Massachusetts Institute of Technology", url: "https://libproxy.mit.edu/login?url=$@", country: "United States"),
        .init(name: "Harvard Library", url: "https://go.openathens.net/redirector/library.harvard.edu", country: "United States"),
        .init(name: "University of California Berkeley", url: "https://go.openathens.net/redirector/berkeley.edu", country: "United States"),
        .init(name: "Purdue University Main Campus Libraries", url: "https://go.openathens.net/redirector/purdue.edu", country: "United States"),
        .init(name: "UCL (University College London)", url: "https://go.openathens.net/redirector/ucl.ac.uk", country: "United Kingdom"),
        .init(name: "King's College London", url: "https://go.openathens.net/redirector/kcl.ac.uk", country: "United Kingdom"),
    ]

    // Only send the domain to the directory when someone pastes a university email.
    static func searchTerm(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...120).contains(value.count), !value.contains(where: { "/?#=:".contains($0) }) else { return nil }
        if let at = value.lastIndex(of: "@") {
            let domain = String(value[value.index(after: at)...])
            return SurfLibrary.openAthensAddress(domain: domain) == nil ? nil : domain.lowercased()
        }
        return value
    }

    static func localMatches(_ name: String) -> [Entry] {
        rank(local, matching: name)
    }

    func matches(_ name: String) async -> (entries: [Entry], incomplete: Bool) {
        // OpenAthens searches names. Filter the results against the complete domain below.
        let label = SurfLibrary.openAthensAddress(domain: name) == nil ? nil : name.split(separator: ".").first
        async let athens = try? Self.openAthens(label.map(String.init) ?? name)
        async let proxy = loadProxies()
        let (organisations, catalogue) = await (athens, proxy)
        return (Self.rank(Self.local + (organisations ?? []) + (catalogue ?? []), matching: name),
                organisations == nil || catalogue == nil)
    }

    private func loadProxies() async -> [Entry]? {
        let load: (id: UUID, task: Task<[Entry], Error>)
        if let proxies {
            load = proxies
        } else {
            load = (UUID(), Task {
                let url = SurfLibrary.directoryURL.appendingPathComponent("proxies.json")
                let data = try await Self.load(url, limit: 1_000_000)
                return try Self.parse(data)
            })
            proxies = load
        }
        do { return try await load.task.value }
        catch {
            if proxies?.id == load.id { proxies = nil }
            return nil
        }
    }

    static func rank(_ catalogue: [Entry], matching name: String) -> [Entry] {
        let term = folded(name)
        let words = term.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard !words.isEmpty else { return [] }
        let athensDomains = Set(catalogue.compactMap { entry -> String? in
            guard entry.host == "go.openathens.net" else { return nil }
            return URL(string: entry.url)?.lastPathComponent
        })
        let campus = ["kth.se": "kth-ch.alma.exlibrisgroup.com", "ntnu.no": "bibsys-ntnu-ub.primo.exlibrisgroup.com",
                      "hhu.de": "hbz-ulbd.userservices.exlibrisgroup.com", "harvard university": "library.harvard.edu", "uc berkeley": "berkeley.edu",
                      "kcl": "kcl.ac.uk", "purdue": "purdue.edu"]
        let isDomain = term.contains(".") && SurfLibrary.openAthensAddress(domain: term) != nil
        let ranked = catalogue.compactMap { entry -> (Entry, Int)? in
            let title = folded(entry.name)
            let withoutArticle = title.hasPrefix("the ") ? String(title.dropFirst(4)) : title
            let suffixes = [" main campus libraries", " main campus library", " libraries", " library"]
            let suffix = suffixes.first(where: withoutArticle.hasSuffix) ?? ""
            let alias = String(withoutArticle.dropLast(suffix.count))
            let score: Int
            let domain = entry.displayHost.lowercased()
            if isDomain {
                guard domain == term || campus[term] == domain || domain.hasSuffix("." + term) else { return nil }
                score = domain == term ? 0 : 1
            } else if title == term || alias == term || campus[term] == domain { score = 0 }
            else if title.hasPrefix(term) || withoutArticle.hasPrefix(term) { score = 1 }
            else if words.allSatisfy(title.contains) { score = 2 }
            else { return nil }
            let olderProxy = entry.connectionLabel == "EZproxy" && athensDomains.contains {
                entry.host == $0 || entry.host.hasSuffix("." + $0)
            }
            return (entry, score + (olderProxy ? 2 : 0))
        }.sorted { a, b in
            if a.1 != b.1 { return a.1 < b.1 }
            let athensA = a.0.host == "go.openathens.net"
            let athensB = b.0.host == "go.openathens.net"
            if athensA != athensB { return athensA }
            return a.0.name.localizedStandardCompare(b.0.name) == .orderedAscending
        }
        var seen = Set<String>()
        var matches: [Entry] = []
        for (entry, _) in ranked {
            let route = URL(string: entry.url)
            let key = entry.host == "go.openathens.net" ? entry.host + (route?.path() ?? "") : entry.url
            guard seen.insert(key).inserted else { continue }
            matches.append(entry)
            if matches.count == 5 { break }
        }
        return matches
    }

    private static func folded(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func openAthens(_ name: String) async throws -> [Entry] {
        var url = URLComponents(string: "https://go.openathens.net/org-query")!
        url.queryItems = [.init(name: "q", value: name), .init(name: "o", value: "0"),
                          .init(name: "l", value: "20"), .init(name: "d", value: "false")]
        return try parseOpenAthens(await load(url.url!, limit: 2_000_000))
    }

    private static func load(_ url: URL, limit: Int) async throws -> Data {
        try NetworkAccess.requireOnline()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 5
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let lease = try NetworkAccess.gate.watch(session)
        defer { NetworkAccess.gate.release(lease) }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.host() == url.host() else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }

    static func parse(_ data: Data) throws -> [Entry] {
        try JSONDecoder().decode([Entry].self, from: data).filter {
            guard !$0.name.isEmpty, SurfLibrary.validResolver($0.url) else { return false }
            guard $0.url.contains("$@") else { return true }
            let fields = URLComponents(string: $0.url)?.queryItems ?? []
            return fields.contains { ["url", "qurl", "dest", "proxyurl"].contains($0.name.lowercased()) && $0.value == "$@" }
        }
    }

    static func parseOpenAthens(_ data: Data) throws -> [Entry] {
        try JSONDecoder().decode(AthensResults.self, from: data).results.compactMap { item in
            guard item.redirectable == true, let name = item.name, !name.isEmpty,
                  !name.localizedCaseInsensitiveContains("(inactive)"),
                  let domain = item.domain, let address = SurfLibrary.openAthensAddress(domain: domain) else { return nil }
            return Entry(name: name, url: address, country: nil)
        }
    }
}
