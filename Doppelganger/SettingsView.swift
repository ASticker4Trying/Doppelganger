import SwiftUI

/// Settings: the PC addresses (pre-filled), the model — chosen
/// from the list the PC itself reports (build 2 feature 1), the
/// context size, Doppelganger's own speaking rate and read-aloud
/// default, the braille-clean toggle, and his standing
/// instructions. Labels name the action; explanations live in
/// hints and footers (audit finding 18).
struct SettingsView: View {
  @EnvironmentObject private var settings: SettingsStore
  @EnvironmentObject private var store: ChatStore

  private var modelOptions: [String] {
    var options = settings.availableModels
    if !options.contains(settings.model) {
      options.insert(settings.model, at: 0)
    }
    return options
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("PC address", text: $settings.pcAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .accessibilityLabel("PC address")
            .accessibilityHint("The address of Ollama on the PC.")
          TextField("Home network address", text: $settings.lanAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .accessibilityLabel("Home network address")
            .accessibilityHint("Your PC's address on your home network. Tried when the PC address does not answer.")
          Picker("Model", selection: $settings.model) {
            ForEach(modelOptions, id: \.self) { choice in
              Text(SettingsStore.displayName(for: choice)).tag(choice)
            }
          }
          .accessibilityLabel("Model")
          .accessibilityHint("Which model on the PC answers.")
          Button {
            Task { await store.loadAvailableModels() }
          } label: {
            Label("Reload model list", systemImage: "arrow.clockwise")
          }
          .accessibilityLabel("Reload model list")
        } header: {
          Text("Your PC")
        } footer: {
          Text("Doppelganger talks to the model on your PC. The model list comes from the PC itself — the everyday model is qwen3-vl:4b-instruct. Chats and memory are stored on the PC too.")
        }

        Section {
          Picker("Context size", selection: $settings.numCtx) {
            ForEach(SettingsStore.contextChoices, id: \.self) { size in
              Text("\(size) tokens").tag(size)
            }
          }
          .accessibilityLabel("Context size")
          .accessibilityHint("How much of a long chat the model holds in mind at once.")
        } header: {
          Text("Memory")
        } footer: {
          Text("How much of a long chat the model can hold in mind at once. Larger remembers more, but replies can start slower and use more of the PC. Older turns are summarized rather than dropped.")
        }

        Section {
          Toggle("Read replies aloud automatically", isOn: $settings.autoReadAloud)
            .accessibilityLabel("Read replies aloud automatically")
            .accessibilityHint("When on, each reply is spoken as it finishes.")
          Stepper(value: $settings.speechRatePercent, in: 10...100, step: 5) {
            Text("Speaking rate: \(settings.speechRatePercent) percent")
          }
          .accessibilityLabel("Speaking rate")
          .accessibilityHint("Doppelganger's own read-aloud speed. Fifty percent is normal speed.")
        } header: {
          Text("Speech")
        } footer: {
          Text("Auto-read is off by default. Either way, every reply has its own Read aloud button, and speech stops the moment you do anything else.")
        }

        Section {
          Toggle("Shape replies for the braille display", isOn: $settings.brailleCleanFormatting)
            .accessibilityLabel("Shape replies for the braille display")
            .accessibilityHint("Asks the model for short plain sentences, with no markdown, lists, or tables.")
        } header: {
          Text("Braille display")
        } footer: {
          Text("Short plain sentences in every reply — nothing decorative under your fingers. Replies are also cleaned of markdown symbols before they are shown or spoken, whether this is on or not.")
        }

        Section {
          TextField("Standing instructions", text: $settings.standingInstructions, axis: .vertical)
            .lineLimit(3...8)
            .accessibilityLabel("Standing instructions")
            .accessibilityHint("Sent to the model at the start of every chat.")
        } header: {
          Text("Standing instructions")
        } footer: {
          Text("In your own words — how you want the model to answer, every time. Leave empty for none.")
        }
      }
      .navigationTitle("Settings")
      .task {
        await store.loadAvailableModels()
      }
    }
  }
}
