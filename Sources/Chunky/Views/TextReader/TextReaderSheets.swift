#if !os(tvOS)
import SwiftUI

struct TextReaderSettingsView: View {
    @AppStorage(TextReaderStyle.fontSizeKey) private var fontSize = TextReaderStyle.defaultFontSize
    @AppStorage(TextReaderStyle.themeKey) private var theme = TextReaderStyle.Theme.automatic
    @AppStorage(TextReaderStyle.marginsKey) private var margins = TextReaderStyle.Margins.medium

    var body: some View {
        Form {
            Stepper(value: $fontSize, in: TextReaderStyle.fontSizes) {
                Text("Dimensione testo: \(fontSize)")
            }
            .accessibilityIdentifier("textReader.fontSize")
            Picker("Tema", selection: $theme) {
                Text("Automatico").tag(TextReaderStyle.Theme.automatic)
                Text("Chiaro").tag(TextReaderStyle.Theme.light)
                Text("Seppia").tag(TextReaderStyle.Theme.sepia)
                Text("Scuro").tag(TextReaderStyle.Theme.dark)
            }
            Picker("Margini", selection: $margins) {
                Text("Stretti").tag(TextReaderStyle.Margins.narrow)
                Text("Medi").tag(TextReaderStyle.Margins.medium)
                Text("Ampi").tag(TextReaderStyle.Margins.wide)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Aspetto")
    }
}

struct TextReaderContentsView: View {
    let entries: [TextEPUBBook.ContentsEntry]
    let onSelect: (TextEPUBBook.ContentsEntry) -> Void

    var body: some View {
        List(entries) { entry in
            Button {
                onSelect(entry)
            } label: {
                Text(verbatim: entry.title)
                    .padding(.leading, CGFloat(entry.level) * 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .navigationTitle("Indice")
    }
}
#endif
