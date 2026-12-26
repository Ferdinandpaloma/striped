import SwiftUI
import SwingCore
import SwingSession

extension PracticeGoal.Kind {
    var symbol: String {
        switch self {
        case .steadyTempo: "metronome"
        case .tempoOnTarget: "scope"
        case .quietHead: "person.crop.circle"
        case .fullerTurn: "arrow.triangle.2.circlepath"
        case .hipsFirst: "arrow.right.to.line"
        case .repeatablePlane: "angle"
        case .smoothPutting: "circle.dotted"
        }
    }
    var explanation: String {
        switch self {
        case .steadyTempo: "Keep the same rhythm from swing to swing, whatever your tempo is."
        case .tempoOnTarget: "Match the target tempo you set for each club."
        case .quietHead: "Turn your head less by the time you reach the ball."
        case .fullerTurn: "Turn your hips further on the way back."
        case .hipsFirst: "Let your hips reach top speed before your wrists."
        case .repeatablePlane: "Bring your hands down at a similar angle each time."
        case .smoothPutting: "Keep an even rhythm on your putts."
        }
    }
    /// The sensors without which no swing can count.
    var needs: String {
        switch metric.group {
        case .head: "Needs headphones with motion sensors"
        case .hip: "Needs your iPhone in a pocket or on your belt"
        case .sequence: "Needs your watch, and your iPhone on you"
        case .wrist: "Needs your watch"
        case .tempo: self == .smoothPutting ? "Needs your watch" : "Needs your watch or your iPhone on you"
        }
    }
}

extension GoalProgress {
    var levelText: String { isComplete ? "All \(Self.highestLevel) levels passed" : "Level \(level) of \(Self.highestLevel)" }
    /// What is left in this set.
    var setText: String {
        if isComplete { return "Keep it up, or choose something new." }
        guard !currentSet.isEmpty else { return "Hit \(requiredHits) of your next \(Self.setSize) to pass this level." }
        let needed = requiredHits - hits, left = Self.setSize - currentSet.count
        if needed <= 0 { return "You have the \(requiredHits) you need. Finish the set to pass." }
        if needed > left { return "\(hits) of \(currentSet.count) so far. This set can’t pass, so use the rest to settle in." }
        return "\(hits) of \(currentSet.count) so far. \(needed) more from the next \(left) passes this level."
    }
}

/// The ten swings of a set: a tick for a hit, a dash for a miss, an empty slot for a swing still to come.
struct GoalSlots: View {
    let progress: GoalProgress
    var isOnSlate = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<GoalProgress.setSize, id: \.self) { index in
                let result = progress.currentSet.indices.contains(index) ? progress.currentSet[index] : nil
                RoundedRectangle(cornerRadius: 5)
                    .fill(fill(result))
                    .overlay {
                        if result == nil {
                            RoundedRectangle(cornerRadius: 5).strokeBorder(isOnSlate ? Palette.onSlateSecondary.opacity(0.5) : Palette.line, lineWidth: 1.5)
                        } else {
                            Image(systemName: result == true ? "checkmark" : "minus").font(.system(size: 12, weight: .bold))
                                .foregroundStyle(result == true ? (isOnSlate ? Palette.slate : Palette.card) : (isOnSlate ? Palette.onSlateSecondary : Palette.inkSecondary))
                        }
                    }
                    .frame(height: 26)
            }
        }
        .accessibilityHidden(true)
    }

    private func fill(_ result: Bool?) -> Color {
        switch result {
        case true?: isOnSlate ? Palette.slateGood : Palette.good
        case false?: isOnSlate ? Palette.slateRaised : Palette.inset
        case nil: .clear
        }
    }
}

struct LevelSteps: View {
    let progress: GoalProgress
    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(1...GoalProgress.highestLevel, id: \.self) { level in
                let passed = progress.isComplete || level < progress.level
                RoundedRectangle(cornerRadius: 3)
                    .fill(passed ? Palette.good : level == progress.level ? Palette.persimmon : Palette.line)
                    .frame(width: 12, height: 6 + CGFloat(level) * 5)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Compact goal for Home and practice. Opens the goal screen.
struct GoalCard: View {
    @Environment(PracticeController.self) private var controller

    var body: some View {
        NavigationLink(value: GoalLink()) {
            Card(spacing: 12) {
                if let progress = controller.goalProgress {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(progress.goal.kind.title).font(.cardHeading).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                            Text(progress.levelText).font(.subheadline).foregroundStyle(Palette.inkSecondary)
                        }
                        Spacer()
                        LevelSteps(progress: progress)
                    }
                    if !progress.isComplete { GoalSlots(progress: progress) }
                    Text(progress.setText).font(.subheadline).foregroundStyle(Palette.inkSecondary)
                } else {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Choose a goal").font(.cardHeading).foregroundStyle(Palette.ink)
                            Text("Pick one thing to work on and move up five levels.").font(.subheadline).foregroundStyle(Palette.inkSecondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.inkSecondary).accessibilityHidden(true)
                    }
                }
            }
            .multilineTextAlignment(.leading)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(controller.goalProgress == nil ? "Shows the goals you can choose" : "Shows your goal")
    }
}

struct GoalView: View {
    @Environment(PracticeController.self) private var controller
    @State private var pending: PracticeGoal.Kind?
    @State private var confirmsClear = false

    var body: some View {
        Page {
            if let progress = controller.goalProgress {
                current(progress)
                related(progress.goal.kind)
            }
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading(controller.goalProgress == nil ? "What do you want to work on?" : "Change goal",
                               detail: "Swings count in sets of ten. Hit enough of them in a set to move up. Each level asks for a little more.")
                ForEach(PracticeGoal.Kind.allCases.filter { $0 != controller.settings.goal?.kind }, content: option)
            }
        }
        .navigationTitle("Goal")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Change your goal?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { kind in
            Button("Start “\(kind.title)”") { Task { await controller.setGoal(kind) } }
        } message: { _ in Text("Your progress on the current goal will be cleared. Your swings are kept.") }
        .confirmationDialog("Clear this goal?", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("Clear goal", role: .destructive) { Task { await controller.setGoal(nil) } }
        } message: { Text("Its progress will be cleared. Your swings are kept.") }
    }

    private func current(_ progress: GoalProgress) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(progress.goal.kind.title).font(.figureLarge).foregroundStyle(Palette.onSlate).accessibilityAddTraits(.isHeader)
                Text(progress.levelText).font(.title3.weight(.semibold)).foregroundStyle(progress.isComplete ? Palette.slateGood : Palette.onSlateSecondary)
            }
            if !progress.isComplete {
                if !progress.requirement.isEmpty {
                    Text("To count: \(progress.requirement)").foregroundStyle(Palette.onSlate)
                }
                GoalSlots(progress: progress, isOnSlate: true)
            }
            Text(progress.setText).foregroundStyle(Palette.onSlateSecondary)
            Text("\(progress.goal.kind.needs). Started \(progress.goal.startDate.formatted(date: .abbreviated, time: .omitted)).")
                .font(.subheadline).foregroundStyle(Palette.onSlateSecondary)
            Button("Clear goal") { confirmsClear = true }.font(.headline).foregroundStyle(Palette.slateDownswing).frame(minHeight: 44)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.slate, in: .rect(cornerRadius: 16))
    }

    @ViewBuilder private func related(_ kind: PracticeGoal.Kind) -> some View {
        let drills = controller.drills.filter { drill in
            drill.metric == kind.metric && (kind != .smoothPutting || drill.strokes?.contains(.putt) != false)
        }
        if !drills.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading("Drills that help")
                DrillList(drills: drills)
            }
        }
    }

    private func option(_ kind: PracticeGoal.Kind) -> some View {
        Button {
            if controller.settings.goal == nil { Task { await controller.setGoal(kind) } } else { pending = kind }
        } label: {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: kind.symbol).font(.title3).foregroundStyle(Palette.persimmon).frame(width: 28).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(kind.title).font(.headline).foregroundStyle(Palette.ink)
                    Text(kind.explanation).font(.subheadline).foregroundStyle(Palette.ink)
                    Text(kind.needs).font(.caption).foregroundStyle(Palette.inkSecondary)
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(16)
            .background(Palette.card, in: .rect(cornerRadius: 20))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

#if DEBUG
#Preview("Goal card") {
    let goal = PracticeGoal(kind: .steadyTempo, startDate: .now)
    let progress = GoalProgress(goal: goal, level: 3, isComplete: false, currentSet: [true, true, false, true], requiredHits: 7, requirement: "Tempo within 0.2 of 3.0 : 1")
    VStack { GoalSlots(progress: progress); LevelSteps(progress: progress); Text(progress.setText) }.padding()
}
#Preview { PreviewHost { NavigationStack { GoalView().appDestinations() } } }
#endif
