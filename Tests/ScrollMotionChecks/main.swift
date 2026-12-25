import AppKit
@_cdecl("__isPlatformVersionAtLeast")
public func hostVersionAtLeast(_ major: Int32, _ minor: Int32, _ patch: Int32) -> Int32 {
 ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: Int(major), minorVersion: Int(minor), patchVersion: Int(patch))) ? 1 : 0
}
final class FlippedDocument: NSView { override var isFlipped: Bool { true } }
let app=NSApplication.shared;app.setActivationPolicy(.prohibited)
@MainActor func wait(_ condition: () -> Bool) async -> Bool {for _ in 0..<100 {if condition(){return true};try? await Task.sleep(for:.milliseconds(15))};return false}
Task { @MainActor in
 func position(at intervals: [TimeInterval]) -> CGFloat {
  var ease = ScrollEase(position: 0, target: 480)
  for interval in intervals { _ = ease.advance(seconds: interval) }
  return ease.position
 }
 let reference = position(at: Array(repeating: 1.0 / 60, count: 15))
 let faster = position(at: Array(repeating: 1.0 / 120, count: 30))
 let mixed = position(at: Array(repeating: [1.0 / 60, 1.0 / 120], count: 10).flatMap { $0 })
 precondition(abs(reference - faster) < 0.01 && abs(reference - mixed) < 0.01,
              "Equal elapsed time must produce equal scrolling at 60 Hz, 120 Hz and across a rate change")
 print("Passed equal scroll distance at 60 Hz, 120 Hz and a mixed refresh rate")
 let scroll=NSScrollView(frame:NSRect(x:0,y:0,width:400,height:240));scroll.hasVerticalScroller=true
 scroll.documentView=FlippedDocument(frame:NSRect(x:0,y:0,width:380,height:1200))
 let window=NSWindow(contentRect:scroll.frame,styleMask:[.titled],backing:.buffered,defer:false);window.contentView=scroll;window.orderFront(nil)
 let motion=NativeScrollMotion.attach(scroll);precondition(motion===NativeScrollMotion.attach(scroll))
 let point = scroll.convert(NSPoint(x: 100, y: 100), to: nil)
 precondition(NativeScrollMotion.ownsWheel(at: point, in: scroll))
 let overlay = NSScrollView(frame: NSRect(x: 40, y: 40, width: 260, height: 160))
 overlay.documentView = FlippedDocument(frame: NSRect(x: 0, y: 0, width: 240, height: 900))
 scroll.addSubview(overlay)
 let coveredPoint = overlay.convert(NSPoint(x: 50, y: 50), to: nil)
 precondition(!NativeScrollMotion.ownsWheel(at: coveredPoint, in: scroll))
 precondition(NativeScrollMotion.ownsWheel(at: coveredPoint, in: overlay))
 overlay.isHidden = true
 precondition(!NativeScrollMotion.ownsWheel(at: coveredPoint, in: overlay))
 precondition(NativeScrollMotion.ownsWheel(at: coveredPoint, in: scroll))
 overlay.removeFromSuperview()
 print("Passed wheel ownership for visible, covered, nested and hidden scroll views")
 let defaults = UserDefaults(suiteName: "remile.motion-checks." + UUID().uuidString)!
 precondition(AnimationPolicy.enabled(defaults: defaults, reduceMotion: false))
 defaults.set(false, forKey: AnimationPolicy.preference)
 precondition(!AnimationPolicy.enabled(defaults: defaults, reduceMotion: false))
 defaults.set(true, forKey: AnimationPolicy.preference)
 precondition(!AnimationPolicy.enabled(defaults: defaults, reduceMotion: true))
 print("Passed motion default, explicit off and system Reduced Motion policy")
 if AnimationPolicy.enabled() {
  precondition(motion.move(by:-4));let started=await wait{scroll.contentView.bounds.minY>0};precondition(started)
  precondition(motion.move(by:-4));let settled=await wait{abs(scroll.contentView.bounds.minY-80)<0.3};precondition(settled,"Stepped input did not accumulate smoothly")
  precondition(motion.move(by:-10000));let maxY=scroll.documentView!.bounds.maxY-scroll.contentView.bounds.height
  let clamped=await wait{abs(scroll.contentView.bounds.minY-maxY)<0.3};precondition(clamped,"Scroll escaped document bounds")
  print("Passed native clip-view wheel coalescing, settling and document-bound clamping")
  precondition(motion.move(by: 6))
  ReaderScrolling.detach(scroll)
  let detachedY = scroll.contentView.bounds.minY
  try? await Task.sleep(for: .milliseconds(120))
  precondition(scroll.contentView.bounds.minY == detachedY, "Detached scrolling must stop immediately")
  precondition(NativeScrollMotion.attach(scroll) !== motion, "Reattaching gets a fresh event monitor")
  window.orderOut(nil)
  let hidden = NativeScrollMotion.attach(scroll)
  hidden.scroll(to: 320)
  let hiddenSettled = await wait { abs(scroll.contentView.bounds.minY - 320) < 0.3 }
  precondition(hiddenSettled, "A document jump should settle before the window reaches a display")
  window.orderFront(nil)
  hidden.scroll(to: 220)
  let visibleSettled = await wait { abs(scroll.contentView.bounds.minY - 220) < 0.3 }
  precondition(visibleSettled, "The same window should scroll after it returns to a display")
  let screens = NSScreen.screens
  for (index, screen) in screens.enumerated() {
   let frame = screen.visibleFrame
   let y: CGFloat = index.isMultiple(of: 2) ? 320 : 420
   hidden.scroll(to: y)
   window.setFrameOrigin(NSPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
   let settled = await wait { window.screen?.frame == screen.frame && abs(scroll.contentView.bounds.minY - y) < 0.3 }
   precondition(settled, "Scrolling must finish after moving the test window to a display")
  }
  print("Passed native scroll on \(screens.count) connected display(s)")
  ReaderScrolling.detach(scroll)
  print("Passed immediate scroll teardown, reattachment and hidden and visible document jumps")
 } else {print("Reduced Motion active: animation assertions skipped; native bypass retained")}
 window.orderOut(nil);exit(0)
}
app.run()
