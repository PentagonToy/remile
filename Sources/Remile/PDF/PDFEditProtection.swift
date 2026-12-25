import AppKit
import Combine
import PDFKit
import SwiftUI

/// One consent and one temporary original per document transaction. No per-stroke files or timers.
final class PDFEditProtection: ObservableObject {
    @Published private(set) var requiresConsent = false
    @Published private(set) var authorised = false
    @Published private(set) var attempts = 0
    @Published private(set) var restricted = false
    private(set) var snapshotURL: URL?
    var isLocked: Bool { restricted || (requiresConsent && !authorised) }
    var explanation: String {
        if restricted { return "This PDF has encryption or editing restrictions. Editing is unavailable." }
        if !requiresConsent { return "No PDF editing protection detected." }
        return authorised ? "You allowed editing for this document. Saving may affect its signatures or certification." : "This PDF has signature or certification protection. Allow editing with the lock before making changes."
    }
    private static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("remile-pdf-edits", isDirectory: true)
    private static let reapOrphans: Void = {
        let manager = FileManager.default
        for url in (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? [] {
            let parts = url.lastPathComponent.split(separator: "-", maxSplits: 1)
            guard parts.count == 2, let pid = Int32(parts[0]), pid > 0, UUID(uuidString: String(parts[1])) != nil,
                  (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  kill(pid, 0) == -1, errno == ESRCH else { continue }
            try? manager.removeItem(at: url)
        }
    }()
    func configure(_ document: PDFDocument?) {
        finish()
        requiresConsent = document.map(PDFFormPreservation.hasDigitalSignature) ?? false
        restricted = document.map { $0.isLocked || $0.isEncrypted || (!$0.allowsCommenting && !$0.allowsDocumentAssembly) } ?? false
        attempts = 0
    }
    func requireConsent() { requiresConsent = true }
    func refuse() { attempts += 1 }
    /// Call only after explicit consent. Separated from the dialog for controlled transaction tests.
    func authorise(data: Data) throws {
        guard requiresConsent, !restricted else { return }
        try keepOriginal(data)
        authorised = true
    }
    func allowEdit(data: Data) throws -> Bool {
        guard !isLocked else { refuse(); return false }
        if requiresConsent { try keepOriginal(data) }
        return true
    }
    private func keepOriginal(_ data: Data) throws {
        guard snapshotURL == nil else { return }
        _ = Self.reapOrphans
        let manager = FileManager.default
        try manager.createDirectory(at: Self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let folder = Self.directory.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)", isDirectory: true)
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let url = folder.appendingPathComponent("original.pdf")
            try data.write(to: url, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            snapshotURL = url
        } catch { try? manager.removeItem(at: folder); throw error }
    }
    func committed() { removeSnapshot() }
    func finish() { removeSnapshot(); authorised = false }
    private func removeSnapshot() {
        if let snapshotURL { try? FileManager.default.removeItem(at: snapshotURL.deletingLastPathComponent()) }
        snapshotURL = nil
    }
    deinit { if let snapshotURL { try? FileManager.default.removeItem(at: snapshotURL.deletingLastPathComponent()) } }
}

struct PDFProtectionButton: View {
    @ObservedObject var protection: PDFEditProtection
    let document: PDFDocument?
    let unlock: (PDFDocument) -> Void
    @Environment(\.workspaceVisualTheme) private var theme
    @RemileMotionDisabled private var reduceMotion
    @State private var request: Request?

    private struct Request: Identifiable {
        let id = UUID()
        let document: PDFDocument
        let restriction: String?
    }

    var body: some View {
        Button {
            guard let document else { return }
            request = Request(document: document, restriction: protection.restricted ? protection.explanation : nil)
        } label: {
            SymbolIcon(systemName: protection.authorised ? "lock.open.fill" : "lock.fill")
                .foregroundStyle(protection.isLocked ? theme.accent : protection.authorised ? theme.ink : theme.secondaryInk)
                .frame(width: RemileControl.toolHit, height: RemileControl.toolHit).contentShape(Rectangle())
                .modifier(LockShake(progress: (reduceMotion) ? 0 : Double(protection.attempts)))
                .animation((reduceMotion) ? nil : .easeInOut(duration: 0.35), value: protection.attempts)
        }
        .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
        .disabled(!protection.isLocked)
        .accessibilityLabel(protection.isLocked ? "PDF editing protected" : protection.authorised ? "PDF editing allowed" : "PDF has no editing protection")
        .remileHelp(protection.explanation)
        .remileSheet(item: $request) { target in
            if let restriction = target.restriction {
                RemileNotice(title: "PDF editing is restricted", message: restriction) { request = nil }
            } else {
                RemilePrompt(title: "Unlock PDF editing?", actionTitle: "Unlock Editing", availableWidth: 422,
                             destructive: true, cancel: { request = nil }, confirm: {
                    request = nil
                    unlock(target.document)
                }) {
                    Text("Changes may affect signatures or certification. The original is kept until you save or discard.")
                        .foregroundStyle(theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
    private struct LockShake: GeometryEffect {
        var progress: Double
        var animatableData: Double { get { progress } set { progress = newValue } }
        func effectValue(size: CGSize) -> ProjectionTransform {
            ProjectionTransform(CGAffineTransform(translationX: sin(progress * .pi * 6) * 5, y: 0))
        }
    }
}
