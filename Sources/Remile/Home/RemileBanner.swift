import SwiftUI

struct RemileWordmark: View {
    var width: CGFloat = 112
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if let image = RemileArtwork.image("wordmark", dark: scheme == .dark) {
                Image(nsImage: image).resizable().scaledToFit().frame(width: width)
            } else {
                Text("remile.").font(.system(size: width * 0.277, weight: .semibold, design: .serif))
            }
        }.accessibilityLabel("remile.")
    }
}

struct RemileBanner: View {
    var wordmarkWidth: CGFloat = 112

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RemileWordmark(width: wordmarkWidth).accessibilityHidden(true)
            Text(RemileBrand.tagline)
                .font(.system(size: 16, design: .serif))
                .foregroundStyle(RemileStyle.ink)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct HomeLighthouseBanner: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = scheme == .dark
        let frame = RoundedRectangle(cornerRadius: RemileRadius.card)
        GeometryReader { geometry in
            let size = geometry.size
            let scale = size.height / 224
            let lamp = CGPoint(x: size.width - 96 * scale, y: 100 * scale)
            let reach = min(629 * scale, max(0, lamp.x - min(245, size.width * 0.60)))
            if let artwork = RemileArtwork.image("home-banner", dark: dark) {
                ZStack(alignment: .leading) {
                    Image(nsImage: artwork)
                        .resizable()
                        .frame(width: 1960 * scale, height: size.height)
                        .frame(width: size.width, alignment: .trailing)
                        .accessibilityHidden(true)
                    if dark, reach > 0 {
                        BannerBeacon()
                            .frame(width: reach, height: 140 * scale)
                            .position(x: lamp.x - reach / 2, y: lamp.y)
                    }
                    caption(compact: size.width < 420)
                        .padding(.leading, 26)
                }
                .frame(width: size.width, height: size.height, alignment: .leading)
            } else {
                RemileBanner(wordmarkWidth: 128)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.leading, 26)
                    .frame(maxHeight: .infinity, alignment: .leading)
            }
        }
        .background(dark ? RemileStyle.background : RemileStyle.surface)
        .clipShape(frame)
        .overlay { frame.strokeBorder(RemileStyle.divider(contrast)) }
        .allowsHitTesting(false)
    }

    private func caption(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: -1) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("remile").tracking(-0.75)
                Text(".").foregroundStyle(RemileStyle.brand)
            }
            .font(.custom("Baskerville", size: compact ? 48 : 61))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("remile.")
            .accessibilityAddTraits(.isHeader)
            Text(RemileBrand.tagline)
                .font(.custom("Baskerville", size: 15))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(RemileStyle.ink)
    }
}
