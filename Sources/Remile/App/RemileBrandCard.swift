import SwiftUI

struct RemileBrandCard: View {
    var inset: CGFloat = 0
    @AppStorage("editor.sidebarArtwork") private var visible = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        if visible {
            let frame = RoundedRectangle(cornerRadius: theme.cardRadius)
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
                if theme == .pop {
                    Text("remile.")
                        .font(.system(size: 19, weight: .semibold, design: .serif))
                        .foregroundStyle(theme.primaryInk)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(theme.primaryFill)
                        .popFrame(radius: 3, depth: 2)
                        .padding(.leading, 7)
                } else {
                    Text("remile.")
                        .font(.system(size: 23, weight: .medium, design: .serif))
                        .foregroundStyle(theme.ink)
                        .padding(.leading, 9)
                }
            }
            .padding(4)
            .background(theme.field, in: frame)
            .clipShape(frame)
            .overlay {
                if theme == .retro { frame.strokeBorder(theme.ink.opacity(contrast == .increased ? 0.6 : 0.38)) }
            }
            .popFrame(theme == .pop, radius: theme.cardRadius, depth: 3)
            .frame(maxWidth: 288)
            .frame(maxWidth: .infinity)
            .padding(inset)
            .accessibilityHidden(true)
        }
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
