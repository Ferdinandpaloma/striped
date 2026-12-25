import SwiftUI
import WidgetKit

@main
struct SwingwrightWidgets: WidgetBundle {
    var body: some Widget { PracticeLiveActivity() }
}

struct PracticeLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PracticeActivityAttributes.self) { context in
            Text("\(context.state.swingCount) swings")
        } dynamicIsland: { context in
            DynamicIsland { DynamicIslandExpandedRegion(.center) { Text("\(context.state.swingCount) swings") } }
            compactLeading: { Text("\(context.state.swingCount)") } compactTrailing: { EmptyView() }
            minimal: { Text("\(context.state.swingCount)") }
        }
    }
}
