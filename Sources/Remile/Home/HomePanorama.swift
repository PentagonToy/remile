import SwiftUI

struct HomePanorama<Actions: View>: View {
    let showsArtwork: Bool
    let width: CGFloat
    var shallow = false
    @ViewBuilder let actions: () -> Actions
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let horizontal = showsArtwork && width >= 600
        let inset: CGFloat = horizontal && !shallow && width >= 740 ? 24 : 16
        let columnWidth = min(410 + 2 * inset, width * 0.5)
        let artworkWidth = width - columnWidth
        let outline = RoundedRectangle(cornerRadius: theme.cardRadius)
        Group {
            if horizontal {
                HStack(spacing: 0) {
                    entry.padding(inset).frame(width: columnWidth, alignment: .leading)
                    // The coast fills the page to its edge, including when actions wrap.
                    Color.clear.frame(minHeight: min(shallow ? 156 : 232, artworkWidth * 0.4))
                        .overlay { panorama(wide: shallow && artworkWidth > 530) }
                        .overlay(alignment: .leading) { seam(vertical: true) }
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    entry.padding(inset)
                    if showsArtwork {
                        panorama(wide: true)
                            .frame(height: width / RetroCoastArtwork.Frame.sidebar.aspectRatio)
                            .overlay(alignment: .top) { seam(vertical: false) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface).clipShape(outline)
        .overlay {
            if theme == .retro {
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
        VStack(alignment: .leading, spacing: shallow ? 12 : 18) {
            ViewThatFits(in: .horizontal) {
                headline(size: shallow || width < 600 ? 30 : 38).fixedSize()
                headline(size: shallow || width < 600 ? 26 : 33).fixedSize()
                headline(size: 23).fixedSize()
                headline(size: 23).lineLimit(2).minimumScaleFactor(0.72)
            }
            .foregroundStyle(theme.ink)
            .accessibilityLabel(RemileBrand.tagline)
            .accessibilityAddTraits(.isHeader)
            actions()
        }
    }

    private func headline(size: CGFloat) -> Text {
        let type = Font.system(size: size, weight: .semibold, design: .serif)
        let period = RemileBrand.period(in: theme)
        let phrase = Text("a few words").italic().foregroundColor(theme == .pop ? RemilePop.headline : theme.accent)
        return Text("Across time,\n\(phrase) find you here\(period)").font(type).tracking(-0.4)
    }

    private func panorama(wide: Bool) -> some View {
        let scene = wide ? "cobalt-sidebar" : "cobalt-home"
        let viewport = wide ? RetroCoastArtwork.Frame.sidebar.size : RetroCoastArtwork.Frame.panorama.size
        let lamp = wide ? RetroCoastArtwork.sidebarLantern : RetroCoastArtwork.homeLantern
        return GeometryReader { geometry in
            let size = geometry.size
            let scale = max(size.width / viewport.width, size.height / viewport.height)
            let width = viewport.width * scale
            let height = viewport.height * scale
            // Hold the lantern in place until cropping would cut into the paper boat.
            let crop = min((width - size.width) * lamp.x / viewport.width, (wide ? 80 : 78) * scale)
            let centre = CGPoint(x: width / 2 - crop, y: size.height / 2)
            if theme == .pop, let image = RemileArtwork.image(scene, dark: scheme == .dark) {
                Image(nsImage: image).resizable()
                    .frame(width: width, height: height)
                    .overlay { CobaltBeaconLight(scene: wide ? .sidebar : .home) }
                    .position(centre)
            } else {
                RetroCoastPicture(frame: wide ? .sidebar : .panorama)
                    .frame(width: width, height: height)
                    .position(centre)
                if scheme == .dark && !wide {
                    let lightX = lamp.x * scale - crop
                    let reach = min(195 * scale, lightX)
                    RetroCoastBeam()
                        .frame(width: reach, height: 34 * scale)
                        .position(x: lightX - reach / 2, y: (size.height - height) / 2 + lamp.y * scale)
                }
            }
        }
        .clipped().accessibilityHidden(true).allowsHitTesting(false)
    }
}

struct CobaltBeaconLight: View {
    enum Scene: String {
        case home, sidebar, harbour

        var anchor: UnitPoint {
            switch self {
            case .home: UnitPoint(x: 696.3 / 960, y: 132 / 384)
            case .sidebar: UnitPoint(x: 409.25 / 500, y: 43 / 116)
            case .harbour: UnitPoint(x: 338.7 / 420, y: 129 / 420)
            }
        }
    }

    let scene: Scene
    var animates = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if scheme == .dark, let layer = RemileArtwork.image("cobalt-\(scene.rawValue)-beam", dark: true) {
            let beam = Image(nsImage: layer).resizable()
                .scaleEffect(x: scene == .sidebar ? 0.6 : 1, y: 1, anchor: scene.anchor)
            Group {
                if animates {
                    DecorativeTimeline { date in
                        let angle = 2.5 * sin(date.timeIntervalSinceReferenceDate * .pi / 4.8)
                        beam.rotationEffect(.degrees(angle), anchor: scene.anchor)
                    }
                } else {
                    beam
                }
            }
            // End at the outside of the lantern frame, in front of the background and behind the glass.
            .mask { Rectangle().scaleEffect(x: scene.anchor.x, y: 1, anchor: .leading) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
