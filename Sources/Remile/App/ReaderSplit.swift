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
    var paneSurface: Color? = nil
    var contentSurface: Color? = nil
    var dividerToolbars: (pane: CGFloat, content: CGFloat) = (0, 0)
    var dividerToolbarFocus: (pane: Bool, content: Bool) = (false, false)
    var overlaysBoundary = false
    @ViewBuilder let pane: () -> Pane
    @ViewBuilder let content: () -> Content
    @StateObject private var state = SplitState()
    @State private var hoveringDivider = false
    private final class SplitState: ObservableObject {
        @Published var width: CGFloat?
        @Published var origin: CGFloat?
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
            let overlap = overlaysBoundary && !narrow && state.collapsed == 0 ? gutter / 2 : 0
            let handle = grip(width: width, available: geometry.size.width, drawsBackground: overlap == 0)
                .frame(width: gutter).clipped().allowsHitTesting(isPresented).accessibilityHidden(!isPresented)
                .zIndex(overlap > 0 ? 1 : 0)
            let main = content().frame(width: remaining + overlap, alignment: .leading).clipped()
                .allowsHitTesting(remaining > 0).accessibilityHidden(remaining == 0)
            HStack(spacing: -overlap) {
                if side == .leading {
                    paneRegion(width: effective + overlap)
                    handle
                    main
                } else {
                    main
                    handle
                    paneRegion(width: effective + overlap)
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
    private func paneRegion(width: CGFloat) -> some View {
        pane().frame(width: width, alignment: .leading)
            .background(paneSurface ?? .clear).clipped()
            .allowsHitTesting(width > 0).accessibilityHidden(width == 0)
    }

    @RemileMotionDisabled private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private func grip(width: CGFloat, available: CGFloat, drawsBackground: Bool) -> some View {
        let narrow = available < minimum + minimumContent + Self.handleWidth
        let canResize = state.collapsed == 0 && !narrow
        let paneVisible = state.collapsed > 0 || (state.collapsed == 0 && preferPaneWhenNarrow)
        let active = canResize && (hoveringDivider || state.origin != nil)
        let showsRule = contrast == .increased || (paneSurface == nil && contentSurface == nil)
        // Keep the overlapping grip off the leading pane's scrollbar.
        let gripInset: CGFloat = drawsBackground ? 0 : Self.handleWidth / 4

        return ZStack {
            if canResize, let paneSurface, let contentSurface {
                PaneBoundary(leading: side == .leading ? paneSurface : contentSurface,
                             trailing: side == .leading ? contentSurface : paneSurface)
                    .padding(.top, max(dividerToolbars.pane, dividerToolbars.content))
            }
            if showsRule {
                Capsule().fill(RemileStyle.divider(contrast))
                    .frame(width: contrast == .increased ? 1 : 0.75)
                    .padding(.vertical, contrast == .increased ? 0 : 6)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            Capsule().fill(RemileStyle.secondaryInk.opacity(contrast == .increased ? 1 : 0.55))
                .frame(width: 2, height: 36)
                .opacity(active ? 1 : 0)
                .animation(!reduceMotion ? RemileMotion.feedback : nil, value: active)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if !canResize {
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
                    .frame(width: Self.handleWidth - gripInset)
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
                    .offset(x: gripInset / 2)
            }
        }.frame(width: Self.handleWidth).frame(maxHeight: .infinity)
            .background {
                Group {
                    if canResize && drawsBackground {
                        HStack(spacing: 0) {
                            if side == .leading {
                                dividerHalf(paneSurface, toolbarHeight: dividerToolbars.pane, focused: dividerToolbarFocus.pane)
                                dividerHalf(contentSurface, toolbarHeight: dividerToolbars.content, focused: dividerToolbarFocus.content)
                            } else {
                                dividerHalf(contentSurface, toolbarHeight: dividerToolbars.content, focused: dividerToolbarFocus.content)
                                dividerHalf(paneSurface, toolbarHeight: dividerToolbars.pane, focused: dividerToolbarFocus.pane)
                            }
                        }
                    } else if !canResize && paneVisible { paneSurface }
                }.allowsHitTesting(false)
            }
    }

    private func dividerHalf(_ surface: Color?, toolbarHeight: CGFloat, focused: Bool) -> some View {
        VStack(spacing: 0) {
            if toolbarHeight > 0 { WorkspaceFocusBar(focused: focused).frame(height: toolbarHeight) }
            surface ?? .clear
        }.frame(width: Self.handleWidth / 2)
    }

    private func saveWidth(_ width: CGFloat) {
        UserDefaults.standard.set(Double(width), forKey: WorkspaceLayout.key(label))
    }
}
/// Blend adjacent workspace surfaces at their shared edge.
struct PaneBoundary: View {
    static let width: CGFloat = 8
    let leading: Color
    let trailing: Color
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        LinearGradient(colors: [leading, trailing], startPoint: .leading, endPoint: .trailing)
            .frame(width: Self.width)
            .opacity(contrast == .increased ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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
