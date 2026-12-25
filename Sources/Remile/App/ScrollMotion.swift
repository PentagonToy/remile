import AppKit
import SwiftUI
import ObjectiveC
import QuartzCore

/// Coalesce stepped wheel input. Precise trackpad input keeps AppKit's own momentum.
struct ScrollEase {
    var position: CGFloat
    var target: CGFloat
    mutating func add(_ delta: CGFloat, lower: CGFloat, upper: CGFloat) { target = min(upper, max(lower, target + delta)) }
    mutating func advance(seconds: TimeInterval) -> CGFloat {
        position += (target - position) * CGFloat(1 - exp(-min(0.05, max(0, seconds)) / 0.055))
        if abs(target - position) < 0.25 { position = target }
        return position
    }
}

final class NativeScrollMotion {
    private final class DisplayTarget: NSObject {
        weak var motion: NativeScrollMotion?
        init(_ motion: NativeScrollMotion) { self.motion = motion }
        @objc func advance(_ link: CADisplayLink) { motion?.tick(at: link.targetTimestamp) }
    }

    private static var association: UInt8 = 0
    private static let displayTimeout: TimeInterval = 0.1
    private weak var scroll: NSScrollView?
    private var monitor: Any?
    private var displayLink: CADisplayLink?
    private var frameTimer: Timer?
    private var ease: ScrollEase?
    private var horizontalEase: ScrollEase?
    private var lastTick: TimeInterval = 0
    @discardableResult static func attach(_ scroll: NSScrollView) -> NativeScrollMotion {
        if let motion = objc_getAssociatedObject(scroll, &association) as? NativeScrollMotion { return motion }
        let motion = NativeScrollMotion(scroll)
        objc_setAssociatedObject(scroll, &association, motion, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return motion
    }
    static func detach(_ scroll: NSScrollView) {
        if let motion = objc_getAssociatedObject(scroll, &association) as? NativeScrollMotion {
            motion.stop()
            if let monitor = motion.monitor { NSEvent.removeMonitor(monitor); motion.monitor = nil }
        }
        objc_setAssociatedObject(scroll, &association, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
    private init(_ scroll: NSScrollView) {
        self.scroll = scroll
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }; return self.handle(event)
        }
    }
    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let scroll, scroll.window === event.window else { return event }
        guard event.type == .scrollWheel else { stop(); return event }
        guard Self.ownsWheel(at: event.locationInWindow, in: scroll) else { return event }
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              !event.hasPreciseScrollingDeltas, event.phase.isEmpty, event.momentumPhase.isEmpty,
              AnimationPolicy.enabled(),
              abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX), event.deltaY != 0 else { stop(); return event }
        return move(by: event.deltaY) ? nil : event
    }
    /// An obscured preview must not intercept input intended for the panel above it.
    static func ownsWheel(at point: NSPoint, in scroll: NSScrollView) -> Bool {
        guard !scroll.isHiddenOrHasHiddenAncestor, let root = scroll.window?.contentView else { return false }
        var hit = root.hitTest(root.convert(point, from: nil))
        while let view = hit {
            if let owner = view as? NSScrollView { return owner === scroll }
            hit = view.superview
        }
        return false
    }
    @discardableResult func move(by wheelDelta: CGFloat) -> Bool {
        guard AnimationPolicy.enabled(), let scroll, let window = scroll.window, window.isVisible,
              let document = scroll.documentView else { return false }
        let clip = scroll.contentView, range = clip.documentRect
        let lower = range.minY, upper = max(lower, range.maxY - clip.bounds.height)
        guard upper > lower else { return false }
        horizontalEase = nil
        if ease == nil { ease = ScrollEase(position: clip.bounds.origin.y, target: clip.bounds.origin.y) }
        ease?.add(wheelDelta * max(1, scroll.verticalLineScroll) * (document.isFlipped ? -1 : 1), lower: lower, upper: upper)
        guard let ease, abs(ease.target - ease.position) > 0.1 else { stop(); return false }
        startFrameUpdates(in: window)
        return true
    }

    func scroll(to y: CGFloat, x: CGFloat? = nil, animated: Bool = true) {
        guard let scroll, y.isFinite else { return }
        let clip = scroll.contentView
        let origin = clip.bounds.origin
        let requested = CGRect(origin: NSPoint(x: x ?? origin.x, y: y), size: clip.bounds.size)
        let target = clip.constrainBoundsRect(requested).origin
        stop()
        guard animated, let window = scroll.window,
              AnimationPolicy.enabled(), hypot(target.x - origin.x, target.y - origin.y) > 0.25 else {
            clip.scroll(to: target); scroll.reflectScrolledClipView(clip)
            return
        }
        ease = ScrollEase(position: origin.y, target: target.y)
        if x != nil { horizontalEase = ScrollEase(position: origin.x, target: target.x) }
        startFrameUpdates(in: window)
    }

    private func startFrameUpdates(in window: NSWindow) {
        guard displayLink == nil, frameTimer == nil else { return }
        lastTick = CACurrentMediaTime()
        // SyncTeX can position a source or preview before the window is ordered in.
        guard window.isVisible, window.screen != nil else { startFrameTimer(); return }
        let target = DisplayTarget(self)
        let link = window.displayLink(target: target, selector: #selector(DisplayTarget.advance(_:)))
        displayLink = link
        link.add(to: .main, forMode: .common)
        watchDisplayLink()
    }

    private func watchDisplayLink() {
        let timer = Timer(timeInterval: Self.displayTimeout, repeats: false) { [weak self] _ in
            self?.recoverStalledDisplayLink()
        }
        frameTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func recoverStalledDisplayLink() {
        guard let displayLink else { return }
        if CACurrentMediaTime() - lastTick < Self.displayTimeout {
            watchDisplayLink()
            return
        }
        // A covered or inactive window may stop delivering display frames.
        displayLink.invalidate()
        self.displayLink = nil
        startFrameTimer()
    }

    private func startFrameTimer() {
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            self?.tick(at: CACurrentMediaTime())
        }
        frameTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func tick(at now: TimeInterval) {
        guard let scroll, scroll.window != nil,
              scroll.documentView != nil, AnimationPolicy.enabled() else { stop(); return }
        guard now > lastTick else { return }
        let clip = scroll.contentView
        guard let yTarget = ease?.target else { stop(); return }
        let requested = NSPoint(x: horizontalEase?.target ?? clip.bounds.minX, y: yTarget)
        let target = clip.constrainBoundsRect(CGRect(origin: requested, size: clip.bounds.size)).origin
        ease?.target = target.y
        horizontalEase?.target = target.x
        let elapsed = now - lastTick
        let x = horizontalEase?.advance(seconds: elapsed) ?? clip.bounds.minX
        guard let y = ease?.advance(seconds: elapsed) else { stop(); return }
        lastTick = now
        let position = NSPoint(x: x, y: y)
        if position != clip.bounds.origin {
            clip.scroll(to: position); scroll.reflectScrolledClipView(clip)
        }
        if ease?.position == ease?.target, horizontalEase?.position == horizontalEase?.target { stop() }
    }
    private func stop() {
        displayLink?.invalidate()
        displayLink = nil
        frameTimer?.invalidate()
        frameTimer = nil
        ease = nil
        horizontalEase = nil
    }

    deinit {
        displayLink?.invalidate()
        frameTimer?.invalidate()
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}

/// Find native scroll views only within this surface, including SwiftUI Form's scroll view.
private struct ScrollMotionAttachment: NSViewRepresentable {
    final class Marker: NSView {
        private var configurationPending = false
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); configure() }
        func configure() {
            guard !configurationPending else { return }
            configurationPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.configurationPending = false
                guard self.window != nil else { return }
                var scope: NSView? = self.superview
                while let parent = scope {
                    if Self.containsScroll(parent) { ReaderScrolling.configure(parent); return }
                    scope = parent.superview
                }
            }
        }
        private static func containsScroll(_ view: NSView) -> Bool { view is NSScrollView || view.subviews.contains(where: containsScroll) }
    }
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) { view.configure() }
}
extension View {
    func smoothScrolling() -> some View { background(ScrollMotionAttachment().allowsHitTesting(false)) }
}
