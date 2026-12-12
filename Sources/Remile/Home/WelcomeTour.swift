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
        let target: String, title: String, detail: String
    }
    static let steps = [
        Step(target: "search", title: "Search your library", detail: "Add folders to your library and find the page you need."),
        Step(target: "reference", title: "Keep your references together", detail: "Import PDFs and BibTeX to build your library."),
        Step(target: "overleaf", title: "Work on Overleaf", detail: "Open a project to sync and edit it online."),
        Step(target: "open", title: "Pick up where you left off", detail: "Open a file from your Mac or reopen a recent document from Home.")
    ]
    @AppStorage(AnimationPolicy.preference) private var animations = true
    static let completedPreference = "welcome.tourCompleted.v1"
    @AppStorage(WelcomeTour.completedPreference) private var completed = false
    @StateObject private var state: WelcomeTourProgress
    init(enabled: Bool, openGuide: @escaping () -> Void, progress: WelcomeTourProgress? = nil) {
        self.enabled = enabled; self.openGuide = openGuide
        _state = StateObject(wrappedValue: progress ?? WelcomeTourProgress())
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let enabled: Bool
    let openGuide: () -> Void
    func body(content: Content) -> some View {
        let visible = enabled && (!completed || state.replay)
        content.accessibilityHidden(visible)
            .overlayPreferenceValue(TourTarget.self) { anchors in
            if visible {
                GeometryReader { proxy in
                    let item = Self.steps[min(state.step, Self.steps.count - 1)]
                    let viewport = CGRect(origin: .zero, size: proxy.size)
                    let highlight = anchors[item.target].flatMap { Self.highlightRect(for: proxy[$0], in: viewport) }
                    ZStack {
                        SpotlightShape(hole: highlight ?? .zero)
                            .fill(.black.opacity(0.56), style: FillStyle(eoFill: true))
                            .contentShape(Rectangle()).onTapGesture {}
                        if let highlight {
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(RemileStyle.accent, lineWidth: 2)
                                .frame(width: highlight.width, height: highlight.height)
                                .position(x: highlight.midX, y: highlight.midY)
                                .allowsHitTesting(false)
                        }
                        card(item)
                            .frame(width: min(380, max(0, proxy.size.width - 32)))
                            .padding(.bottom, 20)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }
                    .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .remileReplayTour)) { _ in state.step = 0; state.replay = true }
    }
    private func card(_ item: Step) -> some View {
        let last = state.step == Self.steps.count - 1
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("\(state.step + 1) of \(Self.steps.count)").foregroundStyle(.secondary)
                    .accessibilityIdentifier("tour.step")
                Spacer()
                Button("Skip") { finish() }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }.font(RemileType.caption)
            VStack(alignment: .leading, spacing: 8) {
                Text(item.title).font(RemileType.heading).contentTransition(.opacity)
                Text(item.detail).font(RemileType.callout).contentTransition(.opacity)
            }
            .fixedSize(horizontal: false, vertical: true)
            .animation(reduceMotion || !animations ? nil : RemileMotion.feedback, value: state.step)
            HStack {
                if state.step > 0 { Button("Back") { if state.step > 0 { state.step -= 1 } } }
                if last { Button("User guide") { finish(); openGuide() } }
                Spacer()
                Button(last ? "Done" : "Next") {
                    guard !completed || state.replay else { return }
                    if state.step == Self.steps.count - 1 { finish() } else { state.step += 1 }
                }.keyboardShortcut(.defaultAction).accessibilityIdentifier("tour.next")
            }
        }
        .font(RemileType.control).buttonStyle(RemileActionStyle()).padding(20)
        .background(RemileStyle.background, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(RemileStyle.accent.opacity(0.35)))
        .shadow(color: .black.opacity(0.25), radius: 20, y: 8)
    }

    static func highlightRect(for target: CGRect, in viewport: CGRect) -> CGRect? {
        guard target.intersects(viewport), !target.isEmpty else { return nil }
        let visible = target.insetBy(dx: -5, dy: -5).intersection(viewport.insetBy(dx: 1, dy: 1))
        return visible.isEmpty ? nil : visible
    }

    private func finish() {
        completed = true; state.replay = false; state.step = 0
    }
}
private struct SpotlightShape: Shape {
    var hole: CGRect
    func path(in rect: CGRect) -> Path { var path = Path(rect); path.addRoundedRect(in: hole, cornerSize: CGSize(width: 10, height: 10)); return path }
}
