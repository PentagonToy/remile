import SwiftUI

struct HomePanorama<Actions: View>: View {
    let showsArtwork: Bool
    let width: CGFloat
    var shallow = false
    @ViewBuilder let actions: () -> Actions
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    private var isNarrow: Bool { width < 640 }

    var body: some View {
        let horizontal = showsArtwork && !isNarrow
        let inset: CGFloat = horizontal && !shallow && width >= 740 ? 24 : 16
        let columnWidth = min(410 + 2 * inset, width * 0.5)
        let artworkWidth = width - columnWidth
        let outline = RoundedRectangle(cornerRadius: theme.cardRadius)
        return Group {
            if horizontal {
                HStack(spacing: 0) {
                    entry.padding(inset).frame(width: columnWidth, alignment: .leading)
                    // The coast fills the page to its edge, including when actions wrap.
                    Color.clear.frame(minHeight: min(shallow ? 204 : 232, artworkWidth * 0.4))
                        .overlay { CoastIllustration(scene: .home) }
                        .overlay(alignment: .leading) { seam(vertical: true) }
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    entry.padding(inset)
                    if showsArtwork {
                        CoastIllustration(scene: .home)
                            .frame(height: width / CoastScene.home.aspectRatio)
                            .overlay(alignment: .top) { seam(vertical: false) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface).clipShape(outline)
        .overlay {
            if theme == .print {
                let ink = theme.ink.opacity(contrast == .increased ? 1 : 0.76)
                Rectangle().strokeBorder(ink, lineWidth: 1.25)
                    .overlay { Rectangle().strokeBorder(ink, lineWidth: 0.75).padding(5) }
                    .allowsHitTesting(false)
            } else if theme == .retro {
                outline.strokeBorder(theme.ink.opacity(contrast == .increased ? 0.65 : 0.29))
                    .allowsHitTesting(false)
            }
        }
        .popFrame(theme == .pop, radius: theme.cardRadius, depth: 5)
    }

    private func seam(vertical: Bool) -> some View {
        WorkspaceRule(vertical: vertical, emphasized: theme == .pop)
    }

    private var entry: some View {
        let compact = shallow || isNarrow
        return VStack(alignment: .leading, spacing: shallow ? 12 : 18) {
            ViewThatFits(in: .horizontal) {
                headline(size: compact ? 30 : 38).fixedSize()
                headline(size: compact ? 28 : 33).fixedSize()
                headline(size: compact ? 26 : 28).fixedSize()
                headline(size: 23).lineLimit(2).minimumScaleFactor(0.72)
                    .frame(minHeight: 56, alignment: .leading)
            }
            .foregroundStyle(theme.ink)
            .accessibilityLabel(RemileBrand.tagline)
            .accessibilityAddTraits(.isHeader)
            actions()
        }
    }

    private func headline(size: CGFloat) -> some View {
        let first = Text("Across time,").italic().foregroundColor(theme.accent)
        let printTitle = Text("\(first)\na few words find you here.")
            .font(.system(size: size, weight: .semibold, design: .serif)).tracking(-0.4)
        let phrase = Text("a few words").foregroundColor(theme == .pop ? RemilePop.headline : theme.accent)
        let title = Text("Across time,\n\(phrase) find you here\(RemileBrand.period(in: theme))")
        // Fit the same two lines in every style. Mono has a larger x-height and wider letters.
        return printTitle
            .hidden()
            .overlay(alignment: .leading) {
                Group {
                    switch theme {
                    case .retro:
                        title.font(.system(size: size * 0.8, weight: .semibold, design: .monospaced))
                            .tracking(-0.02 * size).lineSpacing(0.2 * size)
                    case .pop:
                        title.font(.system(size: size, weight: .bold, design: .rounded)).tracking(-0.3)
                    case .print:
                        printTitle
                    }
                }.lineLimit(2).minimumScaleFactor(0.72)
            }
    }
}
