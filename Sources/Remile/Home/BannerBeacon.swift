import SwiftUI

/// The beam is the only layer that redraws on the decorative clock.
struct BannerBeacon: View {
    private static let stops: [Gradient.Stop] = [
        .init(color: Color(red: 0.83, green: 0.57, blue: 0.25).opacity(0), location: 0),
        .init(color: Color(red: 0.83, green: 0.57, blue: 0.25).opacity(0.027), location: 0.115),
        .init(color: Color(red: 0.83, green: 0.57, blue: 0.25).opacity(0.06), location: 0.37),
        .init(color: Color(red: 0.85, green: 0.62, blue: 0.35).opacity(0.33), location: 0.672),
        .init(color: Color(red: 0.91, green: 0.67, blue: 0.40).opacity(0.63), location: 0.894),
        .init(color: Color(red: 1.0, green: 0.83, blue: 0.58).opacity(0.94), location: 1)
    ]

    var body: some View {
        DecorativeTimeline(preservesPhase: true) { date, _ in
            Canvas { context, size in
                let phase = sin(date.timeIntervalSinceReferenceDate * .pi / 3.6)
                let lamp = CGPoint(x: size.width, y: size.height / 2)
                let centre = lamp.y + size.height * 0.12 * phase
                let spread = size.height * 0.39
                let tip = size.width * 0.084
                let beam = Path { path in
                    path.move(to: CGPoint(x: lamp.x, y: lamp.y - 0.55))
                    path.addLine(to: CGPoint(x: tip, y: centre - spread))
                    path.addQuadCurve(to: CGPoint(x: tip, y: centre + spread),
                                      control: CGPoint(x: 0, y: centre))
                    path.addLine(to: CGPoint(x: lamp.x, y: lamp.y + 0.55))
                    path.closeSubpath()
                }
                context.fill(beam, with: .linearGradient(
                    Gradient(stops: Self.stops),
                    startPoint: CGPoint(x: 0, y: centre), endPoint: lamp))
            }
        }
        .accessibilityHidden(true)
    }
}
