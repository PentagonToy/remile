import SwiftUI
import UniformTypeIdentifiers

struct ReferenceHarbour: View {
    let size: CGSize
    let bottomInset: CGFloat
    let canDrop: Bool
    let isDragging: Bool
    @Binding var expanded: Bool
    @Binding var dropTarget: Bool
    let receive: ([NSItemProvider]) -> Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @RemileMotionDisabled private var reduceMotion

    static let headerHeight: CGFloat = 44

    var body: some View {
        VStack(spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 4) {
                    SymbolIcon(systemName: "chevron.right", slot: RemileControl.iconSlot - 8, pointSize: RemileSymbol.detailSize)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .accessibilityHidden(true)
                    Text("Harbour")
                }
                .frame(maxWidth: .infinity, minHeight: Self.headerHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .font(RemileType.callout)
            .foregroundStyle(isDragging ? RemileStyle.accent : RemileStyle.ink)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if size.height >= 44 {
                dropArea
                    .frame(width: size.width, height: size.height)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, bottomInset)
                    .frame(height: expanded ? size.height + bottomInset : 0, alignment: .top)
                    .clipped()
                    .allowsHitTesting(expanded)
                    .accessibilityHidden(!expanded)
            }
        }
    }

    private var dropArea: some View {
        let targeted = dropTarget && canDrop
        let outline = RoundedRectangle(cornerRadius: 8)
        let border = targeted ? RemileStyle.accent : RemileStyle.secondaryInk.opacity(contrast == .increased ? 0.78 : 0.42)
        let artwork = size.height >= 120 ? RemileArtwork.image("harbour-focus", dark: scheme == .dark) : nil
        return ZStack(alignment: artwork == nil ? .center : .bottom) {
            RemileStyle.background
            if let artwork {
                Image(nsImage: artwork)
                    .resizable().scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .accessibilityHidden(true)
                LinearGradient(colors: [.clear, RemileStyle.background], startPoint: .top, endPoint: .bottom)
                    .frame(height: 56)
                    .accessibilityHidden(true)
            }
            Text("Drop PDFs or BibTeX")
                .font(RemileType.caption)
                .foregroundStyle(targeted ? RemileStyle.ink : RemileStyle.secondaryInk)
                .padding(.horizontal, 12)
                .padding(.bottom, artwork == nil ? 0 : 17)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(outline)
        .overlay(outline.strokeBorder(border, style: StrokeStyle(lineWidth: targeted ? 1.5 : 1, dash: targeted ? [] : [4, 4])))
        .contentShape(outline)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Harbour. Drop PDFs or BibTeX into the selected library")
        .remileHelp("Add PDFs or BibTeX to the selected library. Exact PDF matches attach to an existing reference.")
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $dropTarget, perform: receive)
        .animation(reduceMotion ? nil : RemileMotion.feedback, value: targeted)
    }
}
