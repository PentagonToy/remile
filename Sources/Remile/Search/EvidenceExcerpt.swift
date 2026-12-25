import SwiftUI

struct EvidenceVerdictLabel: View {
    let verdict: SearchEvidence.Verdict

    @ViewBuilder private var indicator: some View {
        switch verdict {
        case .direct: SymbolIcon(systemName: "checkmark.circle").foregroundStyle(RemileStyle.success)
        case .partial: SymbolIcon(systemName: "circle.lefthalf.filled").foregroundStyle(RemileStyle.accent)
        case .background: SymbolIcon(systemName: "info.circle").foregroundStyle(RemileStyle.secondaryInk)
        case .contradictory: SymbolIcon(systemName: "xmark.circle").foregroundStyle(RemileStyle.deletion)
        }
    }


    var body: some View {
        HStack(spacing: 5) {
            indicator.accessibilityHidden(true)
            Text(verdict.label).font(RemileType.small.weight(.semibold))
                .foregroundStyle(RemileStyle.ink).lineLimit(1)
        }
    }
}

struct EvidenceExcerpt: View {
    let hit: LibraryHit
    @State private var showsFullPassage = false

    var body: some View {
        if let verdict = hit.evidence, let assessment = hit.assessment {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    EvidenceVerdictLabel(verdict: verdict)
                    Spacer(minLength: 4)
                    Text(assessment.basis.label).font(RemileType.small)
                        .foregroundStyle(RemileStyle.secondaryInk).lineLimit(1)
                }
                if showsFullPassage {
                    ScrollView { passage(assessment, limit: nil) }
                        .frame(height: 118).scrollBounceBehavior(.basedOnSize)
                } else {
                    passage(assessment, limit: 2)
                }
                if hit.excerpt.utf8.count > 112 || assessment.reason.utf8.count > 110 {
                    Button(showsFullPassage ? "Show less" : "Show full passage") {
                        showsFullPassage.toggle()
                    }
                    .buttonStyle(.plain)
                    .font(RemileType.small)
                    .foregroundStyle(RemileStyle.accent)
                    .accessibilityValue(showsFullPassage ? "Expanded" : "Collapsed")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .onChange(of: hit.id) { showsFullPassage = false }
        }
    }

    private func passage(_ assessment: SearchEvidence.Assessment, limit: Int?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(assessment.reason).font(RemileType.caption)
                .lineLimit(limit).fixedSize(horizontal: false, vertical: true)
            if !hit.excerpt.isEmpty {
                Text("“\(hit.excerpt)”")
                    .font(.system(size: 14, design: .serif))
                    .foregroundStyle(RemileStyle.secondaryInk)
                    .lineLimit(limit).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

}
