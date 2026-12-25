import SwiftUI
import PDFKit
import UniformTypeIdentifiers

extension UTType {
    static let remileMarkdown = UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
}

struct ReadingDocument: FileDocument {
    enum Content {
        case markdown(String)
        case pdf(Data)
    }

    static var readableContentTypes: [UTType] { [.pdf, .remileMarkdown, .plainText] }
    static var writableContentTypes: [UTType] { [.remileMarkdown, .plainText, .pdf] }

    var content: Content

    init() {
        content = .markdown("")
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if configuration.contentType.conforms(to: .pdf) {
            content = .pdf(data)
        } else {
            guard let text = String(data: data, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            content = .markdown(text)
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        switch content {
        case .markdown(let text):
            guard !configuration.contentType.conforms(to: .pdf) else {
                throw CocoaError(.fileWriteInapplicableStringEncoding)
            }
            return FileWrapper(regularFileWithContents: Data(text.utf8))
        case .pdf(let data):
            guard configuration.contentType.conforms(to: .pdf) else {
                throw CocoaError(.fileWriteInapplicableStringEncoding)
            }
            // The PDF session commits serialised annotation changes into this value.
            return FileWrapper(regularFileWithContents: data)
        }
    }
}

/// The worker finishes PDFKit inspection before transferring the document to the reader.
struct PreparedReadingDocument: @unchecked Sendable {
    let url: URL
    let bytes: Data
    let content: ReadingDocument.Content
    let pdf: PDFDocument?

    init(_ url: URL, bytes: Data) throws {
        self.url = url
        if url.pathExtension.lowercased() == "pdf" {
            guard let document = PDFDocument(data: bytes), document.isLocked || document.pageCount > 0 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            self.bytes = bytes
            pdf = document
            content = .pdf(bytes)
        } else {
            let snapshot = bytes.withUnsafeBytes { Data($0) }
            guard let source = String(data: snapshot, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            self.bytes = snapshot
            pdf = nil
            content = .markdown(source)
        }
    }

    static func load(_ url: URL) async throws -> Self {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let prepared = try Self(url, bytes: StoragePaths.readDocument(url))
            try Task.checkCancellation()
            return prepared
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }
}
