import SwiftUI

struct RecentReadingRow: View {
    static let textInset = RemileControl.rowSpacing + RemileControl.iconSlot + RemileControl.spacing
    let url: URL
    var openedAt: Date? = nil
    var displayName: String? = nil
    var overleaf = false
    var source: String? = nil
    var compact = false
    @Environment(\.workspaceVisualTheme) private var theme

    private var kind: HomeDocumentKind { HomeDocumentKind(url: url, overleaf: overleaf) }

    private var subtitle: (text: String, spoken: String) {
        var location = source
        if !overleaf {
            let folder = url.deletingLastPathComponent().lastPathComponent
            let path = url.standardizedFileURL.path
            if folder.hasPrefix("com.apple.mail.SavedAttachment-") {
                location = "Mail attachment"
            } else if path.hasPrefix("/var/folders/") || path.hasPrefix("/private/var/folders/") {
                location = "Temporary copy"
            } else if UUID(uuidString: folder) == nil {
                location = folder
            }
        }
        guard let location, !location.isEmpty else { return (kind.rawValue, kind.rawValue) }
        let description = kind.rawValue + " · " + location
        switch kind {
        case .overleaf, .latexProject: return (description, description)
        default: return (location, description)
        }
    }

    var body: some View {
        HStack(spacing: RemileControl.spacing) {
            HomeDocumentIcon(kind: kind).scaleEffect(RemileSymbol.homeScale).foregroundStyle(theme.accent)
            let layout = compact
                ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
            layout {
                Text(displayName ?? url.lastPathComponent)
                    .font(RemileType.entryTitle).foregroundStyle(theme.ink)
                    .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                let detail = subtitle
                Text(detail.text).accessibilityLabel(detail.spoken)
                    .font(RemileType.small).foregroundStyle(theme.secondaryInk).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if let openedAt {
                Text(Self.relativeDate(openedAt)).font(RemileType.small)
                    .foregroundStyle(theme.secondaryInk).lineLimit(1)
            }
        }
        .padding(.horizontal, RemileControl.rowSpacing).padding(.vertical, compact ? 4 : 7)
        .frame(minHeight: compact ? 33 : 46)
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
        .remileHelp(url.path)
    }

    static func relativeDate(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
