import SwiftUI
import AppKit

/// A narrow colour cue keeps long project titles readable. Names remain one click away.
struct OverleafTagMark: View {
    let tags: [OverleafWebClient.Tag]
    @StateObject private var state = Presentation()
    private final class Presentation: ObservableObject { @Published var expanded = false }
    var body: some View {
        if !tags.isEmpty {
            Button { state.expanded.toggle() } label: {
                HStack(spacing: 2) {
                    ForEach(tags.prefix(3)) { tag in Capsule().fill(Self.tint(tag.color)).frame(width: 3, height: 18) }
                    if tags.count > 3 { Text("+\(tags.count - 3)").font(.system(size: 9)).foregroundStyle(.secondary) }
                }.padding(.horizontal, 3).frame(minWidth: 12, minHeight: 24)
            }.buttonStyle(.plain).accessibilityLabel("Project tags: " + tags.map(\.name).joined(separator: ", "))
                .remilePopover(isPresented: $state.expanded, dismissOnTriggerClick: true) {
                    let list = VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
                        ForEach(tags) { tag in
                            HStack {
                                Capsule().fill(Self.tint(tag.color)).frame(width: 3, height: 16)
                                Text(tag.name).font(RemileType.caption).lineLimit(2)
                                    .remileHelp(tag.name)
                            }
                        }
                    }.padding(16)
                    Group {
                        if tags.count > 8 {
                            ScrollView { list.frame(maxWidth: .infinity, alignment: .leading) }.frame(width: 280, height: 280)
                        } else {
                            list
                        }
                    }.frame(maxWidth: 320, alignment: .leading)
                }
        }
    }
    enum PaletteColor: String, CaseIterable, Identifiable {
        case slate = "#A7B1C2"
        case coral = "#F04343"
        case amber = "#DD8A3E"
        case gold = "#E4CA3E"
        case green = "#33CF67"
        case sky = "#43A7F0"
        case indigo = "#434AF0"
        case violet = "#B943F0"
        case rose = "#FF4BCD"

        var id: String { rawValue }
        var title: String { String(describing: self).capitalized }
        var tint: Color { OverleafTagMark.tint(rawValue) }

        init?(overleaf value: String?) {
            guard let value else { return nil }
            self.init(rawValue: value.uppercased())
        }
    }

    static func tint(_ value: String?) -> Color {
        guard let value else { return RemileStyle.accent }
        var colour: NSColor?
        if value.range(of: "^#[a-fA-F0-9]{6}$", options: .regularExpression) != nil, let rgb = Int(value.dropFirst(), radix: 16) {
            colour = NSColor(srgbRed: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255, alpha: 1)
        } else if value.range(of: "^hsl\\([0-9]{1,3}, 70%, 45%\\)$", options: .regularExpression) != nil,
                  let hue = Double(value.dropFirst(4).prefix(while: { $0.isNumber })) {
            colour = NSColor(calibratedHue: hue.truncatingRemainder(dividingBy: 360) / 360, saturation: 0.7, brightness: 0.77, alpha: 1)
        }
        guard let rgb = colour?.usingColorSpace(.deviceRGB) else { return RemileStyle.accent }
        return Color(hue: Double(rgb.hueComponent), saturation: min(0.48, Double(rgb.saturationComponent)), brightness: 0.78)
    }
}
