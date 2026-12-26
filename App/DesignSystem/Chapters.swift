import Charts
import SwiftUI
import SwingCore

/// Numbered part of a report. The information button explains how its numbers are made.
struct Chapter<Content: View>: View {
    let number: Int
    let title: String
    let explanation: String
    @ViewBuilder var content: Content
    @State private var explains = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("\(number)").font(.system(.largeTitle, design: .serif, weight: .light)).foregroundStyle(Palette.persimmon).accessibilityHidden(true)
                Text(title).font(.screenHeading).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { explains = true } label: {
                    Image(systemName: "info.circle").font(.title3).foregroundStyle(Palette.ink).frame(width: 44, height: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("About \(title.lowercased())")
                .popover(isPresented: $explains) {
                    ScrollView { Text(explanation).font(.body).foregroundStyle(Palette.ink).padding(20) }
                        .frame(idealWidth: 320, idealHeight: 260)
                        .background(Palette.canvas)
                        .presentationCompactAdaptation(.popover)
                }
            }
            Card(spacing: 18) { content }
        }
    }
}

/// Steps through the average and every swing. nil is the average.
struct SwingStepper: View {
    let swings: [SwingRecord]
    @Binding var selection: UUID?

    private var position: Int { selection.flatMap { id in swings.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0 }
    private func title(_ position: Int) -> String { position == 0 ? "Average" : "Swing \(swings[position - 1].index)" }
    private func move(to position: Int) { selection = position == 0 ? nil : swings[position - 1].id }

    var body: some View {
        HStack {
            arrow("chevron.left", "Previous", to: position - 1)
            Spacer()
            Menu {
                Picker("Show", selection: $selection) {
                    Text("Average").tag(UUID?.none)
                    ForEach(swings) { Text("Swing \($0.index)").tag(UUID?.some($0.id)) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(title(position)).font(.system(.headline, design: .monospaced))
                    Image(systemName: "chevron.down").font(.caption.weight(.bold)).accessibilityHidden(true)
                }
                .foregroundStyle(Palette.ink).frame(minHeight: 44).contentShape(.rect)
            }
            .accessibilityLabel("Showing \(title(position))")
            Spacer()
            arrow("chevron.right", "Next", to: position + 1)
        }
    }

    private func arrow(_ symbol: String, _ name: String, to target: Int) -> some View {
        let isPossible = (0...swings.count).contains(target)
        return Button { move(to: target) } label: {
            Image(systemName: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                .frame(width: 44, height: 44).overlay { Circle().strokeBorder(Palette.ink, lineWidth: 1.5).padding(3) }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .opacity(isPossible ? 1 : 0.25)
        .disabled(!isPossible)
        .accessibilityLabel(isPossible ? "\(name): \(title(target))" : name)
    }
}

struct StatCell: Identifiable {
    let label: String
    /// nil renders as missing, never as zero.
    var value: String?
    var qualifier: String?
    /// Lowest to highest, or a target.
    var note: String?
    var isGood = false
    var id: String { label }
}

/// Ruled row of figures. Becomes a column at accessibility text sizes.
struct StatStrip: View {
    let cells: [StatCell]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isTall = typeSize.isAccessibilitySize
        let layout = isTall ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
        layout {
            ForEach(cells) { cell in
                if cell.id != cells.first?.id { Rectangle().fill(Palette.line).frame(width: isTall ? nil : 1, height: isTall ? 1 : nil) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(cell.label).font(.label).foregroundStyle(Palette.inkSecondary)
                    Text(cell.value ?? "No data").font(cell.value == nil ? .subheadline : .figure).monospacedDigit()
                        .foregroundStyle(cell.value == nil ? Palette.inkSecondary : cell.isGood ? Palette.good : Palette.ink)
                        .contentTransition(.numericText())
                    if let qualifier = cell.qualifier { Text(qualifier).font(.footnote.weight(.medium)).foregroundStyle(Palette.ink) }
                    if let note = cell.note { Text(note).font(.caption).foregroundStyle(Palette.inkSecondary) }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Palette.inset, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line) }
    }
}

/// Shown in place of a chapter whose sensor was not there.
struct SensorNeeded: View {
    let title: String
    let message: String
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Rectangle().fill(Palette.persimmon).frame(width: 3)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.label).foregroundStyle(Palette.inkSecondary)
                Text(message).foregroundStyle(Palette.ink)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// One bar per swing. Touching a bar shows that swing everywhere on the screen.
struct BySwingChart: View {
    let title: String
    let unit: String
    let kind: MetricKind
    let swings: [SwingRecord]
    var guide: (value: Double, name: String)?
    @Binding var selection: UUID?

    var body: some View {
        let measured = swings.filter { $0.metric(kind) != nil }
        let names = measured.map { "\($0.index)" }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.cardHeading).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(unit).font(.aside).foregroundStyle(Palette.inkSecondary)
            }
            Chart {
                ForEach(measured) { swing in
                    BarMark(x: .value("Swing", "\(swing.index)"), y: .value(kind.displayName, swing.value(kind) ?? 0), width: .ratio(0.6))
                        .foregroundStyle(Palette.backswing.opacity(selection == nil || selection == swing.id ? 1 : 0.35))
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                        .accessibilityLabel("Swing \(swing.index)")
                        .accessibilityValue(kind.formatted(swing.value(kind) ?? 0))
                }
                if let guide {
                    RuleMark(y: .value(guide.name, guide.value)).foregroundStyle(Palette.ink)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4])).accessibilityHidden(true)
                }
            }
            .chartXScale(domain: names)
            .chartXAxis {
                let step = max(1, (names.count + 9) / 10)
                AxisMarks(values: names.enumerated().filter { $0.offset % step == 0 }.map(\.element)) { _ in AxisValueLabel().font(.label) }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine().foregroundStyle(Palette.line)
                    AxisValueLabel().font(.label)
                }
            }
            .chartXSelection(value: Binding<String?>(get: { nil }, set: { name in
                if let swing = measured.first(where: { "\($0.index)" == name }) { selection = swing.id }
            }))
            .frame(height: 180)
            if let guide {
                Text("Dashed line: \(guide.name.lowercased()), \(kind.formatted(guide.value))").font(.caption).foregroundStyle(Palette.inkSecondary)
            }
        }
    }
}
