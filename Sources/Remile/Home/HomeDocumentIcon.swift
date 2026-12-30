import SwiftUI

enum HomeDocumentKind: String {
    case pdf = "PDF"
    case word = "Word"
    case markdown = "Markdown"
    case latex = "LaTeX"
    case latexProject = "LaTeX project"
    case overleaf = "Overleaf"
    case document = "Document"

    init(url: URL, overleaf: Bool) {
        if overleaf {
            self = .overleaf
            return
        }
        self = switch url.pathExtension.lowercased() {
        case "pdf": .pdf
        case "docx": .word
        case "md", "markdown", "txt": .markdown
        case "": .latexProject
        case "tex": .latex
        default: .document
        }
    }

    var symbol: String {
        switch self {
        case .pdf: "doc.richtext"
        case .word: "text.alignleft"
        case .markdown: "square.and.pencil"
        case .latex, .latexProject: "chevron.left.forwardslash.chevron.right"
        case .overleaf: "leaf"
        case .document: "doc.text"
        }
    }

    var artwork: SymbolIcon.Artwork? {
        switch self {
        case .pdf: .pdf
        case .word: .word
        case .markdown: .markdown
        case .latex: .latex
        case .latexProject: .latexProject
        case .overleaf, .document: nil
        }
    }
}

struct HomeDocumentIcon: View {
    let kind: HomeDocumentKind

    var body: some View {
        SymbolIcon(systemName: kind.symbol, artwork: kind.artwork)
            .accessibilityHidden(true)
    }
}
