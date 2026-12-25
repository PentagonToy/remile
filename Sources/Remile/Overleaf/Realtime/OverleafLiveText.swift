import Foundation

/// Apply validated Overleaf operations at UTF-16 offsets.
enum OverleafLiveText {
    static func applying(_ ops: [OverleafLiveWire.JSON], to text: String) throws -> String {
        guard ops.count <= 10_000 else { throw OverleafLiveWire.Failure.protocolMismatch }
        var value = text
        for op in ops {
            guard let offset = op["p"].integer, offset >= 0, offset <= value.utf16.count else { throw OverleafLiveWire.Failure.protocolMismatch }
            let deleted = op["d"].string, inserted = op["i"].string, comment = op["c"].string
            guard [deleted, inserted, comment].compactMap({ $0 }).count == 1 else { throw OverleafLiveWire.Failure.protocolMismatch }
            let length = (deleted ?? comment)?.utf16.count ?? 0
            let units = value as NSString
            func boundary(_ index: Int) -> Bool {
                index == 0 || index == units.length || !((0xD800...0xDBFF).contains(units.character(at: index - 1)) && (0xDC00...0xDFFF).contains(units.character(at: index)))
            }
            guard length <= value.utf16.count - offset,
                  boundary(offset), boundary(offset + length),
                  let range = Range(NSRange(location: offset, length: length), in: value) else { throw OverleafLiveWire.Failure.protocolMismatch }
            if let expected = deleted ?? comment, !SourceDigest.same(String(value[range]), expected) { throw OverleafLiveWire.Failure.protocolMismatch }
            if comment != nil { continue }
            value.replaceSubrange(range, with: inserted ?? "")
            try OverleafSource.validate(value)
        }
        return value
    }
}
