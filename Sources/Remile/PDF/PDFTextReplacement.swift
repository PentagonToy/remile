import AppKit
import PDFKit

/// Replaces a single text run in an ordinary PDF using its existing embedded font and text position.
enum PDFTextReplacement {
    struct Selection: Sendable {
        let pageIndex: Int
        let range: NSRange
        let text: String
    }

    enum Failure: LocalizedError {
        case selection, format, font, width, changed

        var errorDescription: String? {
            switch self {
            case .selection: return "Select text within one line."
            case .format: return "Can’t replace the selected text."
            case .font: return "Some characters aren’t available in the PDF font."
            case .width: return "The new text is too wide."
            case .changed: return "The selection or PDF changed before the replacement was ready."
            }
        }
    }

    static func canReplace(in document: PDFDocument) -> Bool {
        !document.isLocked && !document.isEncrypted && document.allowsCopying && document.allowsDocumentChanges
            && !PDFEditing.hasDigitalSignature(document)
    }

    @MainActor static func selection(from selection: PDFSelection, in document: PDFDocument) throws -> Selection {
        guard selection.pages.count == 1, let page = selection.pages.first, page.document === document,
              selection.numberOfTextRanges(on: page) == 1,
              let source = page.string else { throw Failure.selection }
        let captured = selection.range(at: 0, on: page)
        let text = source as NSString
        guard captured.location >= 0, captured.location < text.length, captured.length > 0,
              captured.length <= text.length - captured.location else { throw Failure.selection }
        // PDFKit can include the following line break in a full-line selection's range.
        let selected = text.substring(with: captured).trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...1024).contains(selected.utf16.count), !selected.contains(where: \.isNewline),
              selected == selection.string?.trimmingCharacters(in: .whitespacesAndNewlines) else { throw Failure.selection }
        let range = text.range(of: selected, options: .literal, range: captured)
        guard range.location != NSNotFound else { throw Failure.selection }
        return Selection(pageIndex: document.index(for: page), range: range, text: selected)
    }

    struct Prepared: Sendable {
        fileprivate let output: OutputPlan
        fileprivate let contents: Data
        fileprivate let run: Run
        fileprivate let selection: Selection
        fileprivate let original: String
        fileprivate let pageCount: Int

        var sourceData: Data { output.bytes }

        func replace(with replacement: String) throws -> Data {
            try PDFTextReplacement.replace(self, with: replacement)
        }
    }

    static func prepare(in data: Data, selection: Selection) throws -> Prepared {
        guard data.count <= 64 * 1024 * 1024,
              let document = PDFDocument(data: data), canReplace(in: document),
              (0..<document.pageCount).contains(selection.pageIndex),
              let page = document.page(at: selection.pageIndex), let pageRef = page.pageRef,
              let original = page.string else { throw Failure.format }
        try PDFEditing.validate(document, assembly: true)
        let occurrence = try occurrence(of: selection, on: original as NSString)
        do {
            let file = try PDFReplyWriter.File(data)
            let pages = try file.pages()
            guard pages.indices.contains(selection.pageIndex),
                  let contents = try file.object(pages[selection.pageIndex])["Contents"],
                  let reference = contents.reference ?? contents.array?.only?.reference,
                  let dictionary = pageRef.dictionary else { throw Failure.format }
            let decoded = try contentsData(in: dictionary)
            let run = try locateRun(in: decoded, dictionary: dictionary, text: selection.text, occurrence: occurrence)
            let output = try outputPlan(for: file, stream: reference)
            return Prepared(output: output, contents: decoded, run: run, selection: selection,
                            original: original, pageCount: document.pageCount)
        } catch is PDFReplyWriter.Failure {
            throw Failure.format
        }
    }

    private static func replace(_ prepared: Prepared, with replacement: String) throws -> Data {
        guard replacement.utf16.count <= 1024,
              replacement.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { throw Failure.width }
        if replacement == prepared.selection.text { return prepared.sourceData }
        var contents = prepared.contents
        contents.replaceSubrange(prepared.run.command, with: try revisedRun(prepared.run, replacement: replacement))
        let updated = try rewrite(prepared.output, contents: contents)
        let expected = (prepared.original as NSString).replacingCharacters(in: prepared.selection.range, with: replacement)
        guard let reopened = PDFDocument(data: updated), reopened.pageCount == prepared.pageCount,
              let saved = reopened.page(at: prepared.selection.pageIndex),
              normalise(saved.string ?? "") == normalise(expected) else { throw Failure.format }
        return updated
    }

    private typealias Value = PDFReplyWriter.Value
    private typealias Reference = PDFReplyWriter.Reference

    private struct Occurrence {
        let index: Int
        let count: Int
    }

    private static func occurrence(of selection: Selection, on page: NSString) throws -> Occurrence {
        guard !selection.text.isEmpty else { throw Failure.selection }
        var index: Int?, count = 0, offset = 0
        while offset < page.length {
            let range = page.range(of: selection.text, options: .literal,
                                   range: NSRange(location: offset, length: page.length - offset))
            guard range.location != NSNotFound else { break }
            if range == selection.range { index = count }
            count += 1
            offset = NSMaxRange(range)
        }
        guard let index else { throw Failure.selection }
        return Occurrence(index: index, count: count)
    }

    fileprivate struct Typeface: Sendable {
        let encoding: String.Encoding
        let first: Int
        let widths: [Double]

        init?(_ dictionary: CGPDFDictionaryRef) {
            var name: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dictionary, "Encoding", &name), let name else { return nil }
            switch String(cString: name) {
            case "MacRomanEncoding": encoding = .macOSRoman
            case "WinAnsiEncoding": encoding = .windowsCP1252
            default: return nil
            }
            var subtype: UnsafePointer<CChar>?, first: CGPDFInteger = 0, array: CGPDFArrayRef?
            guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype,
                  ["TrueType", "Type1"].contains(String(cString: subtype)),
                  CGPDFDictionaryGetInteger(dictionary, "FirstChar", &first), (0...255).contains(first),
                  CGPDFDictionaryGetArray(dictionary, "Widths", &array), let array,
                  (1...(256 - first)).contains(CGPDFArrayGetCount(array)) else { return nil }
            self.first = first
            var widths: [Double] = []
            for index in 0..<CGPDFArrayGetCount(array) {
                var value: CGPDFReal = 0
                guard CGPDFArrayGetNumber(array, index, &value), value.isFinite else { return nil }
                widths.append(Double(value))
            }
            self.widths = widths
        }

        func advance(_ bytes: Data, style: Style) throws -> Double {
            var total = 0.0
            for byte in bytes {
                let index = Int(byte) - first
                guard widths.indices.contains(index), widths[index] > 0 else { throw Failure.font }
                total += widths[index] + 1000 * (style.characterSpace + (byte == 32 ? style.wordSpace : 0)) / style.size
            }
            return total
        }
    }

    fileprivate struct Style: Sendable {
        var font: String?
        var size = 0.0
        var characterSpace = 0.0
        var wordSpace = 0.0
    }

    fileprivate enum Part: Sendable {
        case glyphs(Data)
        case spacing(Double)

        var pdf: String {
            switch self {
            case .glyphs(let data): return "<" + data.map { String(format: "%02X", $0) }.joined() + ">"
            case .spacing(let value): return String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value)
            }
        }
    }

    fileprivate struct Run: Sendable {
        let command: Range<Int>
        let font: Typeface
        let style: Style
        let head: [Part]
        let tail: [Part]
        let advance: Double
    }

    private static func locateRun(in contents: Data, dictionary: CGPDFDictionaryRef,
                                  text: String, occurrence: Occurrence) throws -> Run {
        guard contents.count <= 8 * 1024 * 1024, let fontResources = fonts(in: dictionary) else { throw Failure.format }
        var parser = PDFReplyWriter.Parser(bytes: contents, index: 0)
        var operands: [Value] = [], style = Style(), stack: [Style] = []
        var inText = false, matches = 0
        var edit: Run?
        while true {
            try Task.checkCancellation()
            parser.whitespace()
            if parser.index == contents.count { break }
            let value = try parser.value()
            guard case .atom(let command) = value.kind, value.number == nil, !["string", "hex", "true", "false", "null"].contains(command) else {
                operands.append(value)
                guard operands.count <= 64 else { throw Failure.format }
                continue
            }
            switch command {
            case "BI": throw Failure.format
            case "q": stack.append(style)
            case "Q": if let saved = stack.popLast() { style = saved }
            case "BT": inText = true
            case "ET": inText = false
            case "Tf":
                style.font = operands.first?.name
                style.size = operands.last?.number ?? 0
            case "Tc": style.characterSpace = operands.last?.number ?? 0
            case "Tw": style.wordSpace = operands.last?.number ?? 0
            case "Tj", "TJ":
                if inText, style.size.isFinite, style.size > 0, let fontName = style.font,
                   let operand = operands.only, let font = font(named: fontName, in: fontResources),
                   let selected = text.data(using: font.encoding), !selected.isEmpty {
                    let parts = try (operand.array ?? [operand]).map { value -> Part in
                        if let spacing = value.number, spacing.isFinite { return .spacing(spacing) }
                        return .glyphs(try glyphs(contents[value.range]))
                    }
                    var joined = Data()
                    for case .glyphs(let bytes) in parts { joined.append(bytes) }
                    var start = 0
                    while let range = joined.range(of: selected, in: start..<joined.count) {
                        if matches == occurrence.index {
                            edit = try prepareRun(parts, range: range, command: operand.range.lowerBound..<value.range.upperBound,
                                                  font: font, style: style, selected: selected)
                        }
                        matches += 1
                        start = range.upperBound
                    }
                }
            default: break
            }
            operands.removeAll(keepingCapacity: true)
        }
        guard let edit, matches == occurrence.count else { throw Failure.format }
        return edit
    }

    private static func prepareRun(_ parts: [Part], range: Range<Int>, command: Range<Int>, font: Typeface,
                                   style: Style, selected: Data) throws -> Run {
        var head: [Part] = [], tail: [Part] = []
        var offset = 0, internalSpacing = 0.0
        for part in parts {
            switch part {
            case .spacing(let value):
                if offset <= range.lowerBound { head.append(part) }
                else if offset >= range.upperBound { tail.append(part) }
                else { internalSpacing += value }
            case .glyphs(let bytes):
                let headCount = min(bytes.count, max(0, range.lowerBound - offset))
                let tailCount = min(bytes.count, max(0, offset + bytes.count - range.upperBound))
                if headCount > 0 { head.append(.glyphs(Data(bytes.prefix(headCount)))) }
                if tailCount > 0 { tail.append(.glyphs(Data(bytes.suffix(tailCount)))) }
                offset += bytes.count
            }
        }
        let removed = try font.advance(selected, style: style) - internalSpacing
        guard removed.isFinite, removed >= 0 else { throw Failure.format }
        return Run(command: command, font: font, style: style, head: head, tail: tail, advance: removed)
    }

    private static func revisedRun(_ run: Run, replacement: String) throws -> Data {
        guard let inserted = replacement.data(using: run.font.encoding) else { throw Failure.font }
        let advance = try run.font.advance(inserted, style: run.style)
        guard advance.isFinite, advance <= run.advance + 1 else { throw Failure.width }
        var head = run.head, tail = run.tail
        if !inserted.isEmpty { head.append(.glyphs(inserted)) }
        if run.advance != advance {
            // Put the width difference at a word break so adjacent punctuation stays attached.
            let adjustment = Part.spacing(advance - run.advance)
            if let index = tail.firstIndex(where: { if case .glyphs(let bytes) = $0 { return bytes.contains(32) }; return false }),
               case .glyphs(let bytes) = tail[index], let space = bytes.firstIndex(of: 32) {
                var parts: [Part] = [.glyphs(Data(bytes[...space])), adjustment]
                if space + 1 < bytes.endIndex { parts.append(.glyphs(Data(bytes[(space + 1)...]))) }
                tail.replaceSubrange(index...index, with: parts)
            } else {
                head.append(adjustment)
            }
        }
        let line = (head + tail).map(\.pdf).joined(separator: " ")
        return Data("[\(line)] TJ".utf8)
    }

    private static func glyphs(_ value: Data.SubSequence) throws -> Data {
        guard let kind = value.first, value.count >= 2 else { throw Failure.format }
        let bytes = Array(value.dropFirst().dropLast())
        var decoded = Data()
        if kind == 60 {
            var digits = bytes.filter { ![0, 9, 10, 12, 13, 32].contains($0) }
            if !digits.count.isMultiple(of: 2) { digits.append(48) }
            for index in stride(from: 0, to: digits.count, by: 2) {
                guard let byte = UInt8(String(decoding: digits[index..<(index + 2)], as: UTF8.self), radix: 16) else { throw Failure.format }
                decoded.append(byte)
            }
            return decoded
        }
        guard kind == 40 else { throw Failure.format }
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if byte != 92 { decoded.append(byte); continue }
            guard index < bytes.count else { throw Failure.format }
            let escaped = bytes[index]
            index += 1
            switch escaped {
            case 10: continue
            case 13:
                if index < bytes.count && bytes[index] == 10 { index += 1 }
            case 48...55:
                var octal = Int(escaped - 48)
                for _ in 0..<2 {
                    guard index < bytes.count, (48...55).contains(bytes[index]) else { break }
                    octal = octal * 8 + Int(bytes[index] - 48)
                    index += 1
                }
                decoded.append(UInt8(truncatingIfNeeded: octal))
            case 110: decoded.append(10)
            case 114: decoded.append(13)
            case 116: decoded.append(9)
            case 98: decoded.append(8)
            case 102: decoded.append(12)
            default: decoded.append(escaped)
            }
        }
        return decoded
    }

    private static func fonts(in page: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        var dictionary = page
        for _ in 0..<64 {
            var resources: CGPDFDictionaryRef?, fonts: CGPDFDictionaryRef?, parent: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources {
                return CGPDFDictionaryGetDictionary(resources, "Font", &fonts) ? fonts : nil
            }
            guard CGPDFDictionaryGetDictionary(dictionary, "Parent", &parent), let parent else { return nil }
            dictionary = parent
        }
        return nil
    }

    private static func font(named name: String, in fonts: CGPDFDictionaryRef) -> Typeface? {
        var dictionary: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(fonts, name, &dictionary), let dictionary else { return nil }
        return Typeface(dictionary)
    }

    private static func contentsData(in page: CGPDFDictionaryRef) throws -> Data {
        var stream: CGPDFStreamRef?, array: CGPDFArrayRef?
        if !CGPDFDictionaryGetStream(page, "Contents", &stream) {
            guard CGPDFDictionaryGetArray(page, "Contents", &array), let array,
                  CGPDFArrayGetCount(array) == 1, CGPDFArrayGetStream(array, 0, &stream) else { throw Failure.format }
        }
        var format = CGPDFDataFormat.raw
        guard let stream, let data = CGPDFStreamCopyData(stream, &format), format == .raw else { throw Failure.format }
        return data as Data
    }

    private static func normalise(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    fileprivate struct OutputPlan: Sendable {
        let bytes: Data
        let headerEnd: Int
        let size: Int
        let stream: PDFReplyWriter.Reference
        let bodies: [(reference: PDFReplyWriter.Reference, range: Range<Int>)]
        let trailer: [Range<Int>]
    }

    private static func outputPlan(for file: PDFReplyWriter.File, stream: Reference) throws -> OutputPlan {
        guard let size = file.trailer["Size"]?.integer, size <= 100_000,
              let headerEnd = file.bytes.prefix(16).firstIndex(where: { $0 == 10 || $0 == 13 }),
              file.bytes.starts(with: Data("%PDF-".utf8)), file.offsets[stream] != nil else { throw Failure.format }
        var inbound = 0
        var bodies: [(reference: Reference, range: Range<Int>)] = []
        bodies.reserveCapacity(file.offsets.count)
        for reference in file.offsets.keys.sorted(by: { $0.object < $1.object }) {
            try Task.checkCancellation()
            let value = try file.object(reference)
            inbound += references(to: stream, in: value)
            if reference == stream, !value.entries.allSatisfy({ ["Length", "Filter", "DecodeParms"].contains($0.name) }) {
                throw Failure.format
            }
            bodies.append((reference, try file.bodyRange(value)))
        }
        guard inbound == 1, references(to: stream, in: file.trailer) == 0 else { throw Failure.format }
        let trailer = file.trailer.entries.filter { !["Prev", "XRefStm", "Size"].contains($0.name) }.map(\.range)
        return OutputPlan(bytes: file.bytes, headerEnd: headerEnd, size: size, stream: stream, bodies: bodies, trailer: trailer)
    }

    /// Write only live objects so the old content stream does not survive in the edited PDF.
    private static func rewrite(_ plan: OutputPlan, contents: Data) throws -> Data {
        var output = Data(plan.bytes[..<plan.headerEnd])
        output.append(contentsOf: [10, 37, 226, 227, 207, 211, 10])
        var offsets: [Int: (offset: Int, generation: Int)] = [:]
        offsets.reserveCapacity(plan.bodies.count)
        for (reference, range) in plan.bodies {
            try Task.checkCancellation()
            offsets[reference.object] = (output.count, reference.generation)
            output.append(Data("\(reference.object) \(reference.generation) obj\n".utf8))
            if reference == plan.stream {
                output.append(Data("<< /Length \(contents.count) >>\nstream\n".utf8))
                output.append(contents)
                output.append(Data("\nendstream".utf8))
            } else {
                output.append(contentsOf: plan.bytes[range])
            }
            output.append(Data("\nendobj\n".utf8))
        }
        let xref = output.count
        output.append(Data("xref\n0 \(plan.size)\n0000000000 65535 f \n".utf8))
        for index in 1..<plan.size {
            if let entry = offsets[index] {
                output.append(Data(String(format: "%010lld %05d n \n", entry.offset, entry.generation).utf8))
            } else { output.append(Data("0000000000 00000 f \n".utf8)) }
        }
        output.append(Data("trailer\n<< ".utf8))
        for range in plan.trailer {
            output.append(contentsOf: plan.bytes[range])
            output.append(32)
        }
        output.append(Data("/Size \(plan.size) >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return output
    }

    private static func references(to target: Reference, in value: Value) -> Int {
        switch value.kind {
        case .reference(let reference): return reference == target ? 1 : 0
        case .array(let array): return array.reduce(0) { $0 + references(to: target, in: $1) }
        case .dictionary(let entries): return entries.reduce(0) { $0 + references(to: target, in: $1.value) }
        default: return 0
        }
    }

}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
