import SwiftUI

/// One choice from a short row that scrolls sideways when it does not fit.
struct ChipPicker<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    let chip: Color

    init(_ label: String, selection: Binding<Value>, options: [(Value, String)], chip: Color = Palette.card) {
        self.label = label
        _selection = selection
        self.chip = chip
        self.options = options.map { (value: $0.0, title: $0.1) }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(options, id: \.value) { option in
                        let isSelected = option.value == selection
                        Button(option.title) { selection = option.value }
                            .font(.headline)
                            .foregroundStyle(isSelected ? Palette.card : Palette.ink)
                            .padding(.horizontal, 13).padding(.vertical, 8).frame(minHeight: 46)
                            .background(isSelected ? Palette.ink : chip, in: .rect(cornerRadius: 10))
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .id(option.value)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .onAppear { proxy.scrollTo(selection) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}
