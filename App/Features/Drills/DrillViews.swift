import SwiftUI
import SwingAudio
import SwingCore
import SwingSession

extension Drill {
    /// Headings in the library, by what a drill changes.
    var topic: String {
        guard let metric else { return "General" }
        return switch metric.group {
        case .tempo: "Tempo and rhythm"
        case .wrist: "Hand path"
        case .head: "Head"
        case .hip: "Hips"
        case .sequence: "Order of movement"
        }
    }
    static let topics = ["Tempo and rhythm", "Hips", "Order of movement", "Hand path", "Head", "General"]

    func suits(_ stroke: StrokeType) -> Bool { strokes?.contains(stroke) ?? true }
    var strokeText: String { strokes.map { $0.map(\.displayName).formatted() } ?? "Any stroke" }
    /// Rhythm drills go well with the metronome.
    var usesMetronome: Bool { metric?.group == .tempo }
    /// The current club when it suits, otherwise the first that does.
    func club(preferring club: Club) -> Club { suits(club.stroke) ? club : Club.allCases.first { suits($0.stroke) } ?? club }
}

extension StrokeType {
    var displayName: String {
        switch self {
        case .full: "Full swings"
        case .pitch: "Pitches"
        case .chip: "Chips"
        case .putt: "Putts"
        }
    }
}

struct DrillList: View {
    let drills: [Drill]
    var body: some View {
        VStack(spacing: 0) {
            ForEach(drills, id: \.self) { drill in
                NavigationLink(value: DrillLink(drill: drill)) { DrillRow(drill: drill) }.buttonStyle(.plain)
                if drill != drills.last { Divider().overlay(Palette.line).padding(.leading, 14) }
            }
        }
        .background(Palette.card, in: .rect(cornerRadius: 14))
    }
}

private struct DrillRow: View {
    let drill: Drill
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        HStack(spacing: 14) {
            if !typeSize.isAccessibilitySize {
                DrillArt(drill).frame(width: 84, height: 58).background(Palette.inset, in: .rect(cornerRadius: 8)).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(drill.name).font(.headline).foregroundStyle(Palette.ink)
                Text(drill.purpose ?? "\(drill.steps.count) steps").font(.subheadline).foregroundStyle(Palette.inkSecondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.inkSecondary).accessibilityHidden(true)
        }
        .multilineTextAlignment(.leading)
        .padding(12)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

struct DrillLibraryView: View {
    @Environment(PracticeController.self) private var controller
    @State private var stroke: StrokeType?

    var body: some View {
        let drills = controller.drills.filter { drill in stroke.map(drill.suits) ?? true }
        Page {
            ChipPicker("Stroke", selection: $stroke, options: [(nil, "All")] + StrokeType.allCases.map { ($0, $0.displayName) })
            if drills.isEmpty {
                EmptyNote(title: "No drills for this stroke", message: "Choose another stroke to see its drills.", symbol: "list.bullet.rectangle")
            }
            ForEach(Drill.topics, id: \.self) { topic in
                let matching = drills.filter { $0.topic == topic }
                if !matching.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeading(topic)
                        DrillList(drills: matching)
                    }
                }
            }
        }
        .navigationTitle("Drills")
    }
}

struct DrillDetailView: View {
    let drill: Drill
    @Environment(PracticeController.self) private var controller
    @Environment(Router.self) private var router

    var body: some View {
        Page {
            DrillArt(drill).frame(maxWidth: .infinity).frame(height: 190)
                .background(Palette.card, in: .rect(cornerRadius: 16))
            VStack(alignment: .leading, spacing: 6) {
                Text(drill.name).font(.figureLarge).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                if let purpose = drill.purpose { Text(purpose).font(.title3).foregroundStyle(Palette.ink) }
                Text([drill.strokeText, drill.metric.map { "Watch your \($0.displayName.lowercased())" }].compactMap { $0 }.joined(separator: ". "))
                    .font(.subheadline).foregroundStyle(Palette.inkSecondary)
            }
            DrillSteps(drill: drill)
            Button(controller.isActive ? "Use in this session" : "Start practice with this drill", action: start)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!controller.isActive && controller.state != .idle)
            if drill.usesMetronome { MetronomeCard() }
        }
        .navigationTitle("Drill")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func start() {
        router.drill = drill
        router.finishedSession = nil
        router.tab = .practice
        router.practicePath = NavigationPath()
        guard !controller.isActive else { return }
        router.club = drill.club(preferring: router.club)
        Task { await controller.start(club: router.club) }
    }
}

struct DrillSteps: View {
    let drill: Drill
    var body: some View {
        Card(spacing: 14) {
            ForEach(Array(drill.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("\(index + 1)").font(.figure).foregroundStyle(Palette.persimmon)
                    Text(step).foregroundStyle(Palette.ink)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// The drill chosen for this session, kept to hand during practice.
struct ActiveDrillCard: View {
    @Environment(Router.self) private var router
    @State private var isExpanded = true

    var body: some View {
        if let drill = router.drill {
            Card {
                HStack {
                    Text(drill.name).font(.cardHeading).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { router.drill = nil } label: {
                        Image(systemName: "xmark").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.inkSecondary).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Remove drill")
                }
                DisclosureGroup("Steps", isExpanded: $isExpanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(drill.steps.enumerated()), id: \.offset) { index, step in
                            Text("\(index + 1). \(step)").frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .font(.subheadline).foregroundStyle(Palette.ink).padding(.top, 8)
                }
                .font(.headline)
            }
        }
    }
}

#if DEBUG
#Preview { PreviewHost { NavigationStack { DrillLibraryView().appDestinations() } } }
#endif
