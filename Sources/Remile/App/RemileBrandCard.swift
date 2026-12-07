import SwiftUI

struct RemileBrandCard: View {
    enum Layout { case banner, lighthouse }

    let layout: Layout
    @AppStorage("editor.sidebarArtwork") private var visible = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if visible {
            switch layout {
            case .banner:
                artwork("banner")
                    .frame(maxWidth: 288)
                    .frame(maxWidth: .infinity)
            case .lighthouse:
                VStack(spacing: 4) {
                    artwork("lighthouse")
                    Text(RemileBrand.tagline)
                        .font(.system(size: 16, design: .serif))
                        .foregroundStyle(RemileStyle.brand)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14).frame(maxWidth: .infinity)
                .overlay {
                    RoundedRectangle(cornerRadius: RemileRadius.card)
                        .strokeBorder(RemileStyle.ink.opacity(0.13))
                        .allowsHitTesting(false)
                }
            }
        }
    }

    @ViewBuilder private func artwork(_ kind: String) -> some View {
        if let image = RemileArtwork.image(kind, dark: scheme == .dark) {
            Image(nsImage: image).resizable().scaledToFit().accessibilityHidden(true)
        }
    }
}

struct EditorSidebarFooter: View {
    let title: String
    let action: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RemileBrandCard(layout: .banner)
            Button(action: action) {
                SymbolLabel(title, systemImage: "gearshape").font(RemileType.callout).frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(RemileToolStyle())
        }.padding(12)
    }
}
