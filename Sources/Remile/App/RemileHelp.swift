import SwiftUI
import AppKit

enum RemileHints {
    static let overleafToken = "Create a Git authentication token."
    static let chatGPTPlan = "No separate API bill from remile. Your ChatGPT plan and credit settings apply."
    static let showCLIEdits = "Show CLI edits"
    static func history(_ shown: Bool) -> String { shown ? "Close local edit history" : "Compare with an earlier local version" }
    static func logs(_ shown: Bool) -> String { shown ? "Return to PDF preview" : "Show compiler errors, warnings and terminal output" }
}

extension EnvironmentValues {
    @Entry var workspaceForeground = true
    @Entry var workspaceCoveredByModal = false
}

private struct WorkspaceHelp: ViewModifier {
    @Environment(\.workspaceForeground) private var foreground
    @Environment(\.workspaceCoveredByModal) private var covered
    let text: String?

    func body(content: Content) -> some View {
        let tooltip = foreground && !covered ? text : nil
        content.help(tooltip ?? "").background(NativeToolTip(text: tooltip)).accessibilityHint(tooltip ?? "")
    }
}

private struct NativeToolTip: NSViewRepresentable {
    let text: String?

    final class Surface: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.setAccessibilityElement(false)
        view.setAccessibilityHidden(true)
        view.toolTip = text
        return view
    }

    func updateNSView(_ view: Surface, context: Context) {
        if view.toolTip != text { view.toolTip = text }
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.toolTip = nil }
}

/// All hover guidance uses the native macOS tooltip, including AppKit controls.
extension View {
    func remileHelp(_ text: String?) -> some View { modifier(WorkspaceHelp(text: text)) }
}
