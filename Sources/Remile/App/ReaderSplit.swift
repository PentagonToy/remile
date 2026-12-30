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
    var narrowPanePresented: Binding<Bool>? = nil
    var label = "Sidebar"
    var revealToken = ""
    var paneSurface: Color? = nil
    var contentSurface: Color? = nil
    var dividerToolbars: (pane: CGFloat, content: CGFloat) = (0, 0)
    var dividerToolbarFocus: (pane: Bool, content: Bool) = (false, false)
    var overlaysBoundary = false
    var onCollapse: (() -> Void)? = nil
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
            let effective: CGFloat = if !isPresented { 0 }
            else if narrow, let narrowPanePresented { narrowPanePresented.wrappedValue ? max(0, geometry.size.width - Self.handleWidth) : 0 }
            else { state.collapsed < 0 ? 0 : state.collapsed > 0 ? max(0, geometry.size.width - Self.handleWidth) : narrow ? (preferPaneWhenNarrow ? max(0, geometry.size.width - Self.handleWidth) : 0) : width }
            let remaining = max(0, geometry.size.width - gutter - effective)
            let overlap = overlaysBoundary && !narrow && state.collapsed == 0 ? gutter / 2 : 0
            let handle = grip(width: width, available: geometry.size.width, drawsBackground: overlap == 0)
                .frame(width: gutter).zIndex(1)
            let main = content().frame(width: remaining + overlap, alignment: .leading).clipped()
                .allowsHitTesting(remaining > 0).accessibilityHidden(remaining == 0)
            HStack(spacing: -overlap) {
                if side == .leading {
                    paneRegion(width: effective + overlap)
                    if isPresented { handle }
                    main
                } else {
                    main
                    if isPresented { handle }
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

    private func collapsePane() {
        if let onCollapse { onCollapse() }
        else { state.collapsed = -1 }
    }

    @RemileMotionDisabled private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.displayScale) private var displayScale

    private func grip(width: CGFloat, available: CGFloat, drawsBackground: Bool) -> some View {
        let narrow = available < minimum + minimumContent + Self.handleWidth
        let canResize = state.collapsed == 0 && !narrow
        let defaultPaneVisible = state.collapsed > 0 || (state.collapsed == 0 && preferPaneWhenNarrow)
        let paneVisible = narrow ? (narrowPanePresented?.wrappedValue ?? defaultPaneVisible) : defaultPaneVisible
        let active = canResize && (hoveringDivider || state.origin != nil)
        let toolbarHeight = min(dividerToolbars.pane, dividerToolbars.content)
        let edgeStart = toolbarHeight > 0 ? toolbarHeight + 1 / max(1, displayScale) : 0
        // Extend towards the next pane without covering the leading scrollbar or widening the gutter.
        let reach: CGFloat = 6
        let gripInset: CGFloat = drawsBackground ? 0 : Self.handleWidth / 4

        return ZStack {
            if canResize {
                WorkspaceRule(vertical: true).padding(.top, edgeStart)
            }
            RoundedRectangle(cornerRadius: theme == .retro ? 0 : 1).fill(RemileStyle.secondaryInk.opacity(contrast == .increased ? 1 : 0.55))
                .frame(width: 2, height: 36)
                .opacity(active ? 1 : 0)
                .animation(!reduceMotion ? RemileMotion.feedback : nil, value: active)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if !canResize {
                let action = narrow ? (paneVisible ? "Show main pane" : "Show " + label) : "Restore split view"
                Button {
                    if narrow, let narrowPanePresented { narrowPanePresented.wrappedValue.toggle() }
                    else { state.collapsed = Self.toggledCollapse(state.collapsed, narrow: narrow, preferPane: preferPaneWhenNarrow) }
                } label: {
                    SymbolIcon(systemName: paneVisible == (side == .trailing) ? "chevron.right" : "chevron.left")
                        .frame(width: 14, height: 40)
                        .background(theme.field, in: RoundedRectangle(cornerRadius: theme.controlRadius))
                        .frame(width: Self.handleWidth, height: 44)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).remileHelp(action).accessibilityLabel(action)
            } else {
                Color.clear
                    .frame(width: Self.handleWidth - gripInset + reach)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onHover { hoveringDivider = $0 }
                    .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("reader.split." + label)).onChanged { event in
                        if state.origin == nil { state.origin = width }
                        let delta = event.translation.width * (side == .leading ? 1 : -1)
                        state.width = Self.constrained((state.origin ?? width) + delta, available: available, minimum: minimum, maximum: maximum, content: minimumContent)
                    }.onEnded { event in
                        let proposed = (state.origin ?? width) + event.translation.width * (side == .leading ? 1 : -1)
                        if proposed < minimum * 0.55 { collapsePane() }
                        else if proposed > available - Self.handleWidth - minimumContent * 0.45 { state.collapsed = 1 }
                        state.origin = nil
                        if let width = state.width { saveWidth(width) }
                    })
                    .accessibilityElement().accessibilityLabel("Resize " + label).accessibilityValue("\(Int(width)) points")
                    .accessibilityAdjustableAction { direction in
                        state.width = Self.constrained(width + (direction == .increment ? 20 : -20), available: available, minimum: minimum, maximum: maximum, content: minimumContent)
                        if let width = state.width { saveWidth(width) }
                    }.accessibilityAction(named: "Collapse " + label) { collapsePane() }.remileHelp("Resize " + label)
                    .columnResizePointer()
                    .offset(x: (gripInset + reach) / 2)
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
                    } else if !canResize {
                        // Continue the visible toolbar across the collapsed pane's handle.
                        let height = paneVisible ? dividerToolbars.pane : dividerToolbars.content
                        VStack(spacing: 0) {
                            if height > 0 {
                                WorkspaceFocusBar(focused: paneVisible ? dividerToolbarFocus.pane : dividerToolbarFocus.content)
                                    .frame(height: height)
                                WorkspaceRule()
                            }
                            (paneVisible ? paneSurface : contentSurface) ?? .clear
                        }
                    }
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
extension View {
    func columnResizePointer() -> some View { modifier(ColumnResizePointer()) }
}

private struct ColumnResizePointer: ViewModifier {
    @Environment(\.workspaceForeground) private var workspaceForeground
    @Environment(\.workspaceCoveredByModal) private var covered
    private var foreground: Bool { workspaceForeground && !covered }

    @ViewBuilder
    func body(content: Content) -> some View {
        // Keep a cursor rect at AppKit document edges and give SwiftUI the same pointer.
        let grip = content.background(ResizeCursorRegion(active: foreground).allowsHitTesting(false))
        if #available(macOS 15, *) {
            grip.pointerStyle(foreground ? .columnResize : .default)
        } else {
            grip
        }
    }
}

private struct ResizeCursorRegion: NSViewRepresentable {
    let active: Bool

    static var cursor: NSCursor {
        if #available(macOS 15, *) { return .columnResize }
        return .resizeLeftRight
    }

    final class Region: NSView {
        private var tracking: NSTrackingArea?
        var active = true {
            didSet {
                guard active != oldValue else { return }
                if !active {
                    discardCursorRects()
                    if let window, window.isKeyWindow, NSCursor.current === ResizeCursorRegion.cursor,
                       bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
                        NSCursor.arrow.set()
                    }
                }
                updateTrackingAreas()
                window?.invalidateCursorRects(for: self)
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            let rect = active ? bounds.intersection(visibleRect) : .zero
            guard tracking?.rect != rect else { return }
            if let tracking { removeTrackingArea(tracking) }
            tracking = nil
            guard !rect.isEmpty else { return }
            let area = NSTrackingArea(rect: rect, options: [.mouseMoved, .activeInKeyWindow], owner: self)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseMoved(with event: NSEvent) {
            guard active else { return }
            // Text and PDF views can change the cursor later in the same mouse event.
            DispatchQueue.main.async { [weak self] in
                guard let self, active, let window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor,
                      bounds.intersection(visibleRect).contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) else { return }
                let cursor = ResizeCursorRegion.cursor
                if NSCursor.current !== cursor { cursor.set() }
            }
        }

        override func resetCursorRects() {
            guard active else { return }
            let rect = bounds.intersection(visibleRect)
            guard !rect.isEmpty else { return }
            addCursorRect(rect, cursor: ResizeCursorRegion.cursor)
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Region {
        let view = Region()
        view.identifier = NSUserInterfaceItemIdentifier("reader.resize-grip")
        view.active = active
        return view
    }

    func updateNSView(_ view: Region, context: Context) { view.active = active }
    static func dismantleNSView(_ view: Region, coordinator: ()) { view.active = false }
}
