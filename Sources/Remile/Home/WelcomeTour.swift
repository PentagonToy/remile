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
    static let transitionDelay = Duration.milliseconds(600)
    @Published var step = 0
    @Published var replay = false
    @Published var transitioning = false
}

/// The home screen provides anchors. The tour owns only presentation and completion.
@MainActor struct WelcomeTour: ViewModifier {
    struct Step {
        let target: String, title: String, detail: String
    }
    static let steps = [
        Step(target: "open", title: "Your documents, close at hand", detail: "Open a document. Read, highlight and ask."),
        Step(target: "search", title: "Search your library", detail: "Add folders to your library. Find the matching page."),
        Step(target: "reference", title: "Keep your references together", detail: "Drop PDFs or BibTeX. Organise references, review duplicates and copy citations."),
        Step(target: "writer", title: "Start with a blank page", detail: "Write a document. Adjust its page layout as you go."),
        Step(target: "markdown", title: "Write in Markdown", detail: "Write a note. Switch to reading when you’re ready."),
        Step(target: "latex", title: "Work with LaTeX", detail: "Edit your source. Compile a PDF. Follow errors to the line."),
        Step(target: "overleaf", title: "Keep Overleaf within reach", detail: "Open a project and edit as usual. remile syncs changes and flags overlaps that need your input."),
        Step(target: "tools", title: "A few useful tools", detail: "Convert, compress or combine your documents."),
        Step(target: "settings", title: "Make it yours", detail: "Choose your appearance, storage and workspace preferences."),
        Step(target: "guide", title: RemileBrand.tagline, detail: "Return here whenever you need a hand.")
    ]
    @AppStorage(AnimationPolicy.preference) private var animations = true
    static let completedPreference = "welcome.tourCompleted.v1"
    @AppStorage(WelcomeTour.completedPreference) private var completed = false
    @StateObject private var state: WelcomeTourProgress
    let onFirstFinish: () -> Void
    init(enabled: Bool, openGuide: @escaping () -> Void, progress: WelcomeTourProgress? = nil, onFirstFinish: @escaping () -> Void = {}) {
        self.enabled = enabled; self.openGuide = openGuide; self.onFirstFinish = onFirstFinish
        _state = StateObject(wrappedValue: progress ?? WelcomeTourProgress())
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let enabled: Bool
    let openGuide: () -> Void
    func body(content: Content) -> some View {
        content.overlayPreferenceValue(TourTarget.self) { anchors in
            if enabled && (!completed || state.replay) {
                GeometryReader { proxy in
                    let item = Self.steps[min(state.step, Self.steps.count - 1)]
                    let viewport = CGRect(origin: .zero, size: proxy.size)
                    let highlight = anchors[item.target].flatMap { Self.highlightRect(for: proxy[$0], in: viewport) }
                    let target = highlight ?? CGRect(x: viewport.midX, y: viewport.midY, width: 0, height: 0)
                    Group {
                        let width = min(340.0, max(240.0, proxy.size.width - 32))
                        let x = min(max(width / 2 + 16, target.midX), proxy.size.width - width / 2 - 16)
                        let y = target.maxY + 260 < proxy.size.height ? target.maxY + 132 : max(140, target.minY - 132)
                        ZStack(alignment: .topLeading) {
                            SpotlightShape(hole: highlight ?? .zero).fill(.black.opacity(0.56), style: FillStyle(eoFill: true)).contentShape(Rectangle()).onTapGesture {}
                            RoundedRectangle(cornerRadius: 10).strokeBorder(highlight == nil ? .clear : RemileStyle.accent, lineWidth: 2).frame(width: target.width, height: target.height).position(x: target.midX, y: target.midY).allowsHitTesting(false)
                            VStack(alignment: .leading, spacing: 14) {
                                HStack { Text("\(state.step + 1) of \(Self.steps.count)").foregroundStyle(.secondary).accessibilityIdentifier("tour.step"); Spacer(); Button("Skip") { finish() }.buttonStyle(.plain).keyboardShortcut(.cancelAction) }.font(RemileType.caption)
                                Text(item.title).font(RemileType.heading).contentTransition(.opacity)
                                Text(item.detail).contentTransition(.opacity).font(RemileType.callout).fixedSize(horizontal: false, vertical: true)
                                HStack {
                                    if state.step > 0 { Button("Back") { state.step -= 1 }.disabled(state.transitioning) }
                                    Spacer()
                                    Button(state.step == Self.steps.count - 1 ? "Done" : "Next") { if state.step == Self.steps.count - 1 { finish() } else { state.step += 1 } }.keyboardShortcut(.defaultAction).accessibilityIdentifier("tour.next").disabled(state.transitioning)
                                    if state.step == Self.steps.count - 1 { Button("User guide") { finish(); openGuide() } }
                                }
                            }.font(RemileType.control).buttonStyle(RemileActionStyle()).padding(20).frame(width: width).background(RemileStyle.background, in: RoundedRectangle(cornerRadius: 16)).overlay(RoundedRectangle(cornerRadius: 16).stroke(RemileStyle.accent.opacity(0.35))).shadow(color: .black.opacity(0.25), radius: 20, y: 8).position(x: x, y: y)
                        }.accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
                        .animation(reduceMotion || !animations ? nil : RemileMotion.tour, value: state.step)
                        .task(id: state.step) {
                            state.transitioning = !reduceMotion && animations
                            guard state.transitioning else { return }
                            do { try await Task.sleep(for: WelcomeTourProgress.transitionDelay) } catch { return }
                            state.transitioning = false
                        }
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .remileReplayTour)) { _ in state.step = 0; state.replay = true }
    }
    static func highlightRect(for target: CGRect, in viewport: CGRect) -> CGRect? {
        guard target.intersects(viewport), !target.isEmpty else { return nil }
        let visible = target.insetBy(dx: -5, dy: -5).intersection(viewport.insetBy(dx: 1, dy: 1))
        return visible.isEmpty ? nil : visible
    }

    private func finish() {
        let isFirstFinish = !completed
        state.transitioning = false; completed = true; state.replay = false; state.step = 0
        if isFirstFinish { onFirstFinish() }
    }
}
private struct SpotlightShape: Shape {
    var hole: CGRect
    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(.init(hole.origin.x, hole.origin.y), .init(hole.width, hole.height)) }
        set { hole = CGRect(x: newValue.first.first, y: newValue.first.second, width: newValue.second.first, height: newValue.second.second) }
    }
    func path(in rect: CGRect) -> Path { var path = Path(rect); path.addRoundedRect(in: hole, cornerSize: CGSize(width: 10, height: 10)); return path }
}
