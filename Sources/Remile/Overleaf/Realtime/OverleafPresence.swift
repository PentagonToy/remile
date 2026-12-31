import AppKit
import Combine

/// Overleaf uses zero-based rows and UTF-16 columns.
struct OverleafPosition: Sendable, Equatable {
    let document: String
    let row: Int
    let column: Int

    var payload: OverleafLiveWire.JSON {
        .object(["doc_id": .string(document), "row": .int(row), "column": .int(column)])
    }

    static func offset(row: Int, column: Int, in source: String) -> Int? {
        let text = source as NSString
        guard row >= 0, column >= 0, row <= text.length else { return nil }
        var start = 0, end = 0, contents = 0
        for line in 0...row {
            text.getLineStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: start, length: 0))
            if line == row { break }
            guard contents < end else { return nil }
            start = end
        }
        guard column <= contents - start else { return nil }
        let offset = start + column
        return isBoundary(offset, in: source) ? offset : nil
    }

    static func isBoundary(_ offset: Int, in source: String) -> Bool {
        let text = source as NSString
        guard offset >= 0, offset <= text.length else { return false }
        return offset == text.length || text.rangeOfComposedCharacterSequence(at: offset).location == offset
    }
}

/// Ephemeral, scoped to one live session. Never write names or positions to the project.
@MainActor final class OverleafPresence: ObservableObject {
    struct Peer: Identifiable, Equatable {
        let id: String
        let name: String
        let colour: Int
        let document: String?
        var path: String?
        var offset: Int?
        var moved: Date

        var initials: String {
            let words = name.split(separator: " ")
            let letters = [words.first?.first, words.count > 1 ? words.last?.first : nil].compactMap { $0 }
            return String(String(letters).uppercased().prefix(2))
        }
    }

    @Published private(set) var peers: [Peer] = []
    private var ownID: String?
    private var awaitingList = false
    private var departed = Set<String>()
    private weak var editor: MarkdownEditorController?
    private var selection: AnyCancellable?
    private var sender: Task<Void, Never>?
    private var last: OverleafPosition?
    // Keep only the last wire coordinate per peer. Repeated echoes must not extend the window.
    private struct Report {
        let position: OverleafPosition
        var shiftedAt: Date?
    }
    private var reports: [String: Report] = [:]

    func start(id: String, editor: MarkdownEditorController, publish: @escaping @MainActor () async -> Void) {
        clear()
        ownID = id
        awaitingList = true
        self.editor = editor
        selection = editor.selectionChanges.sink { [weak self] in
            self?.refreshEditor()
            self?.schedule(publish)
        }
        schedule(publish)
    }

    private func schedule(_ publish: @escaping @MainActor () async -> Void) {
        guard sender == nil else { return }
        sender = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            self?.sender = nil
            await publish()
        }
    }

    func position(document: String, path: String, force: Bool = false) -> OverleafPosition? {
        guard ownID != nil, let editor, let row = editor.caretLine(in: path),
              let view = editor.textView, let text = view.textStorage?.mutableString else { return nil }
        let caret = view.selectedRange().location
        guard caret <= text.length else { return nil }
        let start = text.lineRange(for: NSRange(location: caret, length: 0)).location
        let next = OverleafPosition(document: document, row: row, column: caret - start)
        guard force || last != next else { return nil }
        last = next
        return next
    }

    func clear() {
        selection = nil
        sender?.cancel()
        sender = nil
        last = nil
        ownID = nil
        departed.removeAll()
        reports.removeAll()
        if !peers.isEmpty { peers = [] }
        refreshEditor()
        editor = nil
    }

    private func refreshEditor() {
        editor?.showCollaborators(peers)
    }

    func receive(_ event: OverleafLiveSocket.Event, paths: [String: String], buffers: [String: String],
                 now: Date = Date(), base: (String) -> String?) {
        guard let ownID else { return }
        let initial = event.name == "remileParticipants"
        var next = peers
        if event.name == "clientTracking.clientDisconnected", let id = event.args.first?.string {
            if awaitingList, departed.count < 512 { departed.insert(id) }
            next.removeAll { $0.id == id }
            reports[id] = nil
        } else if initial || event.name == "clientTracking.clientUpdated" {
            for user in event.args.prefix(128) {
                guard let id = user[initial ? "client_id" : "id"].string, !id.isEmpty,
                      id.utf8.count <= 256, id != ownID else { continue }
                let index = next.firstIndex { $0.id == id }
                if initial && (index != nil || departed.contains(id)) { continue }
                guard index != nil || next.count < 128 else { continue }
                let old = index.map { next[$0] }
                let raw = initial ? [user["first_name"].string, user["last_name"].string].compactMap { $0 }.joined(separator: " ")
                    : user["name"].string ?? ""
                let name = raw.prefix(64).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let cursor = initial ? user["cursorData"] : user
                let document = cursor["doc_id"].string
                let path = document.flatMap { paths[$0] }
                var offset: Int?
                var report: Report?
                if let document, let path, let source = buffers[path], let row = cursor["row"].integer, let column = cursor["column"].integer {
                    let position = OverleafPosition(document: document, row: row, column: column)
                    if let prior = reports[id], prior.position == position, old?.offset != nil,
                       let shifted = prior.shiftedAt, now.timeIntervalSince(shifted) < 2 { continue }
                    let original = base(path) ?? source
                    if let anchor = OverleafPosition.offset(row: row, column: column, in: original) {
                        report = Report(position: position)
                        offset = SourceDigest.same(original, source) ? anchor :
                            EditorProvenance.anchoredSelection(NSRange(location: anchor, length: 0), before: original, after: source).location
                    }
                }
                reports[id] = report
                let colour = old?.colour ?? (0...next.count).first { slot in !next.contains { $0.colour == slot } } ?? 0
                let moved = old?.offset != offset || old?.document != document
                let peer = Peer(id: id, name: name.isEmpty ? "Guest" : name, colour: colour, document: document,
                                path: path, offset: offset, moved: moved ? now : old?.moved ?? .distantPast)
                if let index { next[index] = peer } else { next.append(peer) }
            }
            if initial { awaitingList = false; departed.removeAll() }
        }
        update(next)
    }

    func remap(paths: [String: String]) {
        var next = peers
        for i in next.indices {
            next[i].path = next[i].document.flatMap { paths[$0] }
            if next[i].path == nil { next[i].offset = nil; reports[next[i].id] = nil }
        }
        update(next)
    }

    func edited(_ path: String, before: String, after: String, now: Date = Date()) {
        guard peers.contains(where: { $0.path == path && $0.offset != nil }) else { return }
        let edit = EditorProvenance.change(before: before, after: after)
        var next = peers
        for i in next.indices where next[i].path == path {
            guard let offset = next[i].offset, offset >= edit.removed.location else { continue }
            let shifted = offset >= NSMaxRange(edit.removed)
                ? offset + edit.inserted.length - edit.removed.length
                : EditorProvenance.anchoredSelection(NSRange(location: offset, length: 0), before: before, after: after).location
            next[i].offset = OverleafPosition.isBoundary(shifted, in: after) ? shifted : nil
            if shifted != offset, reports[next[i].id]?.shiftedAt == nil {
                reports[next[i].id]?.shiftedAt = now
            }
        }
        update(next)
    }

    private func update(_ next: [Peer]) {
        guard peers != next else { return }
        peers = next
        refreshEditor()
    }
}
