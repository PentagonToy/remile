import SwiftUI

struct RemileBrandCard: View {
    var inset: CGFloat = 0
    @AppStorage("editor.sidebarArtwork") private var visible = true
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        if visible {
            let frame = RoundedRectangle(cornerRadius: theme.cardRadius)
            CoastBanner()
                .clipShape(frame)
                .overlay {
                    if theme == .retro { frame.strokeBorder(theme.ink.opacity(contrast == .increased ? 0.6 : 0.38)) }
                }
                .popFrame(theme == .pop, radius: theme.cardRadius)
                .frame(maxWidth: 288)
                .frame(maxWidth: .infinity)
                .padding(inset)
        }
    }
}

/// Render the same static scene in the sidebar and the appearance picker.
struct CoastBanner: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        Rectangle().fill(theme.field)
            .aspectRatio(RetroCoastArtwork.Frame.sidebar.aspectRatio, contentMode: .fit)
            .overlay {
                if theme == .pop, let image = RemileArtwork.image("cobalt-sidebar", dark: scheme == .dark) {
                    Image(nsImage: image).resizable().scaledToFill()
                        .overlay { CobaltBeaconLight(scene: .sidebar, animates: false) }
                } else {
                    RetroCoastPicture(frame: .sidebar)
                }
            }
            .clipped()
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    let size = min(24, geometry.size.height * 0.39)
                    Text("remile\(RemileBrand.period(in: theme))")
                        .font(.system(size: size, weight: .semibold, design: .serif))
                        .foregroundStyle(theme.ink)
                        .padding(.leading, geometry.size.width * 0.05)
                        .frame(height: geometry.size.height * 0.78)
                }
            }
            .accessibilityHidden(true)
    }
}

struct EditorSidebarFooter: View {
    let title: String
    var showsArtwork = true
    let action: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsArtwork { RemileBrandCard() }
            Button(action: action) {
                SymbolLabel(title, systemImage: "gearshape").font(RemileType.callout).frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(RemileToolStyle())
        }.padding(12)
    }
}
