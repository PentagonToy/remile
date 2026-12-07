import SwiftUI
import AppKit

enum ReaderSidebar {
    static let minimum: CGFloat = 200
    static let maximum: CGFloat = 440
    static func preferredWidth(in available: CGFloat) -> CGFloat { WorkspaceLayout.navigation(available) }
}

/// The full divider resizes a pane and keeps the collapse control available at compact widths.
struct ReaderSplit<Pane: View, Content: View>: View {
    enum Side { case leading, trailing }
    enum Sizing { case fixed, sidebar, equal, outline, files, results }
    var side: Side = .leading
    var sizing: Sizing = .fixed
    var isPresented = true
    var animatesResizing = true
    var initial: CGFloat = 280
    var minimum: CGFloat = 240
    var maximum: CGFloat = 440
    var minimumContent: CGFloat = 380
    var preferPaneWhenNarrow = false
    var label = "Sidebar"
    var revealToken = ""
    @ViewBuilder let pane: () -> Pane
    @ViewBuilder let content: () -> Content
    @StateObject private var state = SplitState()
    @State private var hoveringDivider = false
    private final class SplitState: ObservableObject {
        @Published var width: CGFloat?
        var origin: CGFloat?
        @Published var collapsed = 0
    }
    static var handleWidth: CGFloat { 24 }
    static func constrained(_ width: CGFloat, available: CGFloat, minimum: CGFloat, maximum: CGFloat, content: CGFloat) -> CGFloat {
        min(max(minimum, available - handleWidth - content), max(minimum, min(maximum, width)))
    }
    static func toggledCollapse(_ collapsed: Int, narrow: Bool, preferPane: Bool) -> Int {
        let paneVisible = collapsed > 0 || (collapsed == 0 && preferPane)
        guard narrow, paneVisible == preferPane else { return 0 }
        return paneVisible ? -1 : 1
    }
    var body: some View {
        GeometryReader { geometry in
            let preferred: CGFloat = switch sizing {
            case .sidebar: WorkspaceLayout.navigation(geometry.size.width)
            case .outline: WorkspaceLayout.outline(geometry.size.width)
            case .files: WorkspaceLayout.files(geometry.size.width)
            case .results: WorkspaceLayout.results(geometry.size.width)
            case .equal: (geometry.size.width - Self.handleWidth) / 2
            case .fixed: initial
            }
            let width = Self.constrained(state.width ?? preferred, available: geometry.size.width, minimum: minimum, maximum: maximum, content: minimumContent)
            let narrow = geometry.size.width < minimum + minimumContent + Self.handleWidth
            let gutter: CGFloat = isPresented ? Self.handleWidth : 0
            let effective: CGFloat = !isPresented ? 0 : state.collapsed < 0 ? 0 : state.collapsed > 0 ? max(0, geometry.size.width - Self.handleWidth) : narrow ? (preferPaneWhenNarrow ? max(0, geometry.size.width - Self.handleWidth) : 0) : width
            let remaining = max(0, geometry.size.width - gutter - effective)
            HStack(spacing: 0) {
                if side == .leading {
                    pane().frame(width: effective, alignment: .leading).clipped().allowsHitTesting(effective > 0).accessibilityHidden(effective == 0)
                    grip(width: width, available: geometry.size.width).frame(width: gutter).clipped().allowsHitTesting(isPresented).accessibilityHidden(!isPresented)
                    content().frame(width: remaining, alignment: .leading).clipped().allowsHitTesting(remaining > 0).accessibilityHidden(remaining == 0)
                } else {
                    content().frame(width: remaining, alignment: .leading).clipped().allowsHitTesting(remaining > 0).accessibilityHidden(remaining == 0)
                    grip(width: width, available: geometry.size.width).frame(width: gutter).clipped().allowsHitTesting(isPresented).accessibilityHidden(!isPresented)
                    pane().frame(width: effective, alignment: .leading).clipped().allowsHitTesting(effective > 0).accessibilityHidden(effective == 0)
                }
            }.frame(width: geometry.size.width, height: geometry.size.height)
                .coordinateSpace(name: "reader.split." + label)
                .transaction { if state.origin != nil { $0.animation = nil; $0.disablesAnimations = true } else if !animatesResizing { $0.animation = nil } }
                .animation(reduceMotion || !animatesResizing ? nil : RemileMotion.panel, value: state.collapsed)
                .animation(reduceMotion || !animatesResizing ? nil : RemileMotion.panel, value: isPresented)
                .onAppear {
                    let saved = UserDefaults.standard.double(forKey: WorkspaceLayout.key(label))
                    if saved.isFinite, saved >= minimum, saved <= maximum { state.width = saved }
                }
                .onChange(of: revealToken) { state.collapsed = 0 }
                .onReceive(NotificationCenter.default.publisher(for: WorkspaceLayout.didRestoreDefaults)) { _ in
                    state.width = nil
                    state.collapsed = 0
                }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private func grip(width: CGFloat, available: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(hoveringDivider || state.origin != nil ? RemileStyle.accent : RemileStyle.ink.opacity(0.14))
                .frame(width: 1).allowsHitTesting(false)
            let narrow = available < minimum + minimumContent + Self.handleWidth
            if state.collapsed != 0 || narrow {
                let paneVisible = state.collapsed > 0 || (state.collapsed == 0 && preferPaneWhenNarrow)
                let action = narrow ? (paneVisible ? "Show main pane" : "Show " + label) : "Restore split view"
                Button {
                    state.collapsed = Self.toggledCollapse(state.collapsed, narrow: narrow, preferPane: preferPaneWhenNarrow)
                } label: {
                    SymbolIcon(systemName: paneVisible == (side == .trailing) ? "chevron.right" : "chevron.left")
                        .frame(width: 14, height: 40)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 4))
                        .frame(width: Self.handleWidth, height: 44)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).remileHelp(action).accessibilityLabel(action)
            } else {
                Color.clear
                    .frame(width: Self.handleWidth)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .background(ResizeCursorRegion().allowsHitTesting(false))
                    .onHover { hoveringDivider = $0 }
                    .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("reader.split." + label)).onChanged { event in
                        if state.origin == nil { state.origin = width }
                        let delta = event.translation.width * (side == .leading ? 1 : -1)
                        state.width = Self.constrained((state.origin ?? width) + delta, available: available, minimum: minimum, maximum: maximum, content: minimumContent)
                    }.onEnded { event in
                        let proposed = (state.origin ?? width) + event.translation.width * (side == .leading ? 1 : -1)
                        if proposed < minimum * 0.55 { state.collapsed = -1 }
                        else if proposed > available - Self.handleWidth - minimumContent * 0.45 { state.collapsed = 1 }
                        state.origin = nil
                        if let width = state.width { saveWidth(width) }
                    })
                    .accessibilityElement().accessibilityLabel("Resize " + label).accessibilityValue("\(Int(width)) points")
                    .accessibilityAdjustableAction { direction in
                        state.width = Self.constrained(width + (direction == .increment ? 20 : -20), available: available, minimum: minimum, maximum: maximum, content: minimumContent)
                        if let width = state.width { saveWidth(width) }
                    }.accessibilityAction(named: "Collapse " + label) { state.collapsed = -1 }.remileHelp("Resize " + label)
            }
        }.frame(width: Self.handleWidth).frame(maxHeight: .infinity)
    }

    private func saveWidth(_ width: CGFloat) {
        UserDefaults.standard.set(Double(width), forKey: WorkspaceLayout.key(label))
    }
}
struct ResizeCursorRegion: NSViewRepresentable {
    final class Region: NSView {
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Region { let view = Region(); view.identifier = NSUserInterfaceItemIdentifier("reader.resize-grip"); return view }
    func updateNSView(_ view: Region, context: Context) { view.window?.invalidateCursorRects(for: view) }
}
