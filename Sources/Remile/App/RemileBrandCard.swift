import SwiftUI

struct RemileBrandCard: View {
    @AppStorage("editor.sidebarArtwork") private var visible = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if visible, let image = RemileArtwork.image("sidebar-banner", dark: scheme == .dark) {
            Image(nsImage: image).resizable().scaledToFit().accessibilityHidden(true)
                .frame(maxWidth: 288)
                .frame(maxWidth: .infinity)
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
