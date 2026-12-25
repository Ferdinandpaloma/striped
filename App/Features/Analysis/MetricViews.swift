import SwiftUI
import SwingCore

/// One metric with its origin and confidence. Tapping explains it.
struct MetricRow: View {
    let metric: Metric
    @State private var isExpanded = false

    var body: some View {
        Button { withAnimation(.easeOut(duration: 0.2)) { isExpanded.toggle() } } label: {
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) { name; Spacer(minLength: 12); value }
                    VStack(alignment: .leading, spacing: 2) { name; value }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { badges }
                    VStack(alignment: .leading, spacing: 6) { badges }
                }
                if isExpanded {
                    Text(metric.kind.explanation).font(.subheadline).foregroundStyle(Palette.ink)
                    Text("\(metric.provenance.displayName) with \(metric.sources.map(\.displayName).formatted()). \(metric.provenance.explanation)")
                        .font(.caption).foregroundStyle(Palette.inkSecondary)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(isExpanded ? "Hides the explanation" : "Explains this number")
    }

    private var name: some View { Text(metric.kind.displayName).foregroundStyle(Palette.ink) }
    private var value: some View { Text(metric.kind.formatted(metric.value)).font(.figure).monospacedDigit().foregroundStyle(Palette.ink) }
    @ViewBuilder private var badges: some View {
        ProvenanceBadge(provenance: metric.provenance)
        ConfidenceBadge(confidence: metric.confidence)
    }
}

struct MetricGroupCard: View {
    let group: MetricGroup
    let swing: SwingRecord

    var body: some View {
        let metrics = MetricKind.allCases.filter { $0.group == group }.compactMap(swing.metric)
        Card {
            Text(group.title).font(.cardHeading).accessibilityAddTraits(.isHeader)
            if metrics.isEmpty {
                Label(group.missingExplanation(for: swing), systemImage: "sensor").font(.subheadline).foregroundStyle(Palette.inkSecondary)
            } else {
                ForEach(metrics) { metric in
                    MetricRow(metric: metric)
                    if metric.id != metrics.last?.id { Divider().overlay(Palette.line) }
                }
            }
        }
    }
}

struct QualityCard: View {
    let quality: [StreamQuality]
    let confidence: Double

    var body: some View {
        Card(spacing: 14) {
            Text("Data quality").font(.cardHeading).accessibilityAddTraits(.isHeader)
            ConfidenceBadge(confidence: confidence)
            if quality.isEmpty { Text("No sensor details were saved for this swing.").foregroundStyle(Palette.inkSecondary) }
            ForEach(quality) { stream in
                VStack(alignment: .leading, spacing: 4) {
                    Label(stream.source.displayName, systemImage: stream.source.symbol).font(.headline)
                    Text(details(stream)).font(.subheadline).monospacedDigit().foregroundStyle(Palette.inkSecondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func details(_ s: StreamQuality) -> String {
        var parts = [String(format: "%.0f readings a second", s.sampleRate), "\(Format.percent(s.completeness * 100)) received",
                     String(format: "longest gap %.0f ms", s.largestGap * 1000)]
        if s.clockUncertainty > 0 { parts.append(String(format: "timing within %.0f ms of your iPhone", s.clockUncertainty * 1000)) }
        return parts.joined(separator: ", ")
    }
}
