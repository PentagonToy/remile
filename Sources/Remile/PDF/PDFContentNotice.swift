import SwiftUI

/// Shows extraction feedback over the canvas without taking keyboard focus.
struct PDFContentNoticeOverlay<Canvas: View>: View {
    @ViewBuilder let canvas: (@escaping (PDFContentMenu.Notice?) -> Void) -> Canvas
    @Environment(\.workspaceVisualTheme) private var theme
    @State private var notice: PDFContentMenu.Notice?

    var body: some View {
        canvas { next in
            // The PDF view can clear its notice while SwiftUI is applying a document update.
            DispatchQueue.main.async { notice = next }
        }
        .overlay(alignment: .bottom) {
            if let notice {
                ViewThatFits(in: .horizontal) {
                    row(notice).fixedSize(horizontal: true, vertical: false)
                    row(notice)
                }
                .modifier(RemileDialogSurface())
                .frame(maxWidth: 360)
                .padding(.horizontal, 12).padding(.bottom, 18)
            }
        }
    }

    private func row(_ notice: PDFContentMenu.Notice) -> some View {
        HStack(spacing: RemileControl.spacing) {
            if notice.cancel != nil {
                RemileProgress().controlSize(.small).accessibilityHidden(true)
            }
            Text(notice.text).fixedSize(horizontal: false, vertical: true)
            if let cancel = notice.cancel {
                Button("Cancel", role: .cancel, action: cancel)
                    .buttonStyle(RemileActionStyle(emphasis: .quiet))
            }
        }
        .font(theme.controlFont)
        .foregroundStyle(theme.ink).tint(theme.accent)
        .padding(.horizontal, 12).padding(.vertical, RemileControl.spacing)
    }
}
