import SwiftUI

struct SearchWaitingView: View {
    @RemileMotionDisabled private var reduceMotion
    var startedAt = Date()
    var stop: (() -> Void)? = nil
    var body: some View {
        VStack(spacing: 14) {
            RemileLighthouse().frame(width: 230, height: 90)
            if !reduceMotion { ProgressView().progressViewStyle(.linear) }
            Text("Somewhere in these pages, a few words are waiting…")
                .font(RemileType.callout).lineLimit(1).minimumScaleFactor(0.75)
            TimelineView(.periodic(from: startedAt, by: 1)) { tick in
                Text("\(max(0, tick.date.timeIntervalSince(startedAt)), specifier: "%.0f") s elapsed")
                    .font(RemileType.caption).monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            if let stop { Button("Stop search", action: stop).buttonStyle(.bordered) }
        }.frame(maxWidth: 460).padding(24)
    }
}
