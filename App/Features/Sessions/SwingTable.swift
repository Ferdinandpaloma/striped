import SwiftUI
import SwingCore

/// Every swing by every measurement. Swing numbers stay put while the measurements scroll sideways.
/// At accessibility text sizes it becomes a list for one measurement at a time.
struct SwingTable: View {
    let swings: [SwingRecord]
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight = 44.0
    @ScaledMetric(relativeTo: .subheadline) private var headerHeight = 62.0
    @ScaledMetric(relativeTo: .subheadline) private var columnWidth = 104.0
    @State private var picked = MetricKind.tempoRatio

    /// Tempo first, then the order used on the swing screen. Only what these swings measured.
    private var kinds: [MetricKind] {
        MetricKind.displayOrder.filter { kind in swings.contains { $0.metric(kind) != nil } }
    }

    var body: some View {
        if kinds.isEmpty {
            EmptyNote(title: "Nothing was measured", message: "These swings were counted, but none had clean enough data for a measurement.", symbol: "tablecells")
        } else if typeSize.isAccessibilitySize { list } else { table }
    }

    private var table: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                Text("Swing").font(.caption).foregroundStyle(Palette.inkSecondary).frame(height: headerHeight, alignment: .bottom).padding(.bottom, 6)
                ForEach(swings) { swing in
                    Divider().overlay(Palette.line)
                    NavigationLink(value: swing.link) {
                        Text("\(swing.index)").font(.figure).monospacedDigit().foregroundStyle(Palette.persimmon)
                            .frame(maxWidth: .infinity).frame(height: rowHeight).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(swing.spokenSummary)
                    .accessibilityValue(kinds.dropFirst().compactMap { kind in swing.value(kind).map { "\(kind.displayName) \(kind.formatted($0))" } }.joined(separator: ", "))
                }
                Divider().overlay(Palette.neutralMark)
                Text("Avg").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink).frame(height: rowHeight)
                    .accessibilityLabel("Average")
                    .accessibilityValue(kinds.compactMap { kind in average(kind).map { "\(kind.displayName) \($0)" } }.joined(separator: ", "))
            }
            .frame(width: 58)
            .background(Palette.card)
            Divider().overlay(Palette.line)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 0) { ForEach(kinds, content: column) }
            }
            // Each swing's row is read as one element from the number column.
            .accessibilityHidden(true)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Palette.card)
        .clipShape(.rect(cornerRadius: 14))
    }

    private func column(_ kind: MetricKind) -> some View {
        VStack(spacing: 0) {
            Text(kind.displayName).font(.caption).foregroundStyle(Palette.inkSecondary).multilineTextAlignment(.trailing)
                .lineLimit(3).minimumScaleFactor(0.8)
                .frame(width: columnWidth - 16, height: headerHeight, alignment: .bottomTrailing).padding(.bottom, 6)
            ForEach(swings) { swing in
                Divider().overlay(Palette.line)
                Text(swing.value(kind).map(kind.formatted) ?? "–")
                    .font(.subheadline).monospacedDigit()
                    .foregroundStyle(swing.isPracticeSwing || swing.metric(kind) == nil ? Palette.inkSecondary : Palette.ink)
                    .frame(width: columnWidth - 16, height: rowHeight, alignment: .trailing)
            }
            Divider().overlay(Palette.neutralMark)
            Text(average(kind) ?? "–").font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.ink)
                .frame(width: columnWidth - 16, height: rowHeight, alignment: .trailing)
        }
        .frame(width: columnWidth)
    }

    private var list: some View {
        Card(spacing: 14) {
            Picker("Measurement", selection: $picked) { ForEach(kinds) { Text($0.displayName).tag($0) } }.labelsHidden()
                .accessibilityLabel("Measurement")
            if let average = average(picked) { Text("Average \(average)").font(.headline).foregroundStyle(Palette.ink) }
            ForEach(swings) { swing in
                Divider().overlay(Palette.line)
                NavigationLink(value: swing.link) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Swing \(swing.index)").foregroundStyle(Palette.inkSecondary)
                        Text(swing.value(picked).map(picked.formatted) ?? "No data").font(.figure).monospacedDigit().foregroundStyle(Palette.ink)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
            }
        }
        .onAppear { if !kinds.contains(picked), let first = kinds.first { picked = first } }
    }

    private func average(_ kind: MetricKind) -> String? { swings.statistics(kind).map { kind.formatted($0.mean) } }
}

#if DEBUG
#Preview { ScrollView { SwingTable(swings: Fixtures.session().swings).padding() }.background(Palette.canvas) }
#endif
