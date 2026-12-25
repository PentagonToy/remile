import SwiftUI

struct DocumentQueueRow: View {
    let index: Int
    let count: Int
    let url: URL
    var detail: String? = nil
    var selected = false
    var choose: (() -> Void)? = nil
    let move: (Int) -> Void
    let remove: () -> Void
    var drop: ((URL) -> Bool)? = nil
    @State private var targeted = false

    var body: some View {
        HStack(spacing: RemileControl.spacing) {
            Text("\(index + 1)").font(RemileType.caption.monospacedDigit())
                .foregroundStyle(RemileStyle.secondaryInk).frame(minWidth: 18)
            if let choose { Button(action: choose) { draggableName }.buttonStyle(.plain) }
            else { draggableName }
            Spacer(minLength: 0)
            Button(action: remove) {
                SymbolIcon(systemName: "xmark", pointSize: RemileSymbol.detailSize)
                    .foregroundStyle(RemileStyle.secondaryInk)
            }
            .buttonStyle(RemileToolStyle())
            .accessibilityLabel("Remove \(url.lastPathComponent)")
            .remileHelp("Remove from list")
        }
        .accessibilityAction(named: "Move up") { if index > 0 { move(-1) } }
        .accessibilityAction(named: "Move down") { if index + 1 < count { move(1) } }
        .padding(.horizontal, RemileControl.spacing)
        .frame(minHeight: RemileControl.toolHit)
        .background(selected || targeted ? RemileStyle.accent.opacity(0.14) : .clear,
                    in: RoundedRectangle(cornerRadius: RemileRadius.control))
        .dropDestination(for: String.self) { items, _ in
            guard items.count == 1, let url = items.first.flatMap(URL.init(string:)) else { return false }
            return drop?(url) ?? false
        } isTargeted: { targeted = $0 && drop != nil }
    }

    @ViewBuilder private var draggableName: some View {
        if drop != nil { name.draggable(url.absoluteString) }
        else { name }
    }

    private var name: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(url.lastPathComponent).font(RemileType.callout).lineLimit(1).truncationMode(.middle)
                .remileHelp(url.lastPathComponent)
            if let detail { Text(detail).font(RemileType.caption).foregroundStyle(RemileStyle.warning).lineLimit(2) }
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            .contextMenu {
                Button("Move up") { move(-1) }.disabled(index == 0)
                Button("Move down") { move(1) }.disabled(index + 1 == count)
            }
    }
}
