import SwiftUI

/// A document's saved state comes from its exact managed PDF, independent of the selected result.
struct ReferenceSaveButton: View {
    let source: URL
    let fingerprint: String?
    var passage: AssistantCitation?
    var citationDestination: CitationDestination?
    struct CitationDestination {
        let title: String
        let open: (ReferenceRecord) -> Void
    }

    @StateObject private var state = State()
    @AppStorage("reference.collect.library") private var remembered = ReferenceLibrary.primaryID.uuidString
    @MainActor private final class State: ObservableObject {
        @Published var presented = false
        @Published var libraries: [ReferenceLibrary] = []
        @Published var library = ReferenceLibrary.primaryID
        @Published var busy = false
        @Published var lookedUp = false
        @Published var record: ReferenceRecord?
        @Published var passages: [ReferencePassage] = []
        @Published var message: String?
        @Published var passageFailed = false
        var toCite: ReferenceRecord?
    }

    private var passageToSave: AssistantCitation? {
        guard let passage else { return nil }
        let quote = passage.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = !quote.isEmpty && state.passages.contains {
            $0.sha256 == fingerprint && $0.page == passage.location.unit && $0.text.contains(quote)
        }
        return saved ? nil : passage
    }
    private var complete: Bool { state.record != nil && passageToSave == nil }

    var body: some View {
        Button(action: activate) {
            Label {
                Text(actionTitle)
            } icon: {
                if complete { SymbolIcon(systemName: "checkmark") }
                else { ActionArtwork(.saveReference) }
            }
        }
        .fixedSize().buttonStyle(RemileActionStyle(emphasis: passage == nil ? .standard : .primary))
        .disabled(!state.lookedUp || state.busy || (complete && citationDestination == nil))
        .remileHelp(actionTitle)
        .task(id: fingerprint) { await lookup() }
        .onChange(of: passage?.id) { state.message = nil; state.passageFailed = false }
        .remileSheet(isPresented: $state.presented, onDismiss: citeSavedReference) {
            ReferenceSavePanel(filename: source.lastPathComponent, passage: passageToSave,
                               project: citationDestination?.title, libraries: state.libraries,
                               library: $state.library, existingReference: state.record != nil,
                               busy: state.busy, message: state.message, cancel: { state.presented = false },
                               save: { save(cite: false) },
                               saveAndCite: citationDestination == nil ? nil : { save(cite: true) },
                               citeWithoutPassage: state.passageFailed && state.record != nil && citationDestination != nil
                               ? { save(cite: true, skipPassage: true) } : nil)
                .interactiveDismissDisabled(state.busy)
                .task {
                    guard state.record == nil else { return }
                    do {
                        let libraries = try await Task.detached(priority: .utility) { try ReferenceRepository().libraries().filter { $0.trashed == nil } }.value
                        state.libraries = libraries
                        state.library = libraries.first { $0.id.uuidString == remembered }?.id ?? ReferenceLibrary.primaryID
                    } catch { state.message = error.localizedDescription }
                }
        }
    }

    private var actionTitle: String {
        if complete { return citationDestination == nil ? "Saved" : "Cite reference…" }
        if state.record != nil { return citationDestination == nil ? "Save passage…" : "Save passage and cite…" }
        return citationDestination == nil ? "Save reference…" : "Save and cite…"
    }

    private func lookup() async {
        state.lookedUp = false
        state.record = nil
        state.passages = []
        guard let fingerprint else { return }
        let preferred = UUID(uuidString: remembered)
        let task = Task.detached(priority: .utility) { () throws -> (ReferenceRecord?, [ReferencePassage]) in
            let repository = ReferenceRepository()
            guard let record = try ReferenceCollect.existing(fingerprint: fingerprint, preferred: preferred, repository: repository) else { return (nil, []) }
            return (record, (try? ReferencePassages.read(recordID: record.id, repository: repository)) ?? [])
        }
        let result = await withTaskCancellationHandler { try? await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled else { return }
        state.record = result?.0
        state.passages = result?.1 ?? []
        state.lookedUp = true
    }

    private func activate() {
        if complete && citationDestination != nil { save(cite: true) }
        else { state.presented = true }
    }

    private func citeSavedReference() {
        guard let record = state.toCite else { return }
        state.toCite = nil
        citationDestination?.open(record)
    }

    private func save(cite: Bool, skipPassage: Bool = false) {
        guard !state.busy else { return }
        state.busy = true
        state.message = nil
        state.passageFailed = false
        let selectedPassage = skipPassage ? nil : passageToSave
        let existing = state.record
        let library = state.library
        let source = source
        let fingerprint = fingerprint
        Task {
            defer { state.busy = false }
            do {
                let record = try await Task.detached(priority: .userInitiated) {
                    if let existing, let fingerprint {
                        let active = try ReferenceEvidence.active(ReferenceRepository())
                        guard let record = active.first(where: { $0.id == existing.id }),
                              record.attachments.contains(where: { $0.sha256 == fingerprint }) else {
                            throw ReferenceFailure("The saved reference changed. Choose where to save this PDF.")
                        }
                        return record
                    }
                    return try await ReferenceCollect.saveWithMetadata(source, library: library)
                }.value
                state.record = record
                remembered = record.collectionID?.uuidString ?? record.library.uuidString
                if let selectedPassage {
                    do {
                        let saved = try await Task.detached(priority: .utility) {
                            try ReferenceCollect.savePassage(selectedPassage, source: source, record: record)
                        }.value
                        if !state.passages.contains(where: { $0.id == saved.id }) { state.passages.append(saved) }
                    } catch {
                        state.passageFailed = true
                        throw error
                    }
                }
                if cite {
                    if state.presented { state.toCite = record }
                    else { citationDestination?.open(record) }
                }
                state.presented = false
            } catch {
                if existing != nil, !state.passageFailed {
                    state.record = nil
                    state.passages = []
                    state.presented = false
                    await lookup()
                }
                state.message = error.localizedDescription
                state.presented = true
            }
        }
    }
}
