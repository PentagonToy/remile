import Foundation

/// Only offer individual choices for unambiguous markers in the private Git merge.
struct OverleafConflictPlan: Sendable {
    struct Hunk: Identifiable, Sendable {
        let id: Int
        let local: String
        let remote: String
        let context: String
    }

    let hunks: [Hunk]
    private let unchanged: [String]

    init?(merged: String, local: String, remote: String, head: String) {
        let markers = ["<<<<<<<", "=======", ">>>>>>>", "|||||||"]
        func marker(_ line: Substring) -> Bool { markers.contains { line.hasPrefix($0) } }
        for source in [local, remote] {
            guard !source.isEmpty, source != "Binary file",
                  !source.split(whereSeparator: \.isNewline).contains(where: marker) else { return nil }
        }
        var hunks = [Hunk](), unchanged = [String]()
        var start = merged.startIndex
        var ours: String?
        var inside = false
        var cursor = start
        while cursor < merged.endIndex {
            let end = merged[cursor...].firstIndex(where: \.isNewline) ?? merged.endIndex
            let line = merged[cursor..<end]
            let next = end == merged.endIndex ? end : merged.index(after: end)
            if marker(line) {
                guard end != merged.endIndex else { return nil }
                let block = String(merged[start..<cursor])
                if line == "<<<<<<< HEAD", !inside {
                    unchanged.append(block)
                    inside = true
                } else if line == "=======", inside, ours == nil {
                    ours = block
                } else if line == ">>>>>>> " + head, inside, let localBlock = ours {
                    guard hunks.count < 256 else { return nil }
                    let context = unchanged.last?.split(whereSeparator: \.isNewline).last ?? ""
                    hunks.append(Hunk(id: hunks.count, local: localBlock, remote: block, context: String(context)))
                    ours = nil
                    inside = false
                } else { return nil }
                start = next
            }
            cursor = next
        }
        guard !inside, !hunks.isEmpty else { return nil }
        // Git inserts a line break before a closing marker at an unterminated EOF.
        if start == merged.endIndex, local.last?.isNewline != true || remote.last?.isNewline != true { return nil }
        unchanged.append(String(merged[start...]))
        self.hunks = hunks
        self.unchanged = unchanged
    }

    func resolved(_ choices: [Int: OverleafGit.ReviewVersion]) -> String? {
        guard choices.count == hunks.count else { return nil }
        var text = unchanged[0]
        for hunk in hunks {
            guard let choice = choices[hunk.id] else { return nil }
            text += choice == .local ? hunk.local : hunk.remote
            text += unchanged[hunk.id + 1]
        }
        return text
    }
}
