import AppKit
import ObjectiveC

enum RemileScrollbars {
    private static let installation: Void = {
        NSScrollView.installRemileScrollbars()
    }()

    static func install() { _ = installation }

    static func colour(dark: Bool, highlighted: Bool) -> UInt32 {
        if dark { return highlighted ? 0x8798A8 : 0x637587 }
        return highlighted ? 0x6E6153 : 0x8B7D6D
    }

    static func webStyle(dark: Bool) -> String {
        let thumb = String(format: "#%06X", colour(dark: dark, highlighted: false))
        let hover = String(format: "#%06X", colour(dark: dark, highlighted: true))
        let contrast = dark ? "#B4C0CA" : "#52616D"
        return """
        ::-webkit-scrollbar{width:13px;height:13px;background:transparent} \
        ::-webkit-scrollbar-track,::-webkit-scrollbar-corner{background:transparent} \
        ::-webkit-scrollbar-thumb{background:\(thumb);background-clip:padding-box;border:solid transparent;border-radius:8px} \
        ::-webkit-scrollbar-thumb:vertical{border-width:0 5px} \
        ::-webkit-scrollbar-thumb:horizontal{border-width:5px 0} \
        ::-webkit-scrollbar-thumb:hover,::-webkit-scrollbar-thumb:active{background-color:\(hover)} \
        ::-webkit-scrollbar-thumb:vertical:hover,::-webkit-scrollbar-thumb:vertical:active{border-width:0 4px} \
        ::-webkit-scrollbar-thumb:horizontal:hover,::-webkit-scrollbar-thumb:horizontal:active{border-width:4px 0} \
        @media(prefers-contrast:more){::-webkit-scrollbar-thumb{background-color:\(contrast)}}
        """
    }
}

private extension NSScrollView {
    static func installRemileScrollbars() {
        // AppKit, SwiftUI and PDFKit create scroll views with their own lifecycles.
        // Set the public scroller slots after AppKit has created and sized them.
        guard let tile = class_getInstanceMethod(NSScrollView.self, #selector(tile)),
              let remileTile = class_getInstanceMethod(NSScrollView.self, #selector(remileTile)) else { return }
        method_exchangeImplementations(tile, remileTile)
    }

    @objc dynamic func remileTile() {
        remileTile()
        guard !(window is NSSavePanel) else { return }
        if hasVerticalScroller, let scroller = verticalScroller, type(of: scroller) == NSScroller.self {
            verticalScroller = RemileScroller(replacing: scroller)
        }
        if hasHorizontalScroller, let scroller = horizontalScroller, type(of: scroller) == NSScroller.self {
            horizontalScroller = RemileScroller(replacing: scroller)
        }
    }
}

private final class RemileScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    convenience init(replacing native: NSScroller) {
        self.init(frame: native.frame)
        controlSize = native.controlSize
        knobStyle = native.knobStyle
        scrollerStyle = native.scrollerStyle
        doubleValue = native.doubleValue
        knobProportion = native.knobProportion
        isEnabled = native.isEnabled
    }

    override func drawKnobSlot(in rect: NSRect, highlight: Bool) {}

    override func drawKnob() {
        guard let window else { return }
        let knob = rect(for: .knob)
        guard isEnabled, !knob.isEmpty else { return }

        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let hovered = NSApp.isActive && visibleRect.contains(pointer)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let vertical = bounds.height > bounds.width
        let minEdge = vertical ? knob.minX : knob.minY
        let maxEdge = vertical ? knob.maxX : knob.maxY
        let preferredCentre = vertical ? bounds.midX : bounds.midY
        // AppKit clips overlay drawing to the native knob rect.
        let maxWidth = min(5, maxEdge - minEdge)
        let centre = min(maxEdge - maxWidth / 2, max(minEdge + maxWidth / 2, preferredCentre))
        let width = min(maxWidth, hovered || highContrast ? 5 : 3)
        let pill = vertical
            ? NSRect(x: centre - width / 2, y: knob.minY, width: width, height: knob.height)
            : NSRect(x: knob.minX, y: centre - width / 2, width: knob.width, height: width)
        let ink = highContrast
            ? (dark ? 0xB4C0CA : 0x52616D)
            : RemileScrollbars.colour(dark: dark, highlighted: hovered)
        let colour = NSColor(srgbRed: CGFloat((ink >> 16) & 255) / 255,
                             green: CGFloat((ink >> 8) & 255) / 255,
                             blue: CGFloat(ink & 255) / 255, alpha: 1)
        colour.setFill()
        NSBezierPath(roundedRect: pill, xRadius: width / 2, yRadius: width / 2).fill()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hover { removeTrackingArea(hover) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInActiveApp, .enabledDuringMouseDrag], owner: self, userInfo: nil)
        addTrackingArea(area)
        hover = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        needsDisplay = true
    }

    private var hover: NSTrackingArea?
}
