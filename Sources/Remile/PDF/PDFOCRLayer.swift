import PDFKit

/// Append a native, invisible text form to the scanned page. Its original content stream
/// and document objects stay in place, including the page's annotation references.
enum PDFOCRLayer {
    struct Page {
        let index: Int
        let bounds: CGRect
    }

    private typealias File = PDFReplyWriter.File
    private typealias Value = PDFReplyWriter.Value
    private typealias Reference = PDFReplyWriter.Reference
    private typealias Failure = PDFReplyWriter.Failure

    static func append(_ overlay: Data, pages: [Page], to document: PDFDocument, source: Data) throws -> Data {
        let file: File
        if let original = try? File(source) {
            file = original
        } else {
            // Use the ordinary PDFKit save path for cross-reference stream inputs.
            let graph = PDFCommentGraph(document: document, sourceData: source)
            file = try File(graph.serialize(document))
        }
        let layer = try File(overlay)
        let outputPages = try file.pages(), layerPages = try layer.pages()
        guard outputPages.count == document.pageCount, pages.count == layerPages.count,
              let size = file.trailer["Size"]?.integer,
              let provider = CGDataProvider(data: overlay as CFData), let layerDocument = CGPDFDocument(provider) else {
            throw Failure.unsupported
        }
        var imports = Imports(file: layer, next: size)
        var patches: [Reference: [String: String]] = [:]
        for (index, page) in pages.enumerated() {
            try Task.checkCancellation()
            guard outputPages.indices.contains(page.index), let dictionary = layerDocument.page(at: index + 1)?.dictionary,
                  let resources = try layer.object(layerPages[index])["Resources"] else { throw Failure.unsupported }
            let formResources = try imports.rewrite(resources, range: resources.range)
            let form = imports.add(try textForm(in: dictionary, bounds: page.bounds, resources: formResources))

            let target = outputPages[page.index]
            let originalResources = try resourcesForPage(target, in: file)
            let originalForms = try originalResources?["XObject"].map(file.resolved)
            var name = "RemileOCR"
            while originalForms?[name] != nil { name += "Layer" }
            let forms = try dictionaryAdding(name, value: Data(form.pdf.utf8), to: originalForms, in: file)
            let pageResources = imports.add(try dictionaryAdding("XObject", value: forms, to: originalResources, in: file))
            let invocation = imports.add(stream(Data("q /\(name) Do Q\n".utf8)))
            let originalContents = try contentReferences(try file.object(target)["Contents"], in: file)
            let contents = ([invocation] + originalContents).map(\.pdf).joined(separator: " ")
            patches[target] = ["Resources": pageResources.pdf, "Contents": "[\(contents)]"]
        }
        return try PDFReplyWriter.replacingDictionaries(file, patches: patches, objects: imports.objects, incremental: true)
    }

    private static func textForm(in page: CGPDFDictionaryRef, bounds: CGRect, resources: Data) throws -> Data {
        var contents: CGPDFStreamRef?, format = CGPDFDataFormat.raw
        guard CGPDFDictionaryGetStream(page, "Contents", &contents), let contents,
              let data = CGPDFStreamCopyData(contents, &format), format == .raw else { throw Failure.unsupported }
        let box = [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].map {
            String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), Double($0))
        }.joined(separator: " ")
        var attributes = Data("/Type /XObject /Subtype /Form /BBox [\(box)] /Resources ".utf8)
        attributes.append(resources)
        return stream(data as Data, attributes: attributes)
    }

    private static func stream(_ contents: Data, attributes: Data = Data()) -> Data {
        var output = Data("<< /Length \(contents.count) ".utf8)
        output.append(attributes)
        output.append(Data(" >>\nstream\n".utf8))
        output.append(contents)
        output.append(Data("\nendstream".utf8))
        return output
    }

    private static func resourcesForPage(_ page: Reference, in file: File) throws -> Value? {
        var parent: Reference? = page
        var visited = Set<Reference>()
        while let current = parent {
            guard visited.count < 64, visited.insert(current).inserted else { throw Failure.unsupported }
            let object = try file.object(current)
            if let value = object["Resources"] { return try file.resolved(value) }
            parent = object["Parent"]?.reference
        }
        return nil
    }

    private static func dictionaryAdding(_ name: String, value: Data, to base: Value?, in file: File) throws -> Data {
        if let base { guard case .dictionary = base.kind else { throw Failure.unsupported } }
        var output = Data("<< ".utf8)
        for entry in base?.entries ?? [] where entry.name != name {
            output.append(contentsOf: file.bytes[entry.range])
            output.append(32)
        }
        output.append(Data("/\(name) ".utf8))
        output.append(value)
        output.append(Data(" >>".utf8))
        return output
    }

    private static func contentReferences(_ content: Value?, in file: File) throws -> [Reference] {
        guard let content else { return [] }
        if let array = try file.resolved(content).array {
            return try array.map {
                guard let reference = $0.reference else { throw Failure.unsupported }
                return reference
            }
        }
        guard let reference = content.reference else { throw Failure.unsupported }
        return [reference]
    }

    /// Transplant only fonts and other resources used by the text form.
    private struct Imports {
        let file: File
        var next: Int
        var objects: [Reference: Data] = [:]
        var remapped: [Reference: Reference] = [:]

        private mutating func reserve() -> Reference {
            defer { next += 1 }
            return Reference(object: next, generation: 0)
        }

        mutating func add(_ data: Data) -> Reference {
            let reference = reserve()
            objects[reference] = data
            return reference
        }

        mutating func rewrite(_ value: Value, range: Range<Int>) throws -> Data {
            var references: [(Range<Int>, Reference)] = []
            Self.collect(value, into: &references)
            var output = Data()
            var start = range.lowerBound
            for (bounds, source) in references {
                output.append(contentsOf: file.bytes[start..<bounds.lowerBound])
                let destination = try importObject(source)
                output.append(Data(destination.pdf.utf8))
                start = bounds.upperBound
            }
            output.append(contentsOf: file.bytes[start..<range.upperBound])
            return output
        }

        private mutating func importObject(_ source: Reference) throws -> Reference {
            if let reference = remapped[source] { return reference }
            try Task.checkCancellation()
            let target = reserve()
            remapped[source] = target
            let object = try file.object(source)
            let range = try file.bodyRange(object)
            let body = try rewrite(object, range: range)
            objects[target] = body
            return target
        }

        private static func collect(_ value: Value, into references: inout [(Range<Int>, Reference)]) {
            switch value.kind {
            case .reference(let reference): references.append((value.range, reference))
            case .array(let array): for child in array { collect(child, into: &references) }
            case .dictionary(let entries): for child in entries { collect(child.value, into: &references) }
            default: break
            }
        }
    }
}

private extension PDFReplyWriter.Reference {
    var pdf: String { "\(object) \(generation) R" }
}
