import SwiftUI

struct CompactReferenceTitle: View {
    let record: ReferenceRecord
    let library: String?

    private var byline: String {
        let values = [record.shortContributors, record.year, ReferenceColumn.publication.value(record)]
        return values.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(record.displayTitle).font(RemileType.callout.weight(.medium))
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text(byline.isEmpty ? ReferenceKind.classify(record).label : byline)
                    .lineLimit(1).layoutPriority(1)
                if let library {
                    Text("·").accessibilityHidden(true)
                    Text(library).lineLimit(1)
                }
            }.font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
