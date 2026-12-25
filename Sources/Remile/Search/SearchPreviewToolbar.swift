import SwiftUI

struct SearchPreviewToolbar<Title: View, Action: View, Evidence: View, Tools: View>: View {
    let location: String
    let navigation: SearchResultNavigation?
    let zoom: ReaderZoom
    var textZoom = false
    @ViewBuilder let title: () -> Title
    @ViewBuilder let action: () -> Action
    @ViewBuilder let evidence: () -> Evidence
    @ViewBuilder let tools: () -> Tools

    var body: some View {
        SearchPreviewHeaderLayout {
            title()
            action()
            controls
            VStack(spacing: 4, content: evidence)
        }
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                resultPosition.fixedSize(horizontal: true, vertical: false)
                if let navigation { navigation }
                Spacer(minLength: 0)
                zoomControls()
                tools()
            }
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    resultPosition
                    Spacer(minLength: 0)
                    if let navigation { navigation }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        zoomControls()
                        Spacer(minLength: 0)
                        tools()
                    }
                    HStack(spacing: 4) {
                        zoomControls(compact: true)
                        Spacer(minLength: 0)
                        tools()
                    }
                    VStack(alignment: .trailing, spacing: 4) {
                        zoomControls(compact: true)
                        tools()
                    }.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
    }

    private func zoomControls(compact: Bool = false) -> some View {
        ReaderZoomControls(zoom: zoom, text: textZoom, zoomCommandsInMenu: !textZoom, compact: compact)
    }

    private var resultPosition: some View {
        Group {
            if let navigation { navigation.metadata(location) }
            else { Text(location).lineLimit(1) }
        }.font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
    }
}

/// Keep the title, reference action and controls mounted as the preview changes width.
private struct SearchPreviewHeaderLayout: Layout {
    private let gap = RemileControl.spacing
    private let rowGap: CGFloat = 4

    private struct Placement {
        let origin: CGPoint
        let size: CGSize
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
            ?? subviews.prefix(3).reduce(2 * gap) { $0 + $1.sizeThatFits(.unspecified).width }
        let frames = arrange(width: width, subviews: subviews)
        return CGSize(width: width, height: frames.map { $0.origin.y + $0.size.height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, arrange(width: bounds.width, subviews: subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.origin.x, y: bounds.minY + frame.origin.y),
                       anchor: .topLeading, proposal: .init(frame.size))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Placement] {
        let action = subviews[1].sizeThatFits(.unspecified)
        let evidence = subviews[3].sizeThatFits(.init(width: width, height: nil))
        let title = subviews[0].sizeThatFits(.unspecified)
        let room = width - title.width - action.width - 2 * gap

        if evidence.height == 0 && room >= subviews[2].sizeThatFits(.unspecified).width {
            let controls = subviews[2].sizeThatFits(.init(width: room, height: nil))
            let height = max(title.height, controls.height, action.height)
            return [
                Placement(origin: CGPoint(x: 0, y: (height - title.height) / 2), size: title),
                Placement(origin: CGPoint(x: width - action.width, y: (height - action.height) / 2), size: action),
                Placement(origin: CGPoint(x: title.width + gap, y: (height - controls.height) / 2),
                          size: CGSize(width: room, height: controls.height)),
                Placement(origin: .zero, size: .zero),
            ]
        }

        let titleWidth = max(0, width - action.width - gap)
        let wrappedTitle = subviews[0].sizeThatFits(.init(width: titleWidth, height: nil))
        let headerHeight = max(wrappedTitle.height, action.height)
        let evidenceTop = headerHeight + rowGap
        let controlsTop = evidenceTop + (evidence.height == 0 ? 0 : evidence.height + rowGap)
        let controls = subviews[2].sizeThatFits(.init(width: width, height: nil))
        return [
            Placement(origin: .zero, size: CGSize(width: titleWidth, height: wrappedTitle.height)),
            Placement(origin: CGPoint(x: max(0, width - action.width), y: 0), size: action),
            Placement(origin: CGPoint(x: 0, y: controlsTop), size: CGSize(width: width, height: controls.height)),
            Placement(origin: CGPoint(x: 0, y: evidenceTop), size: CGSize(width: width, height: evidence.height)),
        ]
    }
}
