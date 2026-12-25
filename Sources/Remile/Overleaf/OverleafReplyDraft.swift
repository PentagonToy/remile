import Foundation

/// One draft per open project, including when its review pane is hidden.
@MainActor final class OverleafReplyDraft: ObservableObject {
    @Published private(set) var thread: String?
    @Published var text = ""
    @Published private(set) var sending = false
    @Published private(set) var problem: String?
    @Published private(set) var deliveryUnconfirmed = false
    @Published private(set) var sentThread: String?
    private var previousMessages = Set<String>()
    private var sendID = UUID()

    func begin(_ id: String) {
        guard thread == nil else { return }
        sentThread = nil
        thread = id
    }

    func discard() {
        guard !sending else { return }
        thread = nil
        text = ""
        problem = nil
        deliveryUnconfirmed = false
        previousMessages = []
    }

    func send(_ connection: OverleafConnection, completed: @escaping @MainActor (OverleafThreadArchive) -> Void) {
        let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let thread, !reply.isEmpty, !sending, !deliveryUnconfirmed else { return }
        let requestID = UUID()
        sendID = requestID
        sending = true
        problem = nil
        Task {
            defer { if sendID == requestID { sending = false } }
            do {
                try OverleafReviewAccess.requireEnabled()
                let archive = try await OverleafReviewService.comments(connection)
                guard let target = archive.threads.first(where: { $0.id == thread }), !target.resolved, !target.messages.isEmpty else {
                    throw OverleafGit.Failure("This thread is no longer open. Refresh the review.")
                }
                previousMessages = Set(target.messages.map(\.id))
                let writer = OverleafReviewWrite(connection)
                defer { writer.close() }
                try await writer.open()
                do {
                    try await writer.postReply(thread: thread, text: reply)
                } catch let failure as OverleafWebClient.Failure {
                    throw failure
                } catch {
                    deliveryUnconfirmed = true
                    throw OverleafGit.Failure("Overleaf did not confirm delivery. Refresh the thread before sending again.")
                }
                sending = false
                discard()
                sentThread = thread
                if let archive = try? await OverleafReviewService.comments(connection), sendID == requestID {
                    completed(archive)
                }
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    func reconcile(_ archive: OverleafThreadArchive) {
        guard deliveryUnconfirmed, let thread,
              let target = archive.threads.first(where: { $0.id == thread }) else { return }
        let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if target.messages.contains(where: { !previousMessages.contains($0.id) && $0.text == reply }) {
            discard()
            sentThread = thread
        } else {
            problem = "Delivery is unconfirmed. Check the thread in Overleaf before sending again."
        }
    }
}
