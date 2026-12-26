import SwiftUI

/// A document's saved state comes from its exact managed PDF, independent of the selected result.
struct ReferenceSaveButton: View {
    let source: URL
    let fingerprint: String?
    var passage: AssistantCitation?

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
        Button { state.presented = true } label: {
            Label {
                Text(actionTitle)
            } icon: {
                if state.busy {
                    RemileProgress().controlSize(.small)
                        .frame(width: RemileControl.iconSlot, height: RemileControl.iconSlot)
                }
                else if complete { SymbolIcon(systemName: "checkmark") }
                else { ActionArtwork(.saveReference) }
            }
        }
        .fixedSize().buttonStyle(RemileActionStyle(emphasis: passage == nil ? .standard : .primary))
        .disabled(!state.lookedUp || state.busy || complete)
        .remileHelp(actionTitle)
        .task(id: fingerprint) { await lookup() }
        .onChange(of: passage?.id) { state.message = nil; state.passageFailed = false }
        .remileSheet(isPresented: $state.presented) {
            ReferenceSavePanel(filename: source.lastPathComponent, passage: passageToSave,
                               libraries: state.libraries,
                               library: $state.library, existingReference: state.record != nil,
                               busy: state.busy, message: state.message, cancel: { state.presented = false },
                               save: save)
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
        if state.busy { return "Saving…" }
        if complete { return "Saved" }
        return state.record == nil ? "Save reference" : "Save passage"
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

    private func save() {
        guard !state.busy else { return }
        state.busy = true
        state.presented = false
        state.message = nil
        state.passageFailed = false
        let selectedPassage = passageToSave
        let existing = state.record
        let library = state.library
        let source = source
        let fingerprint = fingerprint
        let repository = ReferenceRepository(root: StoragePaths.reference())
        Task {
            defer { state.busy = false }
            do {
                let record = try await Task.detached(priority: .userInitiated) {
                    if let existing, let fingerprint {
                        let active = try ReferenceEvidence.active(repository)
                        guard let record = active.first(where: { $0.id == existing.id }),
                              record.attachments.contains(where: { $0.sha256 == fingerprint }) else {
                            throw ReferenceFailure("The saved reference changed. Choose where to save this PDF.")
                        }
                        return record
                    }
                    return try ReferenceCollect.saveAndQueueMetadata(source, library: library, repository: repository)
                }.value
                state.record = record
                remembered = record.collectionID?.uuidString ?? record.library.uuidString
                if let selectedPassage {
                    do {
                        let saved = try await Task.detached(priority: .utility) {
                            try ReferenceCollect.savePassage(selectedPassage, source: source, record: record, repository: repository)
                        }.value
                        if !state.passages.contains(where: { $0.id == saved.id }) { state.passages.append(saved) }
                    } catch {
                        state.passageFailed = true
                        throw error
                    }
                }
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
