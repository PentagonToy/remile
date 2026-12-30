import SwiftUI

extension Notification.Name { static let remileReplayTour = Notification.Name("remile.replayTour") }

struct TourTarget: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) { value.merge(nextValue(), uniquingKeysWith: { _, new in new }) }
}
extension View {
    func tourTarget(_ id: String) -> some View { transformAnchorPreference(key: TourTarget.self, value: .bounds) { targets, anchor in targets[id] = anchor }.id(id) }
}

final class WelcomeTourProgress: ObservableObject {
    @Published var step = 0
    @Published var replay = false
}

/// The home screen provides anchors. The tour owns only presentation and completion.
@MainActor struct WelcomeTour: ViewModifier {
    struct Step {
        let target: String
        let title: String
        let detail: String
        let symbol: String?
        var codeExample: String? = nil
    }
    static let steps = [
        Step(target: "open", title: "Open a document",
             detail: "Choose a file or drop it here. Use Continue to reopen your latest document.", symbol: "folder"),
        Step(target: "search", title: "Search your library",
             detail: "Add folders to index PDFs and Markdown. Enter keywords to find passages.",
             symbol: "sparkle.magnifyingglass"),
        Step(target: "surf", title: "Find papers",
             detail: "Search by title or DOI, then add papers to the tray.", symbol: "water.waves"),
        Step(target: "reference", title: "Manage references",
             detail: "Import PDFs or BibTeX. In LaTeX, type inside the braces:",
             symbol: "books.vertical", codeExample: "\\cite{}"),
        Step(target: "overleaf", title: "Work on Overleaf projects",
             detail: "Connect your account, then open a project to edit and compile it.",
             symbol: "leaf"),
        Step(target: "shelter", title: "Keep a note",
             detail: "Open Shelter and choose New note. Your edits save as you write.",
             symbol: nil),
        Step(target: "settings", title: "Choose your style",
             detail: "Open Settings and choose Retro or Pop in Appearance.", symbol: "gearshape")
    ]
    static let completedPreference = "welcome.tourCompleted.v1"
    @AppStorage(WelcomeTour.completedPreference) private var completed = false
    @StateObject private var state: WelcomeTourProgress
    init(enabled: Bool, progress: WelcomeTourProgress? = nil) {
        self.enabled = enabled
        _state = StateObject(wrappedValue: progress ?? WelcomeTourProgress())
    }
    @RemileMotionDisabled private var reduceMotion
    @Environment(\.workspaceVisualTheme) private var theme
    let enabled: Bool
    func body(content: Content) -> some View {
        let visible = enabled && state.replay
        content.accessibilityHidden(visible)
            .overlayPreferenceValue(TourTarget.self) { anchors in
            if visible {
                GeometryReader { proxy in
                    let item = Self.steps[min(state.step, Self.steps.count - 1)]
                    let viewport = CGRect(origin: .zero, size: proxy.size)
                    let highlight = anchors[item.target].flatMap { Self.highlightRect(for: proxy[$0], in: viewport) }
                    let focus = highlight ?? CGRect(x: viewport.midX, y: viewport.maxY, width: 0, height: 0)
                    TourSpotlight(focus: focus, radius: theme.controlRadius) {
                        card(item)
                    }
                    .animation(reduceMotion ? nil : .timingCurve(0.22, 0.7, 0.25, 1, duration: 0.46), value: state.step)
                    .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .remileReplayTour)) { _ in state.step = 0; state.replay = true }
    }
    private func card(_ item: Step) -> some View {
        let last = state.step == Self.steps.count - 1
        let frame = RoundedRectangle(cornerRadius: theme == .retro ? theme.cardRadius : 14)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(state.step + 1) of \(Self.steps.count)").monospacedDigit()
                    .foregroundStyle(RemileStyle.secondaryInk)
                    .accessibilityIdentifier("tour.step")
                Spacer()
                Button("Skip") { finish() }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }
            .font(theme == .retro ? .system(size: 12, design: .monospaced) : RemileType.caption)
            .frame(height: RemileControl.iconSlot)
            .overlay(alignment: .bottom) {
                if theme == .retro { WorkspaceRule().offset(y: RemileControl.rowSpacing / 2) }
            }
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(item.title)
                } icon: {
                    if let symbol = item.symbol { SymbolIcon(systemName: symbol) }
                    else { ActionArtwork(.shelter) }
                }.font(RemileType.heading).contentTransition(.opacity)
                Text(item.detail).font(RemileType.callout).contentTransition(.opacity)
                if let example = item.codeExample {
                    Text(verbatim: example).font(.system(.callout, design: .monospaced))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(theme.pane, in: RoundedRectangle(cornerRadius: theme.controlRadius))
                        .accessibilityLabel("Backslash cite, open brace, close brace")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .animation(reduceMotion ? nil : RemileMotion.feedback, value: state.step)
            HStack {
                if state.step > 0 { Button("Back") { if state.step > 0 { state.step -= 1 } } }
                Spacer()
                Button(last ? "Done" : "Next") {
                    guard state.replay else { return }
                    if state.step == Self.steps.count - 1 { finish() } else { state.step += 1 }
                }
                .buttonStyle(RemileActionStyle(emphasis: .primary))
                .keyboardShortcut(.defaultAction).accessibilityIdentifier("tour.next")
            }
        }
        .font(theme.controlFont).buttonStyle(RemileActionStyle()).padding(16)
        .background(theme == .retro ? theme.toolbar : theme.field, in: frame)
        .overlay(frame.strokeBorder(RemileStyle.ink.opacity(theme == .retro ? 0.42 : 0.18)))
        .shadow(color: .black.opacity(0.24), radius: theme == .retro ? 5 : 14, y: theme == .retro ? 2 : 5)
    }

    static func highlightRect(for target: CGRect, in viewport: CGRect) -> CGRect? {
        guard target.intersects(viewport), !target.isEmpty else { return nil }
        let visible = target.intersection(viewport.insetBy(dx: 1, dy: 1))
        return visible.isEmpty ? nil : visible
    }

    nonisolated static func cardOrigin(for focus: CGRect, card: CGSize, in viewport: CGRect) -> CGPoint {
        let inset = viewport.insetBy(dx: 16, dy: 16)
        let x = min(max(inset.minX, focus.midX - card.width / 2), max(inset.minX, inset.maxX - card.width))
        let below = focus.maxY + 12
        let above = focus.minY - 12 - card.height
        let y = below + card.height <= inset.maxY ? below : above
        return CGPoint(x: x, y: min(max(inset.minY, y), max(inset.minY, inset.maxY - card.height)))
    }

    private func finish() {
        completed = true; state.replay = false; state.step = 0
    }
}

private struct TourSpotlight<Card: View>: View, Animatable {
    var focus: CGRect
    let radius: CGFloat
    @ViewBuilder let card: () -> Card

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(.init(focus.minX, focus.minY), .init(focus.width, focus.height)) }
        set {
            focus = CGRect(x: newValue.first.first, y: newValue.first.second,
                           width: newValue.second.first, height: newValue.second.second)
        }
    }

    var body: some View {
        ZStack {
            SpotlightShape(hole: focus, radius: radius)
                .fill(.black.opacity(0.52), style: FillStyle(eoFill: true))
                .contentShape(Rectangle()).onTapGesture {}
            RoundedRectangle(cornerRadius: radius)
                .strokeBorder(RemileStyle.accent, lineWidth: 1.5)
                .frame(width: max(0, focus.width), height: max(0, focus.height))
                .position(x: focus.midX, y: focus.midY)
                .allowsHitTesting(false)
            TourCardLayout(focus: focus) { card() }
        }
    }
}

private struct TourCardLayout: Layout {
    let focus: CGRect

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let card = subviews.first else { return }
        let width = min(360, max(0, bounds.width - 32))
        let suggestion = ProposedViewSize(width: width, height: nil)
        let size = card.sizeThatFits(suggestion)
        let target = focus.offsetBy(dx: bounds.minX, dy: bounds.minY)
        card.place(at: WelcomeTour.cardOrigin(for: target, card: size, in: bounds),
                   anchor: .topLeading, proposal: suggestion)
    }
}

private struct SpotlightShape: Shape {
    var hole: CGRect
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        if !hole.isEmpty { path.addRoundedRect(in: hole, cornerSize: CGSize(width: radius, height: radius)) }
        return path
    }
}
