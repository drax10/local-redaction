import SwiftUI

struct PlaceholderTagEditor: View {
    @Binding var text: String
    var isCustom: Bool
    var isSelected: Bool
    var onReset: () -> Void

    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            TextField("Etiqueta", text: $draft)
                .textFieldStyle(.plain)
                .font(.body.monospaced())
                .foregroundStyle(foreground)
                .focused($isFocused)
                .onSubmit(commit)
                .help(helpText)
                .onAppear { draft = text }
                .onChange(of: text) { _, newValue in
                    if !isFocused {
                        draft = newValue
                    }
                }
                .onChange(of: isFocused) { _, focused in
                    if focused {
                        draft = text
                    } else {
                        commit()
                    }
                }

            if isCustom {
                Button(action: onReset) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Volver a la etiqueta numerada")
            }
        }
    }

    private var foreground: Color {
        if isCustom {
            return .accentColor
        }
        return isSelected ? .primary : .secondary
    }

    private var helpText: String {
        if isCustom {
            return "Sustituto global para este texto. Se usa en todos los documentos. Pulsa restaurar o borra el campo para volver a la etiqueta numerada."
        }
        return "Escribe un sustituto (por ejemplo JD) para usar esa etiqueta en todos los documentos en lugar de la numerada."
    }

    private func commit() {
        text = draft
        draft = text
    }
}
