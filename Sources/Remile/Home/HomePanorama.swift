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
        let horizontal = width >= 600
        let inset: CGFloat = horizontal && !shallow ? 20 : 16
        let columnWidth = min(410, (width - 2 * inset) * 0.44)
        let artworkWidth = max(0, width - 2 * inset - (horizontal ? columnWidth + 20 : 0))
        let artworkHeight = min(shallow ? 148 : 224, artworkWidth * 0.4)
        let wideArtwork = shallow && artworkWidth > artworkHeight * 3
        let outline = RoundedRectangle(cornerRadius: theme.cardRadius)
        Group {
            if showsArtwork && horizontal {
                HStack(spacing: 20) {
                    entry.frame(width: columnWidth, alignment: .leading)
                    panorama(wide: wideArtwork).frame(width: artworkWidth, height: artworkHeight)
                }
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    entry
                    if showsArtwork { panorama(wide: false).frame(width: artworkWidth, height: artworkHeight) }
                }
            }
        }
        .padding(inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface, in: outline)
        .overlay {
            if theme == .retro {
                outline.strokeBorder(theme.ink.opacity(contrast == .increased ? 0.65 : 0.29))
                    .allowsHitTesting(false)
            }
        }
        .popFrame(theme == .pop, radius: theme.cardRadius, depth: 5)
    }

    private var entry: some View {
        VStack(alignment: .leading, spacing: shallow ? 12 : 18) {
            ViewThatFits(in: .horizontal) {
                headline(size: shallow ? 30 : 38).fixedSize()
                headline(size: shallow ? 26 : 33).fixedSize()
                headline(size: 23).fixedSize()
                headline(size: 23).lineLimit(2).minimumScaleFactor(0.72)
            }
            .foregroundStyle(theme.ink)
            .accessibilityLabel(RemileBrand.tagline)
            .accessibilityAddTraits(.isHeader)
            actions()
        }
    }

    private func headline(size: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            headline(size: size, in: theme)
            headline(size: size, in: theme == .retro ? .pop : .retro).hidden()
        }
    }

    private func headline(size: CGFloat, in theme: WorkspaceVisualTheme) -> Text {
        let type = Font.system(size: size, weight: theme == .pop ? .semibold : .medium, design: .serif)
        let period = RemileBrand.period(in: theme)
        if theme == .pop {
            let phrase = Text("a few words").italic().foregroundColor(RemilePop.headline)
            return Text("Across time,\n\(phrase) find you here\(period)").font(type).tracking(-0.4)
        }
        let wording = RemileBrand.tagline.dropLast().replacingOccurrences(of: ", ", with: ",\n")
        return Text("\(wording)\(period)").font(type).tracking(-0.4)
    }

    private func panorama(wide: Bool) -> some View {
        let outline = RoundedRectangle(cornerRadius: theme.controlRadius)
        let scene = wide ? "cobalt-sidebar" : "cobalt-home"
        return Group {
            if theme == .pop, let image = RemileArtwork.image(scene, dark: scheme == .dark) {
                GeometryReader { geometry in
                    Image(nsImage: image).resizable().scaledToFill()
                        .overlay { CobaltBeaconLight(scene: wide ? .sidebar : .home) }
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .trailing)
                }
            } else if wide {
                GeometryReader { geometry in
                    RetroCoastPicture(frame: .sidebar)
                        .aspectRatio(RetroCoastArtwork.Frame.sidebar.aspectRatio, contentMode: .fill)
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .trailing)
                }
            } else {
                retroPanorama
            }
        }
        .clipShape(outline)
        .overlay {
            if theme == .retro {
                outline.strokeBorder(theme.ink.opacity(contrast == .increased ? 0.62 : 0.24))
                    .allowsHitTesting(false)
            }
        }
        .popFrame(theme == .pop, radius: theme.controlRadius, depth: 2)
        .accessibilityHidden(true).allowsHitTesting(false)
    }

    private var retroPanorama: some View {
        GeometryReader { geometry in
            let viewport = RetroCoastArtwork.Frame.panorama.size
            let size = geometry.size
            let scale = max(size.width / viewport.width, size.height / viewport.height)
            let imageHeight = viewport.height * scale
            let lamp = CGPoint(x: size.width - (viewport.width - RetroCoastArtwork.homeLantern.x) * scale,
                               y: (size.height - imageHeight) / 2 + RetroCoastArtwork.homeLantern.y * scale)
            let reach = min(195 * scale, lamp.x)
            ZStack(alignment: .trailing) {
                RetroCoastPicture(frame: .panorama)
                    .frame(width: viewport.width * scale, height: imageHeight)
                    .frame(width: size.width, height: size.height, alignment: .trailing)
                if scheme == .dark && reach > 0 {
                    RetroCoastBeam()
                        .frame(width: reach, height: 34 * scale)
                        .position(x: lamp.x - reach / 2, y: lamp.y)
                }
            }.frame(width: size.width, height: size.height)
        }
    }
}

struct CobaltBeaconLight: View {
    enum Scene: String {
        case home, sidebar, harbour

        var anchor: UnitPoint {
            switch self {
            case .home: UnitPoint(x: 727.1 / 960, y: 139 / 384)
            case .sidebar: UnitPoint(x: 409.25 / 500, y: 43 / 116)
            case .harbour: UnitPoint(x: 307.66 / 420, y: 143 / 374)
            }
        }
    }

    let scene: Scene
    var animates = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let layer = RemileArtwork.image("cobalt-\(scene.rawValue)-beam", dark: scheme == .dark) {
            let beam = Image(nsImage: layer).resizable()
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
