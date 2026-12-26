import SwiftUI
import SwingCore
import SwingSession

/// One swing in a list: number, tempo drawn to scale, and edit actions. Screens that list simulated swings
/// carry the simulated banner.
struct SwingRow: View {
    let swing: SwingRecord
    var showsClub = false
    @Environment(PracticeController.self) private var controller
    @State private var confirmsRemoval = false

    var body: some View {
        HStack(spacing: 4) {
            NavigationLink(value: swing.link) {
                HStack(spacing: 14) {
                    Text("\(swing.index)").font(.figure).monospacedDigit().foregroundStyle(Palette.inkSecondary)
                        .frame(minWidth: 30, alignment: .leading)
                    VStack(alignment: .leading, spacing: 6) {
                        ViewThatFits(in: .horizontal) {
                            HStack { headline }
                            VStack(alignment: .leading, spacing: 4) { headline }
                        }
                        TempoBar(backswing: swing.timeline.backswingDuration, downswing: swing.timeline.downswingDuration, height: 7)
                            .opacity(swing.isPracticeSwing ? 0.4 : 1)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(swing.spokenSummary)
            Menu {
                Button {
                    Task { await controller.setPracticeSwing(!swing.isPracticeSwing, swing: swing) }
                } label: {
                    Label(swing.isPracticeSwing ? "Count this swing" : "Mark as practice swing",
                          systemImage: swing.isPracticeSwing ? "plus.circle" : "minus.circle")
                }
                Button("Not a swing", systemImage: "trash", role: .destructive) { confirmsRemoval = true }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(.rect)
            }
            .accessibilityLabel("Edit swing \(swing.index)")
        }
        .padding(.leading, 14).padding(.vertical, 8)
        .confirmationDialog("Remove this swing?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Remove swing", role: .destructive) { Task { await controller.deleteSwing(swing) } }
        } message: { Text("It will be taken out of this session and its averages.") }
    }

    @ViewBuilder private var headline: some View {
        Text(swing.value(.tempoRatio).map(Format.ratio) ?? "No tempo").font(.headline).monospacedDigit().foregroundStyle(Palette.ink)
        if let label = swing.label { Text(label).font(.subheadline).foregroundStyle(Palette.inkSecondary) }
        if showsClub { Text(swing.club.displayName).font(.subheadline).foregroundStyle(Palette.inkSecondary) }
        if swing.isPracticeSwing { StatusChip(text: "Practice swing", symbol: "minus.circle") }
    }
}

struct SwingList: View {
    let swings: [SwingRecord]
    var showsClub = false
    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(swings) { swing in
                SwingRow(swing: swing, showsClub: showsClub)
                if swing.id != swings.last?.id { Divider().overlay(Palette.line).padding(.leading, 58) }
            }
        }
        .padding(.vertical, 4)
        .background(Palette.card, in: .rect(cornerRadius: 14))
    }
}

struct SessionRow: View {
    let session: SessionRecord
    /// Off where the screen already says so.
    var showsSimulated = true
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(session.startDate.formatted(date: .abbreviated, time: .shortened)).font(.headline).foregroundStyle(Palette.ink)
            let tempo = session.swings.statistics(.tempoRatio)?.mean
            Text([session.club.displayName, Format.swings(session.swings.count), tempo.map { "average tempo " + Format.ratio($0) }]
                .compactMap { $0 }.joined(separator: ", "))
                .font(.subheadline).foregroundStyle(Palette.inkSecondary)
            if session.isSimulated, showsSimulated { StatusChip(text: "Simulated", symbol: "waveform.path", tone: .caution) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
