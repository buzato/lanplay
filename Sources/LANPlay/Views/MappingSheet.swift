import SwiftUI

/// Lets the user send a different console button for each physical button.
struct MappingSheet: View {
    @Binding var mapping: ButtonMapping
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    ForEach(PSButton.physical) { physical in
                        Picker(physical.label, selection: Binding(
                            get: { mapping.target(of: physical) },
                            set: { target in
                                if target == physical { mapping.remap[physical] = nil } else { mapping.remap[physical] = target }
                            })) {
                            ForEach(PSButton.allCases) { Text($0.label).tag($0) }
                        }
                        .foregroundStyle(mapping.target(of: physical) == physical ? .primary : Color.accentColor)
                    }
                } header: {
                    Text("Botão no controle → o que o PS5 recebe")
                } footer: {
                    Text("Vale para qualquer controle. Os analógicos e o movimento continuam iguais.")
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Restaurar padrão") { mapping = ButtonMapping() }
                    .disabled(mapping.isDefault)
                Spacer()
                Button("Pronto") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 480, height: 640)
    }
}
