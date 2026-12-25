import SwiftUI

enum HomeDocumentKind: String {
    case pdf = "PDF"
    case word = "Word"
    case markdown = "Markdown"
    case latex = "LaTeX"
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
        case "", "tex": .latex
        default: .document
        }
    }

    var symbol: String {
        switch self {
        case .pdf: "doc.richtext"
        case .word: "text.alignleft"
        case .markdown: "square.and.pencil"
        case .latex: "chevron.left.forwardslash.chevron.right"
        case .overleaf: "leaf"
        case .document: "doc.text"
        }
    }
}

struct HomeDocumentIcon: View {
    let kind: HomeDocumentKind
    var compact = false

    private static let artwork: [HomeDocumentKind: NSImage] = {
        let assets: [(HomeDocumentKind, String)] = [
            (.pdf, "file-pdf.svg"), (.word, "file-doc.svg"),
            (.markdown, "file-md.svg"), (.latex, "file-tex.svg")
        ]
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return Dictionary(uniqueKeysWithValues: assets.compactMap { kind, name in
            let bundled = Bundle.main.resourceURL?.appendingPathComponent("Brand/" + name)
            let source = root.appendingPathComponent("others/symbols/documents/" + name)
            let image = bundled.flatMap { NSImage(contentsOf: $0) } ?? NSImage(contentsOf: source)
            return image.map { (kind, $0) }
        })
    }()

    var body: some View {
        Group {
            if let image = Self.artwork[kind] {
                Image(nsImage: image).renderingMode(.template)
                    .frame(width: RemileControl.iconSlot, height: RemileControl.iconSlot)
            } else {
                SymbolIcon(systemName: kind.symbol,
                           slot: compact ? RemileSymbol.detailSize : RemileControl.iconSlot,
                           pointSize: compact ? RemileSymbol.detailSize : RemileSymbol.size)
            }
        }
        .accessibilityHidden(true)
    }
}
