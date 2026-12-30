import SwiftUI
import UniformTypeIdentifiers

struct ReferenceSidebarDisclosure: View {
    static let inset: CGFloat = 10
    let title: String
    @Binding var expanded: Bool
    var minimumHeight = RemileControl.height

    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 4) {
                SymbolIcon(systemName: "chevron.right", slot: RemileControl.iconSlot - 8, pointSize: RemileSymbol.detailSize)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .accessibilityHidden(true)
                Text(title)
            }
            .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(RemileType.callout)
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }
}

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
    @Environment(\.workspaceVisualTheme) private var theme
    @AppStorage("editor.sidebarArtwork") private var showsArtwork = true
    @RemileMotionDisabled private var reduceMotion

    static let headerHeight: CGFloat = 44

    var body: some View {
        let minimum = max(120, size.width * 0.46 + RemileControl.workspaceBarHeight)
        let illustrated = showsArtwork && size.height >= minimum
        let height = illustrated ? size.height : min(size.height, 64)
        VStack(spacing: 0) {
            ReferenceSidebarDisclosure(title: "Harbour", expanded: $expanded, minimumHeight: Self.headerHeight)
                .foregroundStyle(isDragging ? RemileStyle.accent : RemileStyle.ink)
                .padding(.horizontal, ReferenceSidebarDisclosure.inset)
            if height >= 44 {
                dropArea(height: height, illustrated: illustrated)
                    .frame(width: size.width, height: height)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, bottomInset)
                    .frame(height: expanded ? height + bottomInset : 0, alignment: .top)
                    .clipped()
                    .allowsHitTesting(expanded)
                    .accessibilityHidden(!expanded)
            }
        }
    }

    private func dropArea(height: CGFloat, illustrated: Bool) -> some View {
        let targeted = dropTarget && canDrop
        let outline = RoundedRectangle(cornerRadius: theme.cardRadius)
        let border = targeted ? theme.accent : theme.secondaryInk.opacity(contrast == .increased ? 0.78 : 0.42)
        let label = Text("Drop PDFs or BibTeX")
            .font(theme.controlFont)
            .foregroundStyle(targeted ? theme.ink : theme.secondaryInk)
            .multilineTextAlignment(.center).lineLimit(2).padding(.horizontal, 8)
        return VStack(spacing: 0) {
            if illustrated {
                coast(width: size.width, height: height - RemileControl.workspaceBarHeight)
                WorkspaceRule(emphasized: true)
            }
            label.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: size.width, height: height)
        .background(theme.field)
        .clipShape(outline)
        .overlay {
            if theme == .retro {
                outline.strokeBorder(border, lineWidth: targeted ? 1.5 : 1).allowsHitTesting(false)
            }
        }
        .popFrame(theme == .pop, radius: theme.cardRadius, depth: 3)
        .overlay {
            if targeted && theme == .pop {
                outline.strokeBorder(theme.accent, lineWidth: 2.5).allowsHitTesting(false)
            }
        }
        .contentShape(outline)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Drop PDFs or BibTeX into the selected library")
        .remileHelp("Add PDFs or BibTeX to the selected library. Exact PDF matches attach to an existing reference.")
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $dropTarget, perform: receive)
        .animation(reduceMotion ? nil : RemileMotion.feedback, value: targeted)
    }

    private func coast(width: CGFloat, height: CGFloat) -> some View {
        // Frame the harbour entrance, keeping the tower and both piers visible in a short pane.
        let side = max(width, height)
        let crop = min(max(0, side * 0.47 - height / 2), side * 0.21)
        return Group {
            if theme == .pop, let image = RemileArtwork.image("cobalt-harbour", dark: scheme == .dark) {
                Image(nsImage: image).resizable()
                    .overlay { CobaltBeaconLight(scene: .harbour, animates: expanded) }
            } else {
                RetroCoastPicture(frame: .harbour)
            }
        }
        .frame(width: side, height: side)
        .offset(y: -crop)
        .frame(width: width, height: height, alignment: .topTrailing)
        .clipped().accessibilityHidden(true).allowsHitTesting(false)
    }
}
