import SwiftUI

struct WorkspaceRule: View {
    static let emphasizedExtent: CGFloat = 2
    var vertical = false
    var emphasized = false
    var subdued = false
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let thickness: CGFloat = emphasized && theme == .pop ? 1.5 : contrast == .increased ? 1 : 1 / max(1, displayScale)
        let opacity = emphasized && theme == .pop ? 0.53 : contrast == .increased ? 0.55 : subdued ? (theme == .retro ? 0.19 : 0.12) : (theme == .retro ? 0.33 : 0.17)
        let layout = vertical ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        layout {
            Rectangle()
                .fill(RemileStyle.ink.opacity(opacity))
                .frame(width: vertical ? thickness : nil, height: vertical ? nil : thickness)
            if emphasized && theme == .retro {
                Rectangle().fill(theme.field)
                    .frame(width: vertical ? thickness : nil, height: vertical ? nil : thickness)
            }
        }
        .frame(width: emphasized && vertical ? Self.emphasizedExtent : nil,
               height: emphasized && !vertical ? Self.emphasizedExtent : nil)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
