import Charts
import SwiftUI
import SwingCore

/// Part of a report, numbered except for the overview. The information button explains how its numbers are made.
struct Chapter<Content: View, Actions: View>: View {
    var number: Int?
    let title: String
    let explanation: String
    @ViewBuilder var actions: Actions
    @ViewBuilder var content: Content
    @State private var explains = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    if let number { Text("\(number)").font(.numeral).foregroundStyle(Palette.ink).accessibilityHidden(true) }
                    Text(title).font(.screenHeading).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 0)
                actions
                Button { explains = true } label: { ChapterIcon(symbol: "info.circle") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("About \(title.lowercased())")
                    .popover(isPresented: $explains) {
                        ScrollView { Text(explanation).font(.body).foregroundStyle(Palette.ink).padding(20) }
                            .frame(idealWidth: 320, idealHeight: 260)
                            .background(Palette.canvas)
                            .presentationCompactAdaptation(.popover)
                    }
            }
            .padding(.leading, 18).padding(.trailing, 14)
            Card(spacing: 16) { content }
        }
    }
}

extension Chapter where Actions == EmptyView {
    init(number: Int? = nil, title: String, explanation: String, @ViewBuilder content: () -> Content) {
        self.init(number: number, title: title, explanation: explanation, actions: { EmptyView() }, content: content)
    }
}

struct ChapterIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol).font(.title3).foregroundStyle(Palette.ink).frame(width: 44, height: 44).contentShape(.rect)
    }
}

/// Steps through the average and every swing. nil is the average.
struct SwingStepper: View {
    private let swings: [(id: UUID, index: Int)]
    @Binding private var selection: UUID?

    init(swings: [SwingRecord], selection: Binding<UUID?>) {
        self.init(numbered: swings.map { ($0.id, $0.index) }, selection: selection)
    }
    init(numbered swings: [(id: UUID, index: Int)], selection: Binding<UUID?>) { self.swings = swings; _selection = selection }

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
                    ForEach(swings, id: \.id) { Text("Swing \($0.index)").tag(UUID?.some($0.id)) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(title(position)).font(.custom("DMMono-Medium", size: 16, relativeTo: .headline))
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
                .frame(width: 44, height: 44).overlay { Circle().strokeBorder(Palette.ink.opacity(0.6), lineWidth: 1.2).padding(5) }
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
    /// Set smaller, after the value.
    var unit: String?
    var qualifier: String?
    /// Lowest to highest.
    var note: String?
    var isGood = false
    var id: String { label }
}

/// Ruled row of figures, in named groups where one label would not say enough. A column at accessibility text sizes.
struct StatStrip: View {
    struct Group: Identifiable {
        var title: String?
        var cells: [StatCell]
        var id: String { title ?? "" }
    }
    let groups: [Group]
    @Environment(\.dynamicTypeSize) private var typeSize

    init(cells: [StatCell]) { groups = [Group(cells: cells)] }
    init(groups: [Group]) { self.groups = groups }

    private var isTall: Bool { typeSize.isAccessibilitySize }
    private var layout: AnyLayout {
        isTall ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
    }

    var body: some View {
        layout {
            ForEach(groups) { group in
                if group.id != groups.first?.id { rule }
                VStack(alignment: .leading, spacing: 0) {
                    if let title = group.title {
                        Text(title).font(.aside).foregroundStyle(Palette.inkSecondary).padding(.horizontal, 9).padding(.vertical, 5)
                            .accessibilityHidden(true)
                        Rectangle().fill(Palette.line).frame(height: 1)
                    }
                    layout {
                        ForEach(group.cells) { cell in
                            if cell.id != group.cells.first?.id { rule }
                            view(cell, in: group)
                        }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Palette.inset, in: .rect(cornerRadius: 4))
        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.line) }
    }

    private var rule: some View { Rectangle().fill(Palette.line).frame(width: isTall ? nil : 1, height: isTall ? 1 : nil) }

    private func view(_ cell: StatCell, in group: Group) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(cell.label).textCase(.uppercase).font(.label).foregroundStyle(Palette.inkSecondary)
            figure(cell).fixedSize(horizontal: false, vertical: true)
            if let note = cell.note { Text(note).font(.unit).foregroundStyle(Palette.inkSecondary) }
        }
        .padding(.horizontal, 9).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([group.title, cell.label].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(cell.value.map { [$0, cell.unit, cell.qualifier, cell.note.map { "from \($0)" }].compactMap { $0 }.joined(separator: " ") } ?? cell.note ?? "No data")
    }

    private func figure(_ cell: StatCell) -> Text {
        guard let value = cell.value else { return Text("–").font(.figure).foregroundStyle(Palette.inkSecondary) }
        let tail = [cell.unit, cell.qualifier].compactMap { $0 }.map { " " + $0 }.joined()
        let number = Text(value).font(.figure).foregroundStyle(cell.isGood ? Palette.good : Palette.ink)
        return Text("\(number)\(Text(tail).font(.unit).foregroundStyle(Palette.inkSecondary))")
    }
}

/// Shown in place of a chapter whose sensor was not there.
struct SensorNeeded: View {
    let title: String
    let message: String
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Rectangle().fill(Palette.ink.opacity(0.6)).frame(width: 2.5)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).textCase(.uppercase).font(.label).foregroundStyle(Palette.inkSecondary)
                Text(message).foregroundStyle(Palette.ink)
            }
            .padding(.vertical, 10)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.inset, in: .rect(cornerRadius: 4))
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
                    BarMark(x: .value("Swing", "\(swing.index)"), y: .value(kind.displayName, swing.value(kind) ?? 0), width: .ratio(0.42))
                        .foregroundStyle(LinearGradient(colors: [Palette.backswing, Palette.backswing.opacity(0.62)], startPoint: .top, endPoint: .bottom))
                        .opacity(selection == nil || selection == swing.id ? 1 : 0.35)
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                        .accessibilityLabel("Swing \(swing.index)")
                        .accessibilityValue(kind.formatted(swing.value(kind) ?? 0))
                }
                if let guide {
                    RuleMark(y: .value(guide.name, guide.value)).foregroundStyle(Palette.ink.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3])).accessibilityHidden(true)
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
            .frame(height: 200)
            .accessibilityHint(guide.map { "The dashed line is \($0.name.lowercased()), \(kind.formatted($0.value))" } ?? "")
        }
    }
}
