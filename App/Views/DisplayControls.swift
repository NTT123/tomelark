import SwiftUI

/// Colours, font and size of the text. Settings shows them, and the reader's "Aa" button.
struct DisplayControls: View {
    @AppStorage(Pref.appearance) private var appearance = Appearance.auto
    @AppStorage(Pref.font) private var font = ReaderFont.newYork
    @AppStorage(Pref.size) private var size = 19.0
    @AppStorage(Pref.spacing) private var spacing = 0.45

    var body: some View {
        Picker("Appearance", selection: $appearance) { ForEach(Appearance.allCases) { Text($0.label).tag($0) } }
        Picker("Font", selection: $font) { ForEach(ReaderFont.allCases) { Text($0.label).tag($0) } }
        Stepper("Text size: \(Int(size))", value: $size, in: Pref.sizes, step: 1)
        Picker("Line spacing", selection: $spacing) {
            Text("Narrow").tag(0.25)
            Text("Medium").tag(0.45)
            Text("Wide").tag(0.7)
        }
        Text(
            "The moon hung round and high above the river, and everything lay still, as if the whole valley had fallen asleep."
        )
        .font(font.font(size)).lineSpacing(size * spacing).padding(.vertical, 4)
    }
}
