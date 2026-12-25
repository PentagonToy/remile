import SwiftUI

@MainActor enum DecorativeMotionDiagnostics {
    private(set) static var ticks: UInt64 = 0
    static func rendered() { ticks &+= 1 }
}

/// A bounded clock for slow artwork. No display link, polling or inactive-window timer.
struct DecorativeTimeline<Content: View>: View {
    @ViewBuilder let content: (Date) -> Content
    @RemileMotionDisabled private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.controlActiveState) private var focus
    @StateObject private var clock = DecorativeClock()
    private var moves: Bool { !reduceMotion && phase == .active && focus == .key }
    var body: some View {
        content(clock.date)
            .onAppear { clock.run(moves) }
            .onChange(of: moves) { _, enabled in clock.run(enabled) }
            .onDisappear { clock.stop() }
    }
}

@MainActor final class DecorativeClock: ObservableObject {
    @Published var date = Date(timeIntervalSinceReferenceDate: 0)
    private var timer: Timer?
    private var lastTick: TimeInterval?
    private var phaseTime = DecorativePhaseTime()
    func run(_ enabled: Bool, interval: TimeInterval = 1.0 / 12) {
        guard enabled else { stop(); return }
        guard timer == nil else { return }
        lastTick = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                DecorativeMotionDiagnostics.rendered()
                let now = ProcessInfo.processInfo.systemUptime
                self.phaseTime.advance(by: max(0, now - (self.lastTick ?? now)))
                self.date = self.phaseTime.date
                self.lastTick = now
            }
        }
        timer.tolerance = interval * 0.2
        RunLoop.main.add(timer, forMode: .common); self.timer = timer
    }
    func stop() { timer?.invalidate(); timer = nil; lastTick = nil }
    deinit { timer?.invalidate() }
}
