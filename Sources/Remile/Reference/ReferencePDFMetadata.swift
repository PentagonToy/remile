import AppKit
import ImageIO
import PDFKit

/// Local PDF evidence only. Missing bibliographic facts are left for review.
enum ReferencePDFMetadata {
    // ACS production titles can contain the article code followed by its PDF page range.
    private static let productionTitle = try! NSRegularExpression(pattern: #"^[a-z]{2}[0-9][a-z][0-9]{5}(?: [0-9]+ *\.\. *[0-9]+)?$"#, options: .caseInsensitive)
    private static let doiPattern = try! NSRegularExpression(pattern: #"10\.[0-9]{4,9}/[-._;()/:A-Z0-9]+"#, options: .caseInsensitive)
    private static let wrappedDOI = try! NSRegularExpression(pattern: #"((?:\bdoi\h*:\h*|https?://(?:dx\.)?doi\.org/)10\.[0-9]{4,9}/[-._;()/:A-Z0-9]*[._/-])\h*\R\h*([0-9]+(?:[._-][A-Z0-9]+)+)\h*$"#, options: [.caseInsensitive, .anchorsMatchLines])
    private static let repositoryCover = try! NSRegularExpression(pattern: #"^\h*(?:originally published in|citation for (?:the )?published version|link to publication)\b"#, options: [.caseInsensitive, .anchorsMatchLines])
    private static let legacyMasthead = try! NSRegularExpression(pattern: #"^(.{4,100}?)\s+(\d{1,5})\s*:\s*(\d{1,7}\s*[-–—]\s*\d{1,7})\s+\(((?:18|19|20)\d{2})\)(?:\s+\d{1,7})?$"#)

    struct Extraction: Sendable {
        let fields: [String: String]
        let kind: ReferenceKind
        let truncatedDOI: String?
        let book: ReferenceBookLookup.Evidence?
        var bookDOI: String? = nil
        var embeddedTitle: String? = nil
        var embeddedAuthor: String? = nil
        var acceptedManuscript = false

        var draft: ReferenceRecord { kind.applying(to: ReferenceRecord(fields: fields)) }
    }

    struct PublishedArticle {
        let page: Int
        let title: String
        let doi: String
        let journal: String?
        let acceptedManuscript: Bool
    }

    static func fields(_ pdf: PDFDocument, fallback: String) -> [String: String] {
        extract(pdf, fallback: fallback).fields
    }

    static func extract(_ pdf: PDFDocument, fallback: String) -> Extraction {
        var fields: [String: String] = [:]
        var truncatedDOI: String?
        var hasArticleHeader = false
        var acceptedManuscript = false
        let attributes = pdf.documentAttributes ?? [:]
        let infoTitle = attributes[PDFDocumentAttribute.titleAttribute] as? String ?? ""
        if !placeholderTitle(infoTitle) { fields["title"] = compact(infoTitle) }
        let xmp = PDFXMPMetadata.dublinCoreTags(in: pdf)
        let metadataTitle = xmpTitle(xmp["title"])
        fields["pii"] = titlePII(infoTitle) ?? metadataTitle.flatMap(titlePII)
        if let creators = xmpAuthors(xmp), !unreliableAuthor(creators, title: infoTitle) { fields["author"] = creators }
        else if let author = attributes[PDFDocumentAttribute.authorAttribute] as? String, useful(author), !unreliableAuthor(author, title: infoTitle) { fields["author"] = compact(author) }
        var front = [String]()
        if let page = pdf.page(at: 0) {
            let text = String((page.string ?? "").prefix(40_000))
            let cover = String(text.prefix(6000))
            front.append(cover)
            let lines = cover.components(separatedBy: .newlines).map(compact).filter { !$0.isEmpty }
            let acceptanceBanner = lines.first?.lowercased().hasPrefix("accepted for publication in ") == true
            // Some repositories add the acceptance stamp as a PDF annotation.
            acceptedManuscript = acceptanceBanner || page.annotations.prefix(16).contains {
                $0.type == "FreeText" && $0.contents.map { compact(String($0.prefix(128))).lowercased()
                    .hasPrefix("accepted for publication in ") } == true
            }
            let legacy = fields["pii"] == nil ? nil : lines.prefix(4).compactMap(legacyJournal).first
            if let legacy { fields.merge(legacy) { current, _ in current } }
            let journal = legacy?["journal"] ?? journalHeader(in: text)
            hasArticleHeader = journal != nil || lines.prefix(40).contains {
                $0.range(of: #"^abstract(?:[:.\s]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
            }
            if !hasArticleHeader, let manual = ReferenceManualCover.fields(in: lines) {
                return Extraction(fields: manual, kind: .manual, truncatedDOI: nil, book: nil,
                                  embeddedTitle: fields["title"] ?? xmpTitle(xmp["title"]), embeddedAuthor: fields["author"])
            }
            if let title = fields["title"], placeholderTitle(title, journal: journal) { fields.removeValue(forKey: "title") }
            if isRepositoryCover(cover) {
                if let article = publishedArticle(in: pdf, cover: cover) {
                    fields["title"] = article.title
                    fields["doi"] = article.doi
                    fields["journal"] = article.journal
                    acceptedManuscript = article.acceptedManuscript
                }
            } else {
                let joined = joiningDOILines(in: text)
                let values = dois(in: joined)
                if values.count == 1, let doi = values.first {
                    fields["doi"] = doi
                    if joined != text {
                        let originals = dois(in: text)
                        if originals.count == 1, let partial = originals.first, partial != doi, doi.hasPrefix(partial) {
                            truncatedDOI = partial
                        }
                    }
                }
                if let id = arxivID(in: text) { fields["eprint"] = id; fields["archiveprefix"] = "arXiv"; fields["url"] = "https://arxiv.org/abs/" + id; fields["entrysubtype"] = "preprint" }
            }
            if fields["title"] == nil {
                let embedded = metadataTitle.flatMap { placeholderTitle($0, journal: journal) ? nil : $0 }
                fields["title"] = embedded ?? prominentTitle(page, journal: journal,
                    minimumSize: legacy == nil && !acceptanceBanner ? 13 : 11, skipAcceptanceBanner: acceptanceBanner)
            }
        }
        for index in front.count..<min(3, pdf.pageCount) {
            front.append(String((pdf.page(at: index)?.string ?? "").prefix(6000)))
        }
        let degree = degree(in: front.joined(separator: "\n"))
        if let degree { fields["type"] = degree == .mastersThesis ? "Master's thesis" : "PhD dissertation" }
        var book: ReferenceBookLookup.Evidence?
        var bookDOI: String?
        let copyrightDOI = fields["doi"].flatMap { doi in
            ReferenceBookLookup.frontISBNs(in: front).lazy.compactMap {
                ReferenceBookLookup.copyrightDOI(in: front, matching: $0)
            }.first { $0 == doi }
        }
        if fields["doi"] == nil || copyrightDOI != nil, fields["eprint"] == nil, fields["journal"] == nil, fields["type"] == nil,
           !hasArticleHeader, fields["pii"] == nil {
            let keywords = attributes[PDFDocumentAttribute.keywordsAttribute] as? [String] ?? []
            let pages = ReferenceBookLookup.frontMatter(pdf, firstPages: front, keywords: keywords)
            let imprint = ReferenceBookLookup.imprint(in: pages, fields: fields, keywords: keywords)
            bookDOI = imprint?["isbn"].flatMap { ReferenceBookLookup.copyrightDOI(in: pages, matching: $0) }
            if let bookDOI, fields["doi"] == bookDOI { fields.removeValue(forKey: "doi") }
            if let imprint { fields.merge(imprint) { current, _ in current } }
            book = ReferenceBookLookup.evidence(in: pages, title: fields["title"] ?? fallback)
            fields["edition"] = book?.edition
            if imprint?["title"] != nil {
                return Extraction(fields: fields, kind: .book, truncatedDOI: nil, book: book, bookDOI: bookDOI)
            }
        }
        if fields["title"] == nil { fields["title"] = fallback.lowercased().hasSuffix(".pdf") ? String(fallback.dropLast(4)) : fallback }
        let kind: ReferenceKind
        if let degree { kind = degree == .mastersThesis ? .mastersThesis : .doctoralThesis }
        else if fields["entrysubtype"] == "preprint" { kind = .preprint }
        else if hasArticleHeader || fields["doi"] != nil || fields["journal"] != nil { kind = .article }
        else { kind = .other }
        return Extraction(fields: fields, kind: kind, truncatedDOI: truncatedDOI, book: book, bookDOI: bookDOI,
                          acceptedManuscript: acceptedManuscript)
    }

    private static func joiningDOILines(in source: String) -> String {
        // shortcut: Rejoin labelled DOIs with a dotted numeric continuation until other wraps have fixtures.
        wrappedDOI.stringByReplacingMatches(in: source, range: NSRange(source.startIndex..., in: source), withTemplate: "$1$2")
    }

    static func dois(in text: String) -> Set<String> {
        Set(doiPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            var value = String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:"))
            while value.hasSuffix(")"), value.filter({ $0 == ")" }).count > value.filter({ $0 == "(" }).count { value.removeLast() }
            return value.lowercased()
        })
    }

    private static func isRepositoryCover(_ text: String) -> Bool {
        repositoryCover.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func repositoryArticle(_ pdf: PDFDocument) -> PublishedArticle? {
        guard pdf.pageCount > 1, let text = pdf.page(at: 0)?.string else { return nil }
        let cover = String(text.prefix(6000))
        return isRepositoryCover(cover) ? publishedArticle(in: pdf, cover: cover) : nil
    }

    private static func publishedArticle(in pdf: PDFDocument, cover: String) -> PublishedArticle? {
        guard pdf.pageCount > 1 else { return nil }
        // shortcut: Check the next two pages of recognised covers until other layouts have verified fixtures.
        let coverDOIs = dois(in: joiningDOILines(in: cover))
        let coverText = compact(cover).lowercased()
        let acceptedManuscript = cover.range(
            of: #"(?im)^\h*document version\h*:\s*(?:peer[ -]reviewed version|accepted manuscript)\b"#,
            options: .regularExpression
        ) != nil
        var article: PublishedArticle?
        for index in 1..<min(3, pdf.pageCount) {
            guard let page = pdf.page(at: index), let pageText = page.string else { continue }
            let journal = journalHeader(in: pageText)
            let lines = String(pageText.prefix(6000)).components(separatedBy: .newlines).prefix(40)
            guard let abstract = lines.firstIndex(where: { compact($0).lowercased().hasPrefix("abstract") }),
                  let title = prominentTitle(page, journal: journal, minimumSize: acceptedManuscript ? 11 : 13) else { continue }
            let cleanTitle = coverTitle(in: cover, matching: title)
            var values = dois(in: joiningDOILines(in: lines[..<abstract].joined(separator: "\n")))
            if values.isEmpty, cleanTitle != nil {
                // Some articles print their DOI in the first-page footer below the abstract.
                values = coverDOIs.intersection(dois(in: joiningDOILines(in: String(pageText.prefix(12_000)))))
                if values.isEmpty, acceptedManuscript, coverDOIs.count == 1 { values = coverDOIs }
            }
            guard values.count == 1, let doi = values.first,
                  coverDOIs.contains(doi) || cleanTitle != nil || coverText.contains(title.lowercased()) else { return nil }
            if let article, article.doi != doi { return nil }
            if article == nil {
                article = PublishedArticle(page: index, title: cleanTitle ?? title, doi: doi, journal: journal,
                                           acceptedManuscript: acceptedManuscript)
            }
        }
        return article
    }

    private static func coverTitle(in cover: String, matching title: String) -> String? {
        func key(_ text: String) -> String {
            let folded = text.decomposedStringWithCompatibilityMapping.lowercased()
            return String(folded.filter { $0.isLetter || $0.isNumber })
        }
        let target = key(title)
        let lines = cover.components(separatedBy: .newlines).prefix(30)
            .map { compact($0.replacingOccurrences(of: "\u{FFFC}", with: "")) }
            .filter { !key($0).isEmpty }
        for start in lines.indices {
            for end in start..<min(start + 4, lines.count) {
                let candidate = lines[start...end].joined(separator: " ")
                if key(candidate) == target { return candidate }
            }
        }
        return nil
    }

    static func arxivID(in text: String) -> String? {
        let pattern = #"(?:arxiv\s*:\s*|arxiv\.org/(?:abs|pdf)/)([0-9]{4}\.[0-9]{4,5}(?:v[0-9]+)?|[a-z-]+(?:\.[A-Z]{2})?/[0-9]{7}(?:v[0-9]+)?)"#
        let regex = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive), ns = String(text.prefix(40000)) as NSString
        let ids = regex.matches(in: ns as String, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
        let bases = Set(ids.map { $0.replacingOccurrences(of: #"v[0-9]+$"#, with: "", options: .regularExpression) })
        return bases.count == 1 ? ids.first : nil
    }
    static func placeholderTitle(_ text: String, journal: String? = nil) -> Bool {
        if !useful(text) || sourceFileTitle(text) || text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("pii:") { return true }
        let compactTitle = compact(text)
        if compactTitle.range(of: #"(?i)^(?:[a-z]:\\|(?:mhtml:)?file://)"#, options: .regularExpression) != nil { return true }
        if productionTitle.firstMatch(in: compactTitle, range: NSRange(compactTitle.startIndex..., in: compactTitle)) != nil { return true }
        guard let journal else { return false }
        let title = compactTitle.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let publication = compact(journal).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return !publication.isEmpty && title == publication
    }

    static func unreliableAuthor(_ author: String, title: String) -> Bool {
        let body = author.drop(while: { $0 == "\u{FEFF}" })
        if !body.isEmpty, body.allSatisfy(\.isNumber) { return true }
        if body.contains(where: { "\u{FEFF}\u{FFFD}\u{2061}".contains($0) }) { return true }
        return sourceFileTitle(title) && compact(author).range(of: #"^[a-zA-Z0-9._-]{1,16}$"#, options: .regularExpression) != nil
    }

    private static func sourceFileTitle(_ title: String) -> Bool {
        let value = compact(title)
        return ["tex", "indd", "dvi"].contains((value as NSString).pathExtension.lowercased())
            || value.range(of: #"(?i)^untitled[- ]?\d+$"#, options: .regularExpression) != nil
    }

    private static func xmpAuthors(_ tags: [String: CGImageMetadataTag]) -> String? {
        guard let creator = tags["creator"], CGImageMetadataTagGetType(creator) == .arrayOrdered,
              let entries = CGImageMetadataTagCopyValue(creator) as? [CGImageMetadataTag], !entries.isEmpty else { return nil }
        var names: [String] = []
        for entry in entries {
            guard let raw = CGImageMetadataTagCopyValue(entry) as? String, useful(raw), !unreliableAuthor(raw, title: "") else { return nil }
            let name = compact(raw)
            guard name.rangeOfCharacter(from: CharacterSet(charactersIn: #"{\}"#)) == nil else { return nil }
            names.append(name.contains(" and ") ? "{" + name + "}" : name)
        }
        return names.joined(separator: " and ")
    }
    private static func xmpTitle(_ title: CGImageMetadataTag?) -> String? {
        guard let title else { return nil }
        let value = CGImageMetadataTagCopyValue(title)
        if let text = value as? String { return compact(text) }
        guard let variants = value as? [CGImageMetadataTag] else { return nil }
        let preferred = variants.first { variant in
            let qualifiers = CGImageMetadataTagCopyQualifiers(variant) as? [CGImageMetadataTag] ?? []
            return qualifiers.contains {
                CGImageMetadataTagCopyNamespace($0) as String? == "http://www.w3.org/XML/1998/namespace" &&
                    CGImageMetadataTagCopyName($0) as String? == "lang" &&
                    CGImageMetadataTagCopyValue($0) as? String == "x-default"
            }
        } ?? variants.first
        return (preferred.flatMap(CGImageMetadataTagCopyValue) as? String).map(compact)
    }
    enum Degree: Equatable { case mastersThesis, doctoralThesis }

    static func degree(in text: String) -> Degree? {
        var cover = String(text.prefix(18_000))
        if let body = cover.range(of: #"(?im)^\s*(?:abstract|introduction|references)\s*$"#, options: .regularExpression) {
            cover = String(cover[..<body.lowerBound])
        }
        let context = #"(?:(?:thesis|dissertation)[\s\S]{0,80}(?:submitted|presented)|to\s+obtain\s+(?:the\s+)?degree|fulfil+ment\s+of)[\s\S]{0,180}"#
        let doctorate = cover.range(of: context + #"(?:doctor of philosophy|doctoral (?:thesis|dissertation)|ph\.?\s*d\.?)"#, options: [.regularExpression, .caseInsensitive]) != nil
        let masters = cover.range(of: context + #"master(?:['’]?s)?\s+(?:of\s+(?:science|arts|engineering)|thesis)"#, options: [.regularExpression, .caseInsensitive]) != nil
        guard doctorate != masters else { return nil }
        return doctorate ? .doctoralThesis : .mastersThesis
    }
    private static func journalHeader(in text: String) -> String? {
        let lines = text.components(separatedBy: .newlines).prefix(30).map(compact).filter { !$0.isEmpty }
        guard let index = lines.firstIndex(where: { $0.lowercased().contains("journal homepage") }), index > 0 else { return nil }
        let header = lines[index - 1]
        return header.count >= 6 && header.count <= 120 ? header : nil
    }
    private static func titlePII(_ title: String) -> String? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard title.lowercased().hasPrefix("pii:") else { return nil }
        return ReferencePaperLookup.normalisePII(String(title.dropFirst(4)))
    }
    private static func legacyJournal(_ line: String) -> [String: String]? {
        let text = line as NSString
        guard let match = legacyMasthead.firstMatch(in: line, range: NSRange(location: 0, length: text.length)) else { return nil }
        return ["journal": text.substring(with: match.range(at: 1)),
                "volume": text.substring(with: match.range(at: 2)),
                "pages": text.substring(with: match.range(at: 3)).filter { !$0.isWhitespace },
                "year": text.substring(with: match.range(at: 4))]
    }
    private static func compact(_ value: String) -> String { value.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    private static func useful(_ value: String) -> Bool {
        let value = compact(value)
        // Publisher production IDs are not bibliographic titles.
        if value.range(of: #"^[A-Z]{2,12}[_-][0-9]{5,}[0-9 ._-]*$"#, options: [.regularExpression, .caseInsensitive]) != nil { return false }
        return !value.lowercased().hasPrefix("arxiv:") && !value.lowercased().hasPrefix("arxiv ") && !value.lowercased().contains("arxiv.org/") && !value.isEmpty && value.count < 600 && !["untitled", "untitled reference", "unknown", "author", "title", "user"].contains(value.lowercased()) && !value.lowercased().hasPrefix("microsoft word") && !value.lowercased().hasSuffix(".pdf") && !value.lowercased().hasSuffix(".docx")
    }
    private static func prominentTitle(_ page: PDFPage, journal: String?, minimumSize: CGFloat = 13,
                                       skipAcceptanceBanner: Bool = false) -> String? {
        guard let attributed = page.attributedString, attributed.length <= 200_000 else { return nil }
        let text = attributed.string as NSString
        var lines: [(text: String, size: CGFloat)] = []
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byLines) { value, range, _, stop in
            guard lines.count < 70 else { stop.pointee = true; return }
            let value = compact(value ?? "")
            if skipAcceptanceBanner && lines.isEmpty,
               value.lowercased().hasPrefix("accepted for publication in ") ||
               value.range(of: #"(?i)^on\s+\d{1,2}[/ .-][A-Z0-9]+[/ .-]\d{4}$"#, options: .regularExpression) != nil { return }
            if value.lowercased().hasPrefix("abstract") { stop.pointee = true; return }
            guard !value.isEmpty, !placeholderTitle(value, journal: journal),
                !value.lowercased().contains("contents lists available"),
                !value.lowercased().contains("journal homepage") else { return }
            var size: CGFloat = 0
            attributed.enumerateAttribute(.font, in: range) { font, _, _ in size = max(size, (font as? NSFont)?.pointSize ?? 0) }
            lines.append((value, size))
        }
        let candidates = lines.indices.filter { lines[$0].text.count >= 8 && lines[$0].size >= minimumSize && lines[$0].size <= 32 && !lines[$0].text.lowercased().contains("doi") && !lines[$0].text.contains("@") && useful(lines[$0].text) }
        guard let first = candidates.max(by: { lines[$0].size < lines[$1].size }) else { return nil }
        let size = lines[first].size
        var start = first, end = first
        while start > 0, abs(lines[start - 1].size - size) < 0.6 { start -= 1 }
        while end + 1 < lines.count, abs(lines[end + 1].size - size) < 0.6 { end += 1 }
        let title = lines[start...end].map(\.text).joined(separator: " ")
        guard title.count >= 20, title.count <= 350, end - start < 5, useful(title), !title.lowercased().contains("all rights reserved") else { return nil }
        // A competing equally prominent block is too ambiguous to assign as a title.
        guard !lines.indices.contains(where: { ($0 < start || $0 > end) && abs(lines[$0].size - size) < 0.6 && lines[$0].text.count >= 20 && useful(lines[$0].text) }) else { return nil }
        return title
    }
}
