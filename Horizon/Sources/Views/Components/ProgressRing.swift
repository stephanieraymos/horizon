import SwiftUI

/// Progress as a ring (or a bar via `HorizonProgressBar`), in a kind colour.
struct ProgressRing: View {
    let kind: DataKind
    /// 0...1; clamped.
    let fraction: Double
    var lineWidth: CGFloat = 5
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 36

    init(kind: DataKind, fraction: Double, lineWidth: CGFloat = 5) {
        self.kind = kind
        self.fraction = fraction
        self.lineWidth = lineWidth
    }

    var body: some View {
        Circle()
            .stroke(kind.tint, lineWidth: lineWidth)
            .overlay {
                Circle()
                    .trim(from: 0, to: min(1, max(0, fraction)))
                    .stroke(kind.color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: side, height: side)
            .accessibilityElement()
            .accessibilityValue("\(Int((min(1, max(0, fraction)) * 100).rounded())) percent")
    }
}

struct HorizonProgressBar: View {
    let kind: DataKind
    let fraction: Double

    var body: some View {
        Capsule().fill(kind.tint)
            .frame(height: 6)
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule().fill(kind.color).frame(width: geo.size.width * min(1, max(0, fraction)))
                }
            }
            .accessibilityElement()
            .accessibilityValue("\(Int((min(1, max(0, fraction)) * 100).rounded())) percent")
    }
}
