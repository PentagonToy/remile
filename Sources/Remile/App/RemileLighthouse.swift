import SwiftUI

struct RemileLighthouse: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            DecorativeTimeline { date in
                Canvas { context, size in
                    context.scaleBy(x: size.width / 310, y: size.height / 120)
                    let lamp = CGPoint(x: 217, y: 39)
                    let centre = 52 + 31 * sin(date.timeIntervalSinceReferenceDate * .pi / 2.4)
                    var beam = Path()
                    beam.move(to: lamp)
                    beam.addLine(to: CGPoint(x: 0, y: centre - 18))
                    beam.addLine(to: CGPoint(x: 0, y: centre + 18))
                    beam.closeSubpath()
                    context.fill(beam, with: .linearGradient(Gradient(colors: [RemileStyle.accent.opacity(0), RemileStyle.accent.opacity(0.35)]), startPoint: CGPoint(x: 0, y: centre), endPoint: lamp))

                    // Let the beam pick out a line of the manuscript as it passes.
                    for row in 0..<5 {
                        let y = CGFloat(24 + row * 11)
                        let light = max(0, 1 - abs(y - (39 + (centre - 39) * 0.65)) / 13)
                        let line = CGRect(x: 33, y: y - 1.5, width: [86, 103, 93, 101, 57][row], height: 3)
                        context.fill(Path(roundedRect: line, cornerRadius: 1.5),
                                     with: .color(RemileStyle.accent.opacity(0.15 + 0.8 * light)))
                    }
                }
            }
            if let image = RemileArtwork.image("lighthouse", dark: scheme == .dark) {
                Image(nsImage: image).resizable().scaledToFit()
            }
        }.aspectRatio(310.0 / 120, contentMode: .fit).clipped().accessibilityHidden(true)
    }
}
