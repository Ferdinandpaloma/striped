import SwiftUI
import SwingCore

/// One mark per swing of the current set of ten: filled for a hit, open for a miss, faint while still to come.
/// Also compiled into the watch app through a link in `Watch/UI`.
struct GoalMarks: View {
    let set: [Bool]
    let hit: Color
    let miss: Color
    var size: CGFloat = 10

    var body: some View {
        HStack(spacing: size * 0.4) {
            ForEach(0..<GoalProgress.setSize, id: \.self) { i in
                if i < set.count {
                    Circle().strokeBorder(set[i] ? hit : miss, lineWidth: size / 5)
                        .background(Circle().fill(set[i] ? hit : .clear))
                } else {
                    Circle().strokeBorder(.gray.opacity(0.7), lineWidth: 1)
                }
            }
            .frame(width: size, height: size)
        }
        .accessibilityHidden(true)
    }
}
