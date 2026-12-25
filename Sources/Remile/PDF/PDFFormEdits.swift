import PDFKit

/// Track live widget values without serialising the document while the user types.
final class PDFFormEdits {
    private struct Value: Equatable {
        let text: String?
        let state: PDFWidgetCellState
        init(_ annotation: PDFAnnotation) {
            text = annotation.widgetStringValue
            state = annotation.buttonWidgetState
        }
    }
    private var fields: [(annotation: PDFAnnotation, baseline: Value)] = []
    private var observations: [NSKeyValueObservation] = []
    var hasFields: Bool { !fields.isEmpty }
    var hasChanges: Bool { fields.contains { Value($0.annotation) != $0.baseline } }
    var changedWidgets: Set<ObjectIdentifier> {
        Set(fields.compactMap { Value($0.annotation) == $0.baseline ? nil : ObjectIdentifier($0.annotation) })
    }

    func attach(_ document: PDFDocument?, changed: @escaping () -> Void) {
        observations = []; fields = []
        guard let document, !document.isLocked, let catalog = document.documentRef?.catalog else { return }
        var form: CGPDFDictionaryRef?, roots: CGPDFArrayRef?
        guard CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form,
              CGPDFDictionaryGetArray(form, "Fields", &roots), let roots, CGPDFArrayGetCount(roots) > 0 else { return }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            for field in page.annotations where field.type == "Widget" && field.widgetFieldType != .signature {
                fields.append((field, Value(field)))
                observations.append(field.observe(\.widgetStringValue, options: [.old, .new]) { _, change in
                    if change.oldValue != change.newValue { changed() }
                })
                if field.widgetFieldType == .button {
                    observations.append(field.observe(\.buttonWidgetState, options: [.old, .new]) { _, change in
                        if change.oldValue != change.newValue { changed() }
                    })
                }
            }
        }
    }
    func committed() { fields = fields.map { ($0.annotation, Value($0.annotation)) } }
}

/// PDFKit can draw the updated widget while leaving the portable field state inconsistent.
struct PDFWidgetCompatibility {
    typealias Reference = PDFReplyWriter.Reference
    typealias Value = PDFReplyWriter.Value
    let file: PDFReplyWriter.File
    private var patches: [Reference: [String: String]] = [:]
    private var appearances: [Reference: Data] = [:]

    init(file: PDFReplyWriter.File) { self.file = file }

    mutating func update(_ annotation: PDFAnnotation, at ref: Reference, widget: Value, edited: Bool) throws {
        if annotation.widgetFieldType == .button, annotation.widgetControlType == .checkBoxControl {
            if !edited && (annotation.buttonWidgetStateString.isEmpty || annotation.buttonWidgetStateString == "Off") { return }
            try updateCheckbox(annotation, at: ref, widget: widget)
        } else if annotation.widgetFieldType == .choice {
            try updateChoice(annotation, at: ref, widget: widget)
        }
    }

    func serialized() throws -> Data {
        try PDFReplyWriter.replacingDictionaries(file, patches: patches, objects: appearances)
    }

    private func field(for ref: Reference, widget: Value) throws -> (Reference, Value) {
        var current = (ref, widget)
        var visited: Set<Reference> = [ref]
        while let parent = current.1["Parent"]?.reference {
            guard visited.count < 64, visited.insert(parent).inserted else { throw PDFReplyWriter.Failure.unsupported }
            current = (parent, try file.object(parent))
            if current.1["FT"] != nil || current.1["V"] != nil { break }
        }
        return current
    }

    private mutating func updateCheckbox(_ annotation: PDFAnnotation, at ref: Reference, widget: Value) throws {
        let on = annotation.buttonWidgetStateString
        guard !on.isEmpty, on != "Off" else { throw PDFReplyWriter.Failure.unsupported }
        let state = annotation.buttonWidgetState == .onState ? on : "Off"
        let (fieldRef, field) = try field(for: ref, widget: widget)
        let appearance = try widget["AP"].map(file.resolved)
        if let value = appearance?["N"], field["V"]?.name == state, widget["AS"]?.name == state,
           widget["V"] == nil || widget["V"]?.name == state {
            let normal = try file.resolved(value)
            if normal["Off"]?.reference != nil, normal[on]?.reference != nil { return }
        }
        patches[fieldRef, default: [:]]["V"] = Self.pdfName(state)
        if widget["V"] != nil { patches[ref, default: [:]]["V"] = Self.pdfName(state) }
        patches[ref, default: [:]]["AS"] = Self.pdfName(state)

        var normal: [String: Reference] = [:]
        // PDFKit may replace /N with a single stream but keep named states in /D or /R.
        for key in ["R", "D", "N"] {
            guard let value = appearance?[key] else { continue }
            let dictionary = try file.resolved(value)
            for name in ["Off", on] {
                if let ref = dictionary[name]?.reference { normal[name] = ref }
            }
            if key == "N", dictionary["Subtype"]?.name == "Form", let reference = value.reference {
                normal[state] = reference
            }
        }
        if normal["Off"] == nil { normal["Off"] = makeAppearance(checked: false) }
        if normal[on] == nil { normal[on] = makeAppearance(checked: true) }
        let otherEntries = appearance?.entries.filter { $0.name != "N" }.map { String(decoding: file.bytes[$0.range], as: UTF8.self) } ?? []
        func reference(_ name: String) -> String {
            let ref = normal[name]!
            return "\(ref.object) \(ref.generation) R"
        }
        let states = "/N << /Off \(reference("Off")) \(Self.pdfName(on)) \(reference(on)) >>"
        patches[ref, default: [:]]["AP"] = "<< " + ([states] + otherEntries).joined(separator: " ") + " >>"
    }

    private mutating func updateChoice(_ annotation: PDFAnnotation, at ref: Reference, widget: Value) throws {
        let (fieldRef, field) = try field(for: ref, widget: widget)
        let flags = (field["Ff"] ?? widget["Ff"])?.integer ?? 0
        guard flags & (1 << 21) == 0, field["I"] != nil || widget["I"] != nil else { return }
        let choices = annotation.choices ?? []
        let values = annotation.values ?? choices
        let selected = annotation.widgetStringValue ?? ""
        let candidates = values.indices.filter { values[$0] == selected }
        let existing = (field["I"] ?? widget["I"])?.array?.first?.integer
        let index = existing.flatMap { candidates.contains($0) ? $0 : nil } ?? candidates.first ?? choices.firstIndex(of: selected)
        let indices = index.map { "[\($0)]" } ?? "[]"
        let expected = index.map { [$0] } ?? []
        if let value = field["I"], try file.resolved(value).array?.compactMap(\.integer) != expected {
            patches[fieldRef, default: [:]]["I"] = indices
        }
        if let value = widget["I"], try file.resolved(value).array?.compactMap(\.integer) != expected {
            patches[ref, default: [:]]["I"] = indices
        }
    }

    private mutating func makeAppearance(checked: Bool) -> Reference {
        let reference = Reference(object: file.trailer["Size"]!.integer! + appearances.count, generation: 0)
        var stream = "q 0 G .06 w .05 .05 .9 .9 re S"
        if checked { stream += " .10 w .20 .48 m .40 .25 l .79 .77 l S" }
        stream += " Q"
        appearances[reference] = Data("<< /Type /XObject /Subtype /Form /BBox [0 0 1 1] /Resources << >> /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream".utf8)
        return reference
    }

    private static func pdfName(_ name: String) -> String {
        "/" + name.utf8.map { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                ? String(UnicodeScalar(byte)) : String(format: "#%02X", byte)
        }.joined()
    }
}
