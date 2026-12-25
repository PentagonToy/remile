import SwiftUI

struct RemileProgress: View {
    enum Layout { case inline, stacked, rail }

    private let title: String?
    private let fraction: Double?
    private let layout: Layout
    private let tint: Color?

    init(_ title: String? = nil, layout: Layout = .inline, tint: Color? = nil) {
        self.title = title
        self.layout = layout
        self.tint = tint
        fraction = nil
    }

    init(_ title: String? = nil, value: Double, total: Double = 1) {
        self.title = title
        layout = .rail
        tint = nil
        fraction = total > 0 && total.isFinite && value.isFinite ? min(1, max(0, value / total)) : nil
    }

    var body: some View {
        Group {
            if let title { ProgressView(title, value: fraction) }
            else { ProgressView(value: fraction) }
        }
        .progressViewStyle(RemileProgressStyle(layout: layout, tint: tint))
    }
}

private struct RemileProgressStyle: ProgressViewStyle {
    let layout: RemileProgress.Layout
    let tint: Color?
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.controlSize) private var controlSize

    func makeBody(configuration: Configuration) -> some View {
        let color = tint ?? theme.accent
        let indicatorSize: CGFloat = controlSize == .mini ? 14 : controlSize == .small ? 16 : RemileControl.iconSlot
        let railHeight: CGFloat = controlSize == .mini || controlSize == .small ? 8 : 10
        switch layout {
        case .inline:
            HStack(spacing: RemileControl.spacing) {
                RemileProgressGlyph(theme: theme, color: color, size: indicatorSize)
                configuration.label?.frame(minHeight: RemileControl.iconSlot)
            }
        case .stacked:
            VStack(spacing: RemileControl.spacing) {
                RemileProgressGlyph(theme: theme, color: color, size: indicatorSize)
                configuration.label
            }
            .multilineTextAlignment(.center)
        case .rail:
            VStack(alignment: .leading, spacing: RemileControl.spacing) {
                configuration.label
                RemileProgressRail(theme: theme, color: color, fraction: configuration.fractionCompleted)
                    .frame(height: railHeight)
            }
        }
    }
}

private struct RemileProgressGlyph: View {
    let theme: WorkspaceVisualTheme
    let color: Color
    let size: CGFloat
    @RemileMotionDisabled private var motionDisabled
    private static let tiles = [(0, 0), (1, 0), (2, 0), (2, 1), (2, 2), (1, 2), (0, 2), (0, 1)]

    var body: some View {
        TimelineView(.animation(minimumInterval: theme == .retro ? 0.07 : 1.0 / 30, paused: motionDisabled)) { timeline in
            let elapsed = timeline.date.timeIntervalSinceReferenceDate
            if theme == .retro {
                let active = motionDisabled ? 2 : Int((elapsed / 0.14).rounded(.down)) % Self.tiles.count
                Canvas { context, bounds in
                    let tile = floor(bounds.width / 4)
                    let step = (bounds.width - tile - 2) / 2
                    for (index, position) in Self.tiles.enumerated() {
                        let opacity: Double = index == active ? 1 : (index + 1) % Self.tiles.count == active ? 0.66 : 0.35
                        let square = CGRect(x: 1 + CGFloat(position.0) * step, y: 1 + CGFloat(position.1) * step,
                                            width: tile, height: tile)
                        context.fill(Path(square), with: .color(color.opacity(opacity)))
                    }
                }
            } else {
                let rotation = motionDisabled ? 0 : elapsed.truncatingRemainder(dividingBy: 1.05) / 1.05
                ZStack {
                    Circle().strokeBorder(color.opacity(0.34), lineWidth: 2)
                    Circle().inset(by: 1).trim(from: 0, to: 0.46)
                        .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-112 + rotation * 360))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct RemileProgressRail: View {
    let theme: WorkspaceVisualTheme
    let color: Color
    let fraction: Double?
    @Environment(\.colorSchemeContrast) private var contrast
    @RemileMotionDisabled private var motionDisabled

    var body: some View {
        let border: CGFloat = theme == .pop || contrast == .increased ? 1.5 : 1
        let radius: CGFloat = theme == .pop ? 3 : 1
        let shape = RoundedRectangle(cornerRadius: radius)
        Group {
            if let fraction {
                Rectangle().fill(color).scaleEffect(x: fraction, anchor: .leading)
            } else if motionDisabled {
                segment(at: 0.5)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                    let cycle = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3.2) / 3.2
                    segment(at: (1 - cos(2 * .pi * cycle)) / 2)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: max(0, radius - border)))
        .padding(border)
        .background(theme.field, in: shape)
        .overlay {
            shape.strokeBorder(theme == .pop ? RemilePop.edge : theme.ink.opacity(contrast == .increased ? 0.72 : 0.46),
                               lineWidth: border)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func segment(at position: Double) -> some View {
        Canvas { context, size in
            let width = size.width * 0.24
            let segment = CGRect(x: (size.width - width) * position, y: 0, width: width, height: size.height)
            context.clip(to: Path(segment))
            context.fill(Path(segment), with: .color(color))
            let stripes = Path { path in
                for offset in stride(from: -size.height, through: width, by: 6) {
                    let x = segment.minX + offset
                    path.move(to: CGPoint(x: x, y: size.height))
                    path.addLine(to: CGPoint(x: x + size.height, y: 0))
                }
            }
            context.stroke(stripes, with: .color(theme.field.opacity(0.52)), lineWidth: 2)
        }
    }
}
