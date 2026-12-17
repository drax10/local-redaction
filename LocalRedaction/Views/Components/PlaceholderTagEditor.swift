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
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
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

/// Sheet for changing a finding's etiqueta. The new etiqueta is saved as a
/// global rule, so the same text gets it in every document.
struct PlaceholderEditSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let candidate: RedactionCandidate

    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Editar etiqueta")
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text("Texto original")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(candidate.originalText)
                    .textSelection(.enabled)
                    .lineLimit(3)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Sustituir por")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Etiqueta", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .focused($isFocused)
                    .onSubmit(save)

                HStack(spacing: 6) {
                    ForEach(viewModel.suggestedTags(for: candidate), id: \.self) { suggestion in
                        Button(suggestion) { draft = suggestion }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .font(.caption.monospaced())
                    }
                }
            }

            Text("Se usará para este texto en todos los documentos. Déjalo vacío para volver a la etiqueta automática.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                if viewModel.hasCustomPlaceholder(for: candidate) {
                    Button("Restablecer") {
                        viewModel.clearCustomPlaceholder(for: candidate)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Guardar", action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            draft = viewModel.tag(for: candidate)
            isFocused = true
        }
    }

    private func save() {
        viewModel.setCustomPlaceholder(for: candidate, proposed: draft)
        dismiss()
    }
}
