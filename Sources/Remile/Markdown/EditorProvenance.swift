import Foundation

/// Keep review marks attached to revised passages and shift surrounding marks.
enum EditorProvenance {
    /// Follow a unique short context through external edits without a whole-document diff.
    static func anchoredSelection(_ selection: NSRange, before: String, after: String) -> NSRange {
        let old = before as NSString, new = after as NSString
        let location = min(selection.location, new.length)
        var fallback = NSRange(location: location, length: min(selection.length, new.length - location))
        if Range(fallback, in: after) == nil {
            fallback = new.rangeOfComposedCharacterSequences(for: fallback)
            if selection.length == 0 { fallback.length = 0 }
        }
        func unchangedSelection() -> NSRange {
            let edit = change(before: before, after: after)
            if NSMaxRange(edit.removed) <= selection.location {
                let shifted = NSRange(location: selection.location + edit.inserted.length - edit.removed.length,
                                      length: selection.length)
                if Range(shifted, in: after) != nil { return shifted }
            } else if NSMaxRange(selection) <= edit.removed.location, Range(selection, in: after) != nil {
                return selection
            }
            return fallback
        }
        let context = 64, selectionLimit = 256
        guard old.length > 0, selection.location <= old.length,
              selection.length <= min(selectionLimit, old.length - selection.location) else { return fallback }
        let start = max(0, selection.location - context)
        let end = min(old.length, NSMaxRange(selection) + context)
        let range = old.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        let anchor = old.substring(with: range)
        let match = new.range(of: anchor, options: .literal)
        guard match.location != NSNotFound else { return unchangedSelection() }
        let remaining = NSRange(location: match.location + 1, length: new.length - match.location - 1)
        guard new.range(of: anchor, options: .literal, range: remaining).location == NSNotFound else { return fallback }
        return NSRange(location: match.location + selection.location - range.location, length: selection.length)
    }
    static func change(before: String, after: String) -> (removed: NSRange, inserted: NSRange) {
        let a = Array(before.utf16), b = Array(after.utf16)
        var head = 0, tail = 0
        while head < min(a.count, b.count), a[head] == b[head] { head += 1 }
        while tail < min(a.count, b.count) - head, a[a.count - tail - 1] == b[b.count - tail - 1] { tail += 1 }
        return (NSRange(location: head, length: a.count - head - tail), NSRange(location: head, length: b.count - head - tail))
    }
    static func highlight(before: String, after: String) -> NSRange {
        guard before != after else { return NSRange(location: 0, length: 0) }
        return highlight(after: after, inserted: change(before: before, after: after).inserted)
    }
    private static func highlight(after: String, inserted: NSRange) -> NSRange {
        if inserted.length > 0 || after.isEmpty { return inserted }
        let raw = after as NSString, anchor = min(inserted.location, raw.length - 1)
        let pattern = try? NSRegularExpression(pattern: #"\\[A-Za-z@]+|[\p{L}\p{N}_]+"#)
        if let word = pattern?.matches(in: after, range: NSRange(location: 0, length: raw.length)).map(\.range).first(where: { anchor >= $0.location && anchor <= NSMaxRange($0) }) { return word }
        return raw.rangeOfComposedCharacterSequence(at: anchor)
    }
    private static func highlights(before: String, after: String) -> [NSRange] {
        let edit = change(before: before, after: after)
        // Bound the cost of finding separate changes in a bulk edit.
        guard (1...2048).contains(edit.removed.length), (1...2048).contains(edit.inserted.length) else {
            return [highlight(after: after, inserted: edit.inserted)]
        }
        let removed = Array(before.utf16.dropFirst(edit.removed.location).prefix(edit.removed.length))
        let inserted = Array(after.utf16.dropFirst(edit.inserted.location).prefix(edit.inserted.length))
        let changes = inserted.difference(from: removed).insertions.compactMap { change -> NSRange? in
            guard case .insert(let offset, _, _) = change else { return nil }
            return NSRange(location: edit.inserted.location + offset, length: 1)
        }
        return changes.isEmpty ? [highlight(after: after, inserted: edit.inserted)] : changes
    }
    struct Tracker {
        private(set) var ranges: [NSRange]
        private var lastBefore: [NSRange] = []
        private var transitioned = false
        private var undo: (before: String, after: String, beforeBytes: Int, afterBytes: Int, ranges: [NSRange])?
        init(ranges: [NSRange] = []) { self.ranges = ranges }
        mutating func transition(before: String, after: String, preserveUnchanged: Bool = false) {
            if let undo, before.utf8.count == undo.afterBytes, after.utf8.count == undo.beforeBytes,
               undo.after == SourceDigest.sha256(before), undo.before == SourceDigest.sha256(after) {
                ranges = undo.ranges; self.undo = nil
            } else {
                lastBefore = ranges
                if !ranges.isEmpty {
                    if preserveUnchanged {
                        ranges = EditorEditMarks.Snapshot(source: before, ranges: ranges).restore(in: after)
                    } else { ranges = EditorProvenance.rebase(ranges, before: before, after: after) }
                }
            }
            transitioned = true
        }
        mutating func mark(before: String, after: String) {
            guard before != after else { return }
            let first = SourceDigest.sha256(before), second = SourceDigest.sha256(after)
            undo = (first, second, before.utf8.count, after.utf8.count, transitioned ? lastBefore : ranges)
            transitioned = false
            ranges = EditorProvenance.merged(ranges + EditorProvenance.highlights(before: before, after: after))
        }
    }
    static func merged(_ ranges: [NSRange]) -> [NSRange] {
        var result: [NSRange] = []
        for range in ranges.filter({ $0.length > 0 }).sorted(by: { $0.location < $1.location }) {
            if let last = result.last, NSMaxRange(last) >= range.location { result[result.count - 1] = NSUnionRange(last, range) }
            else { result.append(range) }
        }
        return Array(result.suffix(256))
    }
    static func rebase(_ ranges: [NSRange], before: String, after: String) -> [NSRange] {
        let edit = change(before: before, after: after), start = edit.removed.location, end = NSMaxRange(edit.removed)
        let shift = edit.inserted.length - edit.removed.length
        let line = (before as NSString).lineRange(for: NSRange(location: start, length: 0))
        let inheritsMark = ranges.contains { range in
            if edit.removed.length == 0 { return false }
            let contained = range.location <= start && end <= NSMaxRange(range)
            return contained || (end <= NSMaxRange(line) && NSIntersectionRange(range, edit.removed).length > 0)
        }
        let surviving = ranges.flatMap { range -> [NSRange] in
            var kept: [NSRange] = []
            if range.location < start { kept.append(NSRange(location: range.location, length: min(NSMaxRange(range), start) - range.location)) }
            if NSMaxRange(range) > end { let right = max(range.location, end); kept.append(NSRange(location: right + shift, length: NSMaxRange(range) - right)) }
            return kept
        }
        return merged(inheritsMark ? surviving + [edit.inserted] : surviving)
    }
}
