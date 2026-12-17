import SwiftUI

struct ReviewView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.documentDropTargeted) private var isDropTargeted

    var body: some View {
        VStack(spacing: 0) {
            VSplitView {
                previewPane
                findingsPane
            }
            statusBar
        }
        .onDrop(
            of: [.fileURL],
            delegate: DocumentDropDelegate(isTargeted: isDropTargeted) { url in
                viewModel.process(url: url)
            }
        )
        .sheet(item: editingCandidateBinding) { candidate in
            PlaceholderEditSheet(candidate: candidate)
                .environmentObject(viewModel)
        }
    }

    private var editingCandidateBinding: Binding<RedactionCandidate?> {
        Binding(
            get: {
                guard let id = viewModel.editingTagCandidateID else { return nil }
                return viewModel.candidates.first { $0.id == id }
            },
            set: { viewModel.editingTagCandidateID = $0?.id }
        )
    }

    private var previewPane: some View {
        VStack(spacing: 0) {
            paneHeader("Documento tachado")
            RedactedPreviewTextView(
                text: viewModel.redactedPreview,
                highlightNeedle: viewModel.focusedPreviewNeedle,
                highlightPulse: viewModel.highlightPulse,
                searchQuery: viewModel.documentSearch,
                searchMatches: viewModel.searchMatches,
                currentSearchMatch: viewModel.currentSearchMatch,
                onSelectionChange: { snippet in
                    viewModel.selectedPreviewText = snippet
                },
                onRedact: { snippet in
                    viewModel.addRedaction(fromSelectedText: snippet)
                },
                onOpenFile: { url in
                    viewModel.process(url: url)
                }
            )
        }
        .frame(minHeight: 140)
    }

    private var findingsPane: some View {
        VStack(spacing: 0) {
            if !viewModel.candidates.isEmpty {
                selectionBar
            }

            if viewModel.candidates.isEmpty {
                ContentUnavailableView(
                    "No se detectaron datos personales",
                    systemImage: "checkmark.shield",
                    description: Text("Puedes copiar el documento o abrir otro archivo.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table($viewModel.candidates, selection: $viewModel.focusedCandidateID) {
                    TableColumn("Incluir") { $candidate in
                        Toggle("Incluir en el tachado", isOn: $candidate.isSelected)
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                            .help("Incluir este hallazgo en el documento tachado")
                    }
                    .width(min: 52, ideal: 64, max: 80)

                    TableColumn("Tipo") { $candidate in
                        TypePicker(type: $candidate.type)
                    }
                    .width(min: 128, ideal: 148, max: 180)

                    TableColumn("Texto") { $candidate in
                        Text(candidate.originalText)
                            .lineLimit(2)
                    }

                    TableColumn("Etiqueta") { $candidate in
                        PlaceholderTagEditor(
                            text: viewModel.placeholderBinding(for: candidate),
                            isCustom: viewModel.hasCustomPlaceholder(for: candidate),
                            isSelected: candidate.isSelected,
                            onReset: { viewModel.clearCustomPlaceholder(for: candidate) }
                        )
                    }
                    .width(min: 140, ideal: 180, max: 240)
                }
                .tableStyle(.inset)
                .contextMenu(forSelectionType: RedactionCandidate.ID.self) { ids in
                    rowMenu(for: ids)
                } primaryAction: { ids in
                    if let id = ids.first {
                        viewModel.editingTagCandidateID = id
                    }
                }
                .onChange(of: viewModel.focusedCandidateID) { _, _ in
                    viewModel.pulsePreviewHighlight()
                }
            }
        }
        .frame(minHeight: 180)
    }

    // MARK: Selection toggles

    private var selectionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                selectionToggle(type: nil, title: "Todos")
                Divider().frame(height: 14)
                ForEach(viewModel.presentTypes) { type in
                    selectionToggle(type: type, title: type.pluralName)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(.bar)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private func selectionToggle(type: PIIType?, title: String) -> some View {
        let counts = viewModel.count(of: type)
        return Toggle(sources: viewModel.selectionSources(for: type), isOn: \.self) {
            HStack(spacing: 4) {
                if let type {
                    Circle()
                        .fill(type.badgeBackground)
                        .frame(width: 7, height: 7)
                }
                Text(title)
                    .fontWeight(type == nil ? .semibold : .regular)
                Text("\(counts.selected)/\(counts.total)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .font(.callout)
            .fixedSize()
        }
        .toggleStyle(.checkbox)
        .help(type == nil
              ? "Incluir o quitar todos los hallazgos"
              : "Incluir o quitar todos los hallazgos de tipo \(type!.displayName.lowercased())")
    }

    @ViewBuilder
    private func rowMenu(for ids: Set<RedactionCandidate.ID>) -> some View {
        let rows = viewModel.candidates.filter { ids.contains($0.id) }
        if rows.count == 1, let row = rows.first {
            Button("Editar etiqueta…") {
                viewModel.editingTagCandidateID = row.id
            }
            if viewModel.hasCustomPlaceholder(for: row) {
                Button("Restablecer etiqueta") {
                    viewModel.clearCustomPlaceholder(for: row)
                }
            }
            Divider()
        }
        if !rows.isEmpty {
            Button("Incluir") { viewModel.setSelected(true, ids: ids) }
            Button("Quitar") { viewModel.setSelected(false, ids: ids) }
        }
    }

    private func paneHeader(_ title: String, subtitle: String? = nil) -> some View {
        paneHeader(title, subtitle: subtitle) { EmptyView() }
    }

    private func paneHeader<Accessory: View>(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            accessory()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            Text(statusText)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private var statusText: String {
        let total = viewModel.candidates.count
        if total == 0 {
            return "Ningún hallazgo"
        }
        return "\(viewModel.selectedCount) de \(total) seleccionados"
    }
}

#if DEBUG
#Preview {
    ReviewView()
        .environmentObject(AppViewModel.preview(state: .reviewing))
        .frame(width: 980, height: 680)
}
#endif
