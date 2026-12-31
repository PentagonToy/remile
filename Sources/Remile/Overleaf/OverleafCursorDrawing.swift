import AppKit

extension MarkdownSourceTextView {
    func showCollaborators(_ next: [OverleafPresence.Peer]) {
        guard collaborators != next else { return }
        collaborators = next
        setNeedsDisplay(visibleRect)
        collaboratorFade?.cancel()
        collaboratorFade = nil
        guard next.contains(where: { $0.moved.timeIntervalSinceNow > -2 }) else { return }
        // Sleep between labels. Redraw only during the short fade.
        collaboratorFade = Task { [weak self] in
            while let moved = self?.collaborators.map(\.moved).filter({ $0.timeIntervalSinceNow > -2 }).min() {
                do {
                    try await Task.sleep(for: .seconds(max(0, 1.75 + moved.timeIntervalSinceNow)))
                    for _ in 0..<7 {
                        try await Task.sleep(for: .milliseconds(40))
                        if let self { self.setNeedsDisplay(self.visibleRect) }
                    }
                } catch { return }
            }
        }
    }

    /// Keep cursor paint independent of text storage, selection, Undo and hit testing.
    func drawCollaborators(in dirty: CGRect) {
        guard let window, let layout = layoutManager, let container = textContainer else { return }
        let viewport = visibleRect.intersection(bounds)
        let box = viewport.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
        let visible = layout.characterRange(forGlyphRange: layout.glyphRange(forBoundingRect: box, in: container), actualGlyphRange: nil)
        let theme = (delegate as? MarkdownEditorController)?.visualTheme ?? .current
        let font = theme == .retro ? NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
            : NSFont.systemFont(ofSize: 12, weight: .semibold)
        var labels = [CGRect]()
        var lanes = [Int: Int]()
        let now = Date()
        for peer in collaborators.sorted(by: { $0.moved > $1.moved }) {
            guard let offset = peer.offset, offset >= visible.location, offset <= NSMaxRange(visible),
                  offset <= (textStorage?.length ?? 0) else { continue }
            let screen = firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil)
            var rect = convert(window.convertFromScreen(screen), from: nil)
            guard rect.height > 0 else { continue }
            rect.origin.x = rect.minX.rounded() + CGFloat(lanes[offset, default: 0] * 2)
            lanes[offset, default: 0] += 1
            rect.size.width = 2
            guard viewport.intersects(rect) else { continue }
            let colour = peer.ink(theme)
            if dirty.intersects(rect) { colour.setFill(); rect.fill() }
            let opacity = min(1, (2 - now.timeIntervalSince(peer.moved)) * 4)
            guard opacity > 0 else { continue }
            let label = String(peer.name.prefix(20)) + (peer.name.count > 20 ? "…" : "")
            let ink = NSColor(theme.surface).withAlphaComponent(opacity)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
            let size = (label as NSString).size(withAttributes: attributes)
            let width = ceil(size.width) + 10, height = ceil(size.height) + 4
            guard width <= viewport.width else { continue }
            let right = min(rect.minX, viewport.maxX - width)
            let left = max(viewport.minX, rect.maxX - width)
            let frames = [right, left].flatMap { x in
                [rect.minY - height, rect.maxY].map { y in CGRect(x: x, y: y, width: width, height: height) }
            }
            guard let tag = frames.first(where: { frame in
                viewport.contains(frame) && !labels.contains(where: { $0.intersects(frame) })
            }) else { continue }
            labels.append(tag)
            if dirty.intersects(tag) {
                colour.withAlphaComponent(opacity).setFill()
                NSBezierPath(roundedRect: tag, xRadius: theme.controlRadius, yRadius: theme.controlRadius).fill()
                (label as NSString).draw(at: CGPoint(x: tag.minX + 5, y: tag.minY + 2), withAttributes: attributes)
            }
        }
    }
}
