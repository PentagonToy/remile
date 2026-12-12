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
        ZStack(alignment: .leading) {
            LinearGradient(stops: [
                .init(color: .clear, location: 0.38),
                .init(color: dark ? RemileStyle.editorBar : Color(nsColor: RemileStyle.navy).opacity(0.13), location: 1)
            ], startPoint: .leading, endPoint: .trailing)
            BannerBeacon()
            RemileBanner(wordmarkWidth: 128)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, 26)
        }
        .background(dark ? RemileStyle.background : RemileStyle.surface)
        .clipShape(frame)
        .overlay { frame.strokeBorder(RemileStyle.divider(contrast)) }
        .allowsHitTesting(false)
    }
}
