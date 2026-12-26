import SwiftUI
import SwingCore

struct Card<Content: View>: View {
    var spacing: CGFloat = Spacing.small
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(Spacing.card)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card, in: .rect(cornerRadius: 14))
    }
}

struct SectionHeading: View {
    let title: String
    var detail: String?
    init(_ title: String, detail: String? = nil) { self.title = title; self.detail = detail }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.screenHeading).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(Palette.inkSecondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Scrolling page on the canvas colour with a readable width in landscape.
struct Page<Content: View>: View {
    var spacing: CGFloat = Spacing.section
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) { content }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
        }
        .background(Palette.canvas.ignoresSafeArea())
    }
}

/// Two columns normally, one at accessibility text sizes.
struct TileGrid<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder var content: Content
    var body: some View {
        let column = GridItem(.flexible(), spacing: 10, alignment: .top)
        LazyVGrid(columns: typeSize.isAccessibilitySize ? [column] : [column, column], spacing: 10) { content }
    }
}

struct StatTile: View {
    let label: String
    /// nil renders as unavailable, never as zero.
    let value: String?
    var missing = "No data"
    var note: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.subheadline).foregroundStyle(Palette.inkSecondary)
            if let value {
                Text(value).font(.figure).monospacedDigit().foregroundStyle(Palette.ink)
                    .contentTransition(.numericText())
            } else {
                Text(missing).font(.headline).foregroundStyle(Palette.inkSecondary)
            }
            if let note { Text(note).font(.caption).foregroundStyle(Palette.inkSecondary) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.card, in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

struct StatusChip: View {
    enum Tone { case neutral, good, caution, bad
        var color: Color {
            switch self {
            case .neutral: Palette.inkSecondary
            case .good: Palette.good
            case .caution: Palette.caution
            case .bad: Palette.bad
            }
        }
    }
    let text: String
    let symbol: String
    var tone: Tone = .neutral
    var body: some View {
        Label(text, systemImage: symbol)
            .labelStyle(TightLabelStyle())
            .font(.caption.weight(.medium))
            .foregroundStyle(tone.color)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(tone.color.opacity(0.13), in: .rect(cornerRadius: 6))
    }
}

struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon.imageScale(.small); configuration.title }
    }
}

extension MetricProvenance {
    var displayName: String {
        switch self {
        case .measured: "Measured"
        case .calculated: "Calculated"
        case .estimated: "Estimated"
        }
    }
    var symbol: String {
        switch self {
        case .measured: "sensor"
        case .calculated: "function"
        case .estimated: "circle.dotted"
        }
    }
    var explanation: String {
        switch self {
        case .measured: "Read directly from a sensor."
        case .calculated: "Worked out from sensor readings with plain arithmetic."
        case .estimated: "Based on a model or assumption, so it can be off by a consistent amount. Use it to compare your own swings."
        }
    }
}

struct ProvenanceBadge: View {
    let provenance: MetricProvenance
    var body: some View {
        StatusChip(text: provenance.displayName, symbol: provenance.symbol,
                   tone: provenance == .estimated ? .caution : .neutral)
    }
}

enum ConfidenceLevel: String {
    case low = "Low", medium = "Medium", high = "High"
    init(_ value: Double) { self = value >= 0.75 ? .high : value >= 0.45 ? .medium : .low }
    var bars: Int { self == .high ? 3 : self == .medium ? 2 : 1 }
}

struct ConfidenceBadge: View {
    let confidence: Double
    var body: some View {
        let level = ConfidenceLevel(confidence)
        HStack(spacing: 5) {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(1...3, id: \.self) { bar in
                    Capsule().fill(bar <= level.bars ? Palette.ink : Palette.line).frame(width: 3, height: CGFloat(3 + bar * 3))
                }
            }
            Text("\(level.rawValue) confidence").font(.caption).foregroundStyle(Palette.inkSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(level.rawValue) confidence, \(Int(confidence * 100)) percent")
    }
}

struct SimulatedBanner: View {
    var text = "Simulated sensors, so these are not your swings."
    var body: some View {
        Label(text, systemImage: "waveform.path")
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(Palette.caution)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.caution.opacity(0.13), in: .rect(cornerRadius: 10))
    }
}

/// List section header; the system's grey is too faint on `canvas`.
struct ListHeading: View {
    let text: String
    nonisolated init(_ text: String) { self.text = text }
    var body: some View { Text(text).foregroundStyle(Palette.inkSecondary) }
}

/// List section footer, for the same reason.
struct ListFooter: View {
    let text: String
    nonisolated init(_ text: String) { self.text = text }
    var body: some View { Text(text).foregroundStyle(Palette.inkSecondary) }
}

extension Section where Parent == ListHeading, Content: View, Footer == EmptyView {
    init(heading: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { ListHeading(heading) })
    }
}

struct EmptyNote: View {
    let title: String
    let message: String
    let symbol: String
    var body: some View {
        Card {
            Image(systemName: symbol).font(.title2).foregroundStyle(Palette.inkSecondary).accessibilityHidden(true)
            Text(title).font(.cardHeading).foregroundStyle(Palette.ink)
            Text(message).font(.subheadline).foregroundStyle(Palette.inkSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(Palette.onPersimmon)
            .padding(.vertical, 15).padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Palette.persimmon.opacity(configuration.isPressed ? 0.8 : 1), in: .rect(cornerRadius: 12))
            .opacity(isEnabled ? 1 : 0.45)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(Palette.ink)
            .padding(.vertical, 13).padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Palette.card.opacity(configuration.isPressed ? 0.6 : 1), in: .rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line) }
            .opacity(isEnabled ? 1 : 0.45)
    }
}

/// Backswing and downswing key, shown wherever the two colours first appear on a screen.
struct TempoLegend: View {
    var backswing = "Backswing"
    var downswing = "Downswing"
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { items }
            VStack(alignment: .leading, spacing: 4) { items }
        }
        .font(.caption).foregroundStyle(Palette.inkSecondary)
    }
    @ViewBuilder private var items: some View {
        LegendItem(color: Palette.backswing, text: backswing)
        LegendItem(color: Palette.downswing, text: downswing)
    }
}

struct LegendItem: View {
    let color: Color
    let text: String
    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 12, height: 8).accessibilityHidden(true)
            Text(text)
        }
    }
}
