import SwiftUI

extension OverleafPresence.Peer {
    func ink(_ theme: WorkspaceVisualTheme) -> NSColor {
        let swatches = theme == .retro ? RemilePalette.retroPeople : RemilePalette.popPeople
        return RemileStyle.adaptiveNSColor(swatches[colour % swatches.count])
    }
}

struct OverleafPeopleButton: View {
    let project: TeXProject
    @ObservedObject var presence: OverleafPresence
    let compact: Bool
    @State private var open = false

    var body: some View {
        if let first = presence.peers.first {
            Button { open.toggle() } label: {
                HStack(spacing: 3) {
                    if compact && presence.peers.count > 1 {
                        PeerBadge(peer: first, text: "\(presence.peers.count)")
                    } else {
                        ForEach(presence.peers.prefix(3)) { peer in PeerBadge(peer: peer, text: peer.initials) }
                        if presence.peers.count > 3 {
                            Text("+\(presence.peers.count - 3)").font(RemileType.small)
                        }
                    }
                }
                .frame(minWidth: RemileControl.toolHit, minHeight: RemileControl.toolHit)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("People online")
            .accessibilityValue(Text("\(presence.peers.count)"))
            .remileHelp("Show collaborators and jump to their cursors")
            .remilePopover(isPresented: $open, dismissOnTriggerClick: true) {
                OverleafPeopleList(presence: presence) { id in
                    open = false
                    project.jumpToCollaborator(id)
                }
            }
            .onDisappear { open = false }
        }
    }

}

private struct PeerBadge: View {
    let peer: OverleafPresence.Peer
    let text: String
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        let colour = Color(nsColor: peer.ink(theme))
        return Text(verbatim: text)
            .font(.system(size: 12, weight: .semibold, design: theme == .retro ? .monospaced : .default))
            .foregroundStyle(colour).lineLimit(1).minimumScaleFactor(0.75)
            .frame(width: 24, height: 24)
            .background(colour.opacity(0.09), in: RoundedRectangle(cornerRadius: theme.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(colour, lineWidth: 1))
            .accessibilityHidden(true)
    }

}

struct OverleafPeopleList: View {
    @ObservedObject var presence: OverleafPresence
    let jump: (String) -> Void
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("People online (\(presence.peers.count))")
                .font(theme.panelHeadingFont).padding(RemileControl.rowSpacing)
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(presence.peers) { peer in
                        Button { jump(peer.id) } label: {
                            HStack(spacing: RemileControl.rowSpacing) {
                                PeerBadge(peer: peer, text: peer.initials)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: peer.name).font(RemileType.section)
                                    Text(verbatim: peer.path ?? "Online").font(RemileType.small)
                                        .foregroundStyle(theme.secondaryInk).truncationMode(.middle)
                                }.lineLimit(1)
                                Spacer(minLength: 0)
                                if peer.offset != nil { SymbolIcon(systemName: "chevron.right") }
                            }
                            .padding(.horizontal, RemileControl.rowSpacing)
                            .frame(height: 52).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(peer.offset == nil)
                        .remileHelp(peer.offset == nil ? "No cursor to show" : "Go to \(peer.name)’s cursor")
                    }
                }
            }
            .frame(height: CGFloat(min(presence.peers.count, 6)) * 52)
        }
        .frame(width: RemileControl.compactPopoverWidth)
        .foregroundStyle(theme.ink).background(theme.surface)
    }
}

extension TeXProject {
    func jumpToCollaborator(_ id: String) {
        guard let peer = collaborators.peers.first(where: { $0.id == id }),
              let file = peer.path, let source = buffers[file], let offset = peer.offset,
              offset <= source.utf16.count, isComposingSource?() != true else { return }
        let range = NSRange(location: offset, length: 0)
        guard OverleafPosition.isBoundary(offset, in: source) else { return }
        visit(.init(location: .init(file: file, line: 0, range: range), marksLine: false))
    }
}
