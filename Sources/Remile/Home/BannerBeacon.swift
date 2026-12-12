import SwiftUI

/// Draw the beam in banner coordinates, independently of the small tower artwork.
struct BannerBeacon: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        GeometryReader { geometry in
            let dark = scheme == .dark
            let width = min(190, geometry.size.width * 0.24)
            let height = width * 120 / 310
            let left = geometry.size.width - width - 20
            let top = geometry.size.height - height - 12
            let lamp = CGPoint(x: left + width * 193 / 310, y: top + height * 46 / 120)
            BannerLandscape(dark: dark, tower: lamp.x, shore: top + height * 92 / 120)
            let reach = min(320, max(0, lamp.x - 328))
            if dark, reach > 0 {
                // Only this bounded canvas observes the decorative clock.
                DecorativeTimeline(preservesPhase: true) { date, _ in
                    Canvas { context, size in
                        let phase = sin(date.timeIntervalSinceReferenceDate * .pi / 3.6)
                        let centre = size.height / 2 + height * 0.24 * phase
                        let lamp = CGPoint(x: size.width, y: size.height / 2)
                        var beam = Path()
                        beam.move(to: lamp)
                        beam.addLine(to: CGPoint(x: 0, y: centre - height * 0.27))
                        beam.addLine(to: CGPoint(x: 0, y: centre + height * 0.27))
                        beam.closeSubpath()
                        context.fill(beam, with: .linearGradient(
                            Gradient(colors: [RemileStyle.accent.opacity(0), RemileStyle.accent.opacity(0.24)]),
                            startPoint: CGPoint(x: 0, y: centre), endPoint: lamp))
                    }
                }
                .frame(width: reach, height: height * 1.04)
                .position(x: lamp.x - reach / 2, y: lamp.y)
            }
            if let image = RemileArtwork.image("lighthouse", dark: dark) {
                Image(nsImage: image).resizable().scaledToFit().frame(width: width, height: height).position(x: left + width / 2, y: top + height / 2)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct BannerLandscape: View {
    let dark: Bool
    let tower: CGFloat
    let shore: CGFloat

    var body: some View {
        Canvas { context, size in
            let sky = CGPoint(x: tower - min(168, size.width * 0.16), y: 29)
            let gold = Color(nsColor: RemileStyle.amber)
            let blue = Color(nsColor: RemileStyle.navy)
            let seaStart = CGPoint(x: max(size.width * 0.34, tower - 520), y: shore)
            let seaEnd = CGPoint(x: size.width, y: shore)
            let sea = Path(CGRect(x: seaStart.x, y: shore, width: size.width - seaStart.x, height: size.height - shore))
            context.fill(sea, with: .linearGradient(
                Gradient(colors: [blue.opacity(0), blue.opacity(dark ? 0.12 : 0.23)]),
                startPoint: seaStart, endPoint: seaEnd))
            var currents = Path()
            currents.move(to: CGPoint(x: seaStart.x, y: shore + 11))
            currents.addQuadCurve(to: CGPoint(x: seaEnd.x, y: shore + 18),
                                  control: CGPoint(x: (seaStart.x + seaEnd.x) / 2, y: shore + 1))
            currents.move(to: CGPoint(x: sky.x - 24, y: shore + 23))
            currents.addQuadCurve(to: CGPoint(x: seaEnd.x, y: shore + 25),
                                  control: CGPoint(x: tower - 26, y: shore + 16))
            context.stroke(currents, with: .linearGradient(
                Gradient(colors: [.clear, blue.opacity(0.35), blue.opacity(0.10)]),
                startPoint: seaStart, endPoint: seaEnd), lineWidth: 0.8)
            let coast = Path { path in
                path.move(to: CGPoint(x: tower - 41, y: shore + 8))
                path.addQuadCurve(to: CGPoint(x: tower + 19, y: shore),
                                  control: CGPoint(x: tower - 15, y: shore - 1))
                path.addLine(to: CGPoint(x: seaEnd.x, y: shore - 5))
                path.addLine(to: CGPoint(x: seaEnd.x, y: shore + 9))
                path.closeSubpath()
            }
            context.fill(coast, with: .color(blue.opacity(dark ? 0.13 : 0.21)))
            if dark {
                let radius = 11.0
                let offset = 5.0
                let halfAngle = acos(hypot(offset, offset) / (2 * radius))
                let axis = -Double.pi / 4
                let moon = Path { path in
                    path.addArc(center: sky, radius: radius,
                                startAngle: .radians(axis + halfAngle),
                                endAngle: .radians(axis - halfAngle), clockwise: false)
                    path.addArc(center: CGPoint(x: sky.x + offset, y: sky.y - offset), radius: radius,
                                startAngle: .radians(axis + .pi + halfAngle),
                                endAngle: .radians(axis + .pi - halfAngle), clockwise: true)
                    path.closeSubpath()
                }
                context.fill(moon, with: .color(gold))
                for star in [CGPoint(x: sky.x - 40, y: 46), CGPoint(x: sky.x + 73, y: 45), CGPoint(x: sky.x + 112, y: 24)] {
                    context.fill(Path(ellipseIn: CGRect(x: star.x - 1, y: star.y - 1, width: 2, height: 2)), with: .color(gold.opacity(0.59)))
                }
            } else {
                let glow = Path(ellipseIn: CGRect(x: sky.x - 39, y: sky.y - 28, width: 78, height: 56))
                context.fill(glow, with: .radialGradient(Gradient(colors: [gold.opacity(0.16), gold.opacity(0)]),
                                                         center: sky, startRadius: 9, endRadius: 39))
                context.fill(Path(ellipseIn: CGRect(x: sky.x - 13, y: sky.y - 13, width: 26, height: 26)), with: .color(gold))
                var reflection = Path()
                reflection.move(to: CGPoint(x: sky.x - 19, y: shore + 6))
                reflection.addLine(to: CGPoint(x: sky.x + 19, y: shore + 6))
                context.stroke(reflection, with: .color(Color(nsColor: RemileStyle.gold).opacity(0.28)), lineWidth: 1)
            }
        }
    }
}
