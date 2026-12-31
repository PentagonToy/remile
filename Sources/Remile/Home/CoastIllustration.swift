import SwiftUI

struct CoastIllustration: View {
    let scene: CoastScene
    var animates = true
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let style = theme == .pop ? "cobalt" : theme.rawValue.lowercased()
        GeometryReader { geometry in
            if let image = RemileArtwork.image("\(style)-\(scene.rawValue)", dark: scheme == .dark) {
                let viewport = geometry.size
                let height = max(viewport.height, viewport.width / scene.aspectRatio)
                let width = height * scene.aspectRatio
                // Trim mostly the open water on the left. Keep the boat and lantern in view.
                let crop = min(max(0, width - viewport.width) * 0.6, width * 0.30)
                Image(nsImage: image).resizable().interpolation(theme == .retro ? .none : .high)
                    .frame(width: width, height: height)
                    .overlay { BeaconLight(scene: scene, animates: animates && scene != .sidebar && theme != .print) }
                    .position(x: width / 2 - crop, y: viewport.height / 2)
            }
        }
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Keep the light separate from the plate so the lantern stays still during the sweep.
struct BeaconLight: View {
    let scene: CoastScene
    var animates = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if scheme == .dark, let light = Self.light {
            GeometryReader { geometry in
                let size = geometry.size
                let origin = scene.anchor
                let x = size.width * origin.x
                let y = size.height * origin.y
                let reach = scene == .sidebar ? x - size.width * 0.39 : x * 1.14
                // A fixed aperture at the glass, with a tighter cone in the square harbour.
                let unit = size.height / scene.bounds.height
                let beam = Image(decorative: light, scale: 1).resizable().interpolation(.high)
                    .frame(width: reach, height: 128 * unit + reach * 0.13)
                Group {
                    if animates {
                        DecorativeTimeline { date in
                            let angle = 2.2 * sin(date.timeIntervalSinceReferenceDate * .pi / 4.8)
                            beam.rotationEffect(.degrees(angle), anchor: .trailing)
                        }
                    } else {
                        beam
                    }
                }
                .position(x: x - reach / 2, y: y)
                let halo = 82 * unit
                Circle().fill(RadialGradient(colors: [.init(.sRGB, red: 1, green: 0.86, blue: 0.53, opacity: 0.29),
                                                      .clear], center: .center, startRadius: 0, endRadius: halo / 2))
                    .frame(width: halo, height: halo)
                    .position(x: x + 13 * unit, y: y)
            }
            .clipped().allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    // A bright core scatters into a wider halo. Both fade to zero at the far end.
    private static let light: CGImage? = {
        let width = 512, height = 172
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for column in 0..<width {
            let d = 1 - Double(column) / Double(width - 1)
            let spread = 6.5 + 32 * d
            let transmission = pow(1 - d, 1.42) / (1 + 1.65 * d)
            for row in 0..<height {
                let radius = (Double(row) + 0.5 - Double(height) / 2) / spread
                let r2 = radius * radius
                let glow = 0.62 * exp(-1.15 * r2) + 0.15 * exp(-0.36 * r2) + 0.18 * exp(-1.65 * r2 * r2)
                let alpha = transmission * glow
                let i = (row * width + column) * 4
                pixels[i] = UInt8(255 * alpha)
                pixels[i + 1] = UInt8(223 * alpha)
                pixels[i + 2] = UInt8(153 * alpha)
                pixels[i + 3] = pixels[i]
            }
        }
        guard let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }()
}
