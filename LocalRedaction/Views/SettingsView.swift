import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var viewModel: AppViewModel

    var body: some View {
        Form {
            Toggle("Sustituir nombres por sus iniciales", isOn: $viewModel.usesNameInitials)

            Text("Con iniciales, «Juan Carlos Hernández López» se sustituye por JCHL. Si dos nombres distintos comparten iniciales, el segundo lleva un número (JCHL 2). Las etiquetas que edites a mano siempre tienen prioridad.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 460)
    }
}
