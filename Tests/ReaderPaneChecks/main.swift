import AppKit
import SwiftUI
import PDFKit

enum RemileStyle {
    static let ink = Color.white
    static let secondaryInk = Color.secondary
    static let accent = Color.yellow
    static let editorBar = Color.green
    static func divider(_ contrast: ColorSchemeContrast) -> Color { .white }
}
enum WorkspaceVisualTheme: CaseIterable {
    case retro, pop, print
    var field: Color { .black }
    var ink: Color { .white }
    var controlRadius: CGFloat { self == .pop ? 4 : 2 }
}
private struct WorkspaceVisualThemeKey: EnvironmentKey { static let defaultValue = WorkspaceVisualTheme.pop }
extension EnvironmentValues {
    var workspaceVisualTheme: WorkspaceVisualTheme {
        get { self[WorkspaceVisualThemeKey.self] }
        set { self[WorkspaceVisualThemeKey.self] = newValue }
    }
}
struct WorkspaceFocusBar: View {
    let focused: Bool
    var body: some View { RemileStyle.editorBar }
}
struct SymbolIcon: View {
    let systemName: String
    var body: some View { Image(systemName: systemName) }
}
@MainActor final class PaneState: ObservableObject {
    @Published var ask = true
    @Published var foreground = true
}
@MainActor final class NarrowPaneState: ObservableObject {
    @Published var pane = false
}
struct NarrowPaneHost: View {
    @ObservedObject var state: NarrowPaneState
    var body: some View {
        ReaderSplit(side: .trailing, minimum: 250, maximum: 340, minimumContent: 380,
                    narrowPanePresented: $state.pane, label: "writer tools",
                    pane: { Color.red }, content: { Color.blue })
    }
}
struct PanePDF: NSViewRepresentable {
    let document: PDFDocument
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView(); view.document = document; view.displayMode = .singlePageContinuous
        view.autoScales = false; view.scaleFactor = 1.25; return view
    }
    func updateNSView(_ view: PDFView, context: Context) { }
}
struct PaneHost: View {
    @ObservedObject var state: PaneState
    let document: PDFDocument
    var body: some View {
        ReaderSplit(side: .trailing, isPresented: state.ask, label: "project files", paneSurface: .blue,
                    pane: { Text("Ask") }, content: { PanePDF(document: document) })
            .environment(\.workspaceForeground, state.foreground)
    }
}
@MainActor func descendant(in view: NSView, matching predicate: (NSView) -> Bool) -> NSView? {
    if predicate(view) { return view }
    for subview in view.subviews {
        if let result = descendant(in: subview, matching: predicate) { return result }
    }
    return nil
}
@MainActor func pdf(in view: NSView) -> PDFView? {
    if let pdf = view as? PDFView { return pdf }
    return view.subviews.lazy.compactMap { pdf(in: $0) }.first
}
@MainActor func waitFor(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<150 { if condition() { return true }; try? await Task.sleep(for: .milliseconds(20)) }; return false
}
@MainActor func checkSurfaceBoundary(in window: NSWindow, side: ReaderSplit<Color, Color>.Side, overlay: Bool,
                                     theme: WorkspaceVisualTheme) {
    typealias Split = ReaderSplit<Color, Color>
    let split = Split(side: side, label: "Fixture resize boundary", paneSurface: .blue, contentSurface: .orange,
                      dividerToolbars: (20, 20), overlaysBoundary: overlay, pane: { Color.blue }, content: { Color.orange })
    let host = NSHostingView(rootView: split.environment(\.workspaceVisualTheme, theme))
    let size = NSSize(width: 800, height: 100)
    window.contentView = host
    window.setContentSize(size)
    host.frame.size = size
    host.layoutSubtreeIfNeeded()
    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let scale = Double(bitmap.pixelsWide) / size.width
    let paneEdge = 280 + Split.handleWidth / 2
    let seam = side == .leading ? paneEdge : size.width - paneEdge
    func findGrip(_ view: NSView) -> NSView? {
        if view.identifier?.rawValue == "reader.resize-grip" { return view }
        return view.subviews.lazy.compactMap(findGrip).first
    }
    guard let grip = findGrip(host) else { preconditionFailure("Missing resize cursor region") }
    grip.updateTrackingAreas()
    grip.updateTrackingAreas()
    let areas = grip.trackingAreas.filter { $0.owner === grip && $0.options.contains(.mouseMoved) }
    precondition(areas.count == 1 && areas[0].rect == grip.bounds.intersection(grip.visibleRect),
                 "Mouse movement stays tracked inside the visible grip after layout updates")
    let rect = grip.convert(areas[0].rect, to: host)
    let left = seam - (overlay ? 6 : 12)
    precondition(abs(rect.minX - left) < 0.5 && abs(rect.maxX - seam - 18) < 0.5,
                 "The grip extends into the next pane and preserves the scrollbar inset")
    for x in [left + 1, seam, seam + 17] {
        for y in [1.0, size.height / 2, size.height - 1] {
            precondition(rect.contains(NSPoint(x: x, y: y)), "Resize cursor covers the entire seam")
        }
    }
    precondition(grip.hitTest(.zero) == nil, "Cursor region leaves dragging to SwiftUI")
    let boundaryPixel = Int(seam * scale)
    let sampleWidth = Int(4 * scale)
    let ruleRadius = Int(ceil(scale))
    func pixel(_ x: Int) -> NSColor {
        bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)!.usingColorSpace(.deviceRGB)!
    }
    func distance(_ first: NSColor, _ second: NSColor) -> CGFloat {
        abs(first.redComponent - second.redComponent) + abs(first.greenComponent - second.greenComponent) +
            abs(first.blueComponent - second.blueComponent)
    }
    let leftColor = pixel(boundaryPixel - sampleWidth)
    let rightColor = pixel(boundaryPixel + sampleWidth)
    precondition(distance(leftColor, rightColor) > 0.3, "The panes retain distinct background colours")
    for offset in (ruleRadius + 1)...sampleWidth {
        precondition(distance(pixel(boundaryPixel - offset), leftColor) < 0.02 &&
                     distance(pixel(boundaryPixel + offset), rightColor) < 0.02, "The rule stays within the seam")
    }
    let rule = (-ruleRadius...ruleRadius).map { pixel(boundaryPixel + $0) }
    precondition(rule.contains { distance($0, leftColor) > 0.04 && distance($0, rightColor) > 0.04 },
                 "A visible divider marks the resize target")
    if overlay { return }
    let toolbarPixel = bitmap.colorAt(x: boundaryPixel, y: Int(10 * scale))!.usingColorSpace(.deviceRGB)!
    precondition(toolbarPixel.greenComponent > toolbarPixel.redComponent && toolbarPixel.greenComponent > toolbarPixel.blueComponent,
                 "The toolbar colour spans the resize target")
    print("Passed colour boundary aligns with the \(side) pane resize target")
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    let document = PDFDocument()
    for _ in 0..<8 { let page = PDFPage(); page.setBounds(NSRect(x: 0,y: 0,width: 612,height: 792),for: .mediaBox); document.insert(page,at:document.pageCount) }
    let state = PaneState(), host = NSHostingView(rootView: PaneHost(state: PaneState(),document:document))
    host.rootView = PaneHost(state: state,document:document)
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1200,height:800),styleMask:[.titled],backing:.buffered,defer:false)
    window.contentView = host; window.orderFront(nil); host.layoutSubtreeIfNeeded()
    guard await waitFor({pdf(in: host)?.bounds.width ?? 0 > 100}), let view = pdf(in:host) else { exit(1) }
    view.layoutDocumentView(); view.go(to:document.page(at:4)!)
    guard await waitFor({view.currentPage === document.page(at:4)}) else { exit(1) }
    let width = view.bounds.width
    state.ask = false; host.layoutSubtreeIfNeeded()
    guard await waitFor({view.bounds.width > width}), pdf(in:host) === view, view.currentPage === document.page(at:4), abs(view.scaleFactor-1.25)<0.001 else { print("FAILED closing Ask resets viewport");exit(1) }
    state.ask = true; host.layoutSubtreeIfNeeded()
    guard await waitFor({abs(view.bounds.width-width)<1}), pdf(in:host) === view, view.currentPage === document.page(at:4), abs(view.scaleFactor-1.25)<0.001 else { print("FAILED reopening Ask resets viewport");exit(1) }
    print("Passed Ask close/reopen retains PDFView identity, page 5 and manual zoom")
    let grip = descendant(in: host) { $0.identifier?.rawValue == "reader.resize-grip" }!
    let tooltip = descendant(in: host) { $0.toolTip == "Resize project files" }!
    func tracksMouse() -> Bool { grip.trackingAreas.contains { $0.owner === grip && $0.options.contains(.mouseMoved) } }
    grip.updateTrackingAreas()
    precondition(tracksMouse(), "The active divider receives native mouse tracking")
    state.foreground = false
    let parked = await waitFor { !tracksMouse() && tooltip.toolTip == nil }
    precondition(parked, "A parked editor releases AppKit hover tracking and tooltips")
    state.foreground = true
    let restored = await waitFor { tracksMouse() && tooltip.toolTip == "Resize project files" && pdf(in: host) === view }
    precondition(restored, "The same editor restores native hover when it returns to the foreground")
    print("Passed workspace switches release and restore AppKit hover without replacing the editor")
    window.orderOut(nil)
    for theme in WorkspaceVisualTheme.allCases {
        for overlay in [false, true] {
            checkSurfaceBoundary(in: window, side: .leading, overlay: overlay, theme: theme)
            checkSurfaceBoundary(in: window, side: .trailing, overlay: overlay, theme: theme)
        }
    }
    let narrow = NarrowPaneState()
    let narrowHost = NSHostingView(rootView: NarrowPaneHost(state: narrow))
    window.setContentSize(NSSize(width: 500, height: 100)); window.contentView = narrowHost
    narrowHost.frame.size = NSSize(width: 500, height: 100); narrowHost.layoutSubtreeIfNeeded()
    @MainActor func centreIsRed() -> Bool {
        narrowHost.layoutSubtreeIfNeeded()
        guard let bitmap = narrowHost.bitmapImageRepForCachingDisplay(in: narrowHost.bounds) else { return false }
        narrowHost.cacheDisplay(in: narrowHost.bounds, to: bitmap)
        guard let colour = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB) else { return false }
        return colour.redComponent > colour.blueComponent
    }
    precondition(!centreIsRed(), "The compact writer starts with the document visible")
    narrow.pane = true
    let showed = await waitFor { centreIsRed() }
    precondition(showed, "The inspector control shows the compact pane")
    narrow.pane = false
    let hid = await waitFor { !centreIsRed() }
    precondition(hid, "The inspector control returns to the document")
    print("Passed compact writer pane follows the shared selection")
    exit(0)
}
app.run()
