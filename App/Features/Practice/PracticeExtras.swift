import SwiftUI
import SwingCore

/// The latest session, the one thing to work on, and its drill.
struct LastTimeSection: View {
    let session: SessionRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading("Last time")
            Card(spacing: 14) {
                NavigationLink(value: SessionLink(id: session.id)) {
                    HStack {
                        SessionRow(session: session, showsSimulated: false)
                        Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.inkSecondary).accessibilityHidden(true)
                    }
                }
                .buttonStyle(.plain)
                if let focus = session.insights.first(where: { $0.severity == .attention }) ?? session.insights.first {
                    Divider().overlay(Palette.line)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(focus.severity == .attention ? "Work on this next" : "How it went").font(.subheadline).foregroundStyle(Palette.inkSecondary)
                        Text(focus.title).font(.headline).foregroundStyle(Palette.ink)
                    }
                    .accessibilityElement(children: .combine)
                    if let drill = focus.drill {
                        NavigationLink(value: DrillLink(drill: drill)) { DrillRow(drill: drill) }
                            .buttonStyle(.plain).background(Palette.inset, in: .rect(cornerRadius: 12))
                    }
                }
            }
        }
    }
}

struct DrillsLink: View {
    var body: some View {
        NavigationLink(value: DrillLibraryLink()) {
            Card {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Drills").font(.cardHeading).foregroundStyle(Palette.ink)
                        Text("Browse by stroke and by what they train.").font(.subheadline).foregroundStyle(Palette.inkSecondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.inkSecondary).accessibilityHidden(true)
                }
            }
            .multilineTextAlignment(.leading)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

/// Totals of the last 30 days for the swings chosen on the Progress tab.
struct MonthSummary: View {
    let sessions: [SessionRecord]
    let scope: ProgressScope

    var body: some View {
        let recent = scope.sessions(in: sessions).filter { $0.startDate > Date().addingTimeInterval(-30 * 86_400) }
        let swings = recent.flatMap(\.countedSwings), tempo = swings.statistics(.tempoRatio)
        VStack(alignment: .leading, spacing: 10) {
            Text("Last 30 days").font(.screenHeading).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
            StatStrip(cells: [StatCell(label: "Sessions", value: "\(recent.count)"), StatCell(label: "Swings", value: "\(swings.count)"),
                              StatCell(label: "Steady", value: tempo?.consistency.map(Format.percent), note: tempo?.consistency == nil ? "Needs 3 swings" : "Tempo")])
        }
    }
}
