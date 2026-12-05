import SwiftUI
import PulseCore

struct DiskMap: View {
    let findings: [Finding]
    let open: (Finding) -> Void
    var body: some View {
        GeometryReader { geometry in
            let tiles = layout(findings.filter { $0.bytes > 0 }, in: CGRect(origin: .zero, size: geometry.size))
            ZStack(alignment: .topLeading) {
                ForEach(Array(tiles.enumerated()), id: \.element.finding.id) { index, tile in
                    Button { open(tile.finding) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(URL(fileURLWithPath: tile.finding.path).lastPathComponent).font(.caption.weight(.semibold)).lineLimit(2)
                            Text(displayBytes(tile.finding.bytes)).font(.caption2.monospacedDigit()).lineLimit(1)
                        }.padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background(Color(red: 0.02, green: 0.29 + Double(index % 5) * 0.04, blue: 0.25 + Double(index % 4) * 0.03), in: RoundedRectangle(cornerRadius: 5)).foregroundStyle(.white)
                    }.buttonStyle(.plain).frame(width: max(0, tile.rect.width - 3), height: max(0, tile.rect.height - 3)).clipped()
                        .offset(x: tile.rect.minX, y: tile.rect.minY)
                        .help("\(tile.finding.path) • \(displayBytes(tile.finding.bytes))")
                        .accessibilityLabel("\(URL(fileURLWithPath: tile.finding.path).lastPathComponent), \(displayBytes(tile.finding.bytes))")
                }
            }
        }
    }
    private struct Tile { let finding: Finding; let rect: CGRect }
    private func layout(_ values: [Finding], in rect: CGRect) -> [Tile] {
        guard !values.isEmpty else { return [] }
        if values.count == 1 { return [Tile(finding: values[0], rect: rect)] }
        let total = values.reduce(0.0) { $0 + Double($1.bytes) }
        var leftWeight = 0.0, split = 1
        for i in 0..<(values.count - 1) {
            leftWeight += Double(values[i].bytes); split = i + 1
            if leftWeight >= total / 2 { break }
        }
        let ratio = total > 0 ? leftWeight / total : 0.5
        var first = rect, second = rect
        if rect.width >= rect.height { first.size.width = rect.width * ratio; second.origin.x += first.width; second.size.width -= first.width }
        else { first.size.height = rect.height * ratio; second.origin.y += first.height; second.size.height -= first.height }
        return layout(Array(values[..<split]), in: first) + layout(Array(values[split...]), in: second)
    }
}
