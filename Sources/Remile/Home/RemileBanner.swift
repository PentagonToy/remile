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
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RemileWordmark().accessibilityHidden(true)
            Text(RemileBrand.tagline)
                .font(.system(size: 16, design: .serif))
                .foregroundStyle(RemileStyle.ink)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct HomeLighthouseBanner: View {
    var body: some View {
        GeometryReader { geometry in
            let wordmarkWidth = min(244, geometry.size.width * 0.4)
            ZStack {
                RoundedRectangle(cornerRadius: 3).strokeBorder(.primary.opacity(0.13))
                RoundedRectangle(cornerRadius: 1).inset(by: 4).strokeBorder(.primary.opacity(0.06))
                RemileWordmark(width: wordmarkWidth).accessibilityAddTraits(.isHeader)
                BannerBeacon()
            }
        }
        .allowsHitTesting(false)
    }
}
