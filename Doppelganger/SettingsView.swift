import SwiftUI

/// Settings: the PC address (pre-filled), the one real model
/// choice, the read-aloud default, and his standing instructions.
/// No accounts, no keys, nothing else to configure.
struct SettingsView: View {
  @EnvironmentObject private var settings: SettingsStore

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("PC address", text: $settings.pcAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .accessibilityLabel("PC address. The address of Ollama on the PC.")
          Picker("Model", selection: $settings.model) {
            ForEach(SettingsStore.modelChoices, id: \.self) { choice in
              Text(Self.label(for: choice)).tag(choice)
            }
          }
          .accessibilityLabel("Model. Which model on the PC answers.")
        } header: {
          Text("Your PC")
        } footer: {
          Text("Doppelganger talks to the model on your PC at this address. Chats and memory are stored on the PC too.")
        }

        Section {
          Toggle("Read replies aloud automatically", isOn: $settings.autoReadAloud)
            .accessibilityLabel("Read replies aloud automatically. When on, each reply is spoken as it finishes.")
        } header: {
          Text("Speech")
        } footer: {
          Text("Off by default. Either way, every reply has its own Read aloud button.")
        }

        Section {
          TextField("Standing instructions", text: $settings.standingInstructions, axis: .vertical)
            .lineLimit(3...8)
            .accessibilityLabel("Standing instructions. Sent to the model at the start of every chat.")
        } header: {
          Text("Standing instructions")
        } footer: {
          Text("In your own words — how you want the model to answer, every time. Leave empty for none.")
        }
      }
      .navigationTitle("Settings")
    }
  }

  static func label(for model: String) -> String {
    switch model {
    case SettingsStore.mainModel: return "Mimic (main model)"
    case SettingsStore.rollbackModel: return "Older model (rollback)"
    default: return model
    }
  }
}
