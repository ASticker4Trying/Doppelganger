import SwiftUI

/// Settings: who answers (build 3 — the model on the PC, or
/// OpenRouter), then that answerer's own fields: the PC addresses
/// and the model the PC reports, or the OpenRouter key, endpoint,
/// and model list. Then the context size, Doppelganger's own
/// speaking rate and read-aloud default, the braille-clean
/// toggle, and his standing instructions. Only the active mode's
/// fields are shown, so it is always plain which settings belong
/// to the mode in use. Labels name the action; explanations live
/// in hints and footers (audit finding 18).
struct SettingsView: View {
  @EnvironmentObject private var settings: SettingsStore
  @EnvironmentObject private var store: ChatStore

  @State private var openRouterKeyDraft = ""
  @State private var showingRemoveKeyConfirm = false

  private var modelOptions: [String] {
    var options = settings.availableModels
    if !options.contains(settings.model) {
      options.insert(settings.model, at: 0)
    }
    return options
  }

  private var openRouterModelOptions: [String] {
    var options = settings.availableOpenRouterModels
    if !options.contains(settings.openRouterModel) {
      options.insert(settings.openRouterModel, at: 0)
    }
    return options
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Picker("Answers come from", selection: $settings.providerMode) {
            ForEach(ChatProviderMode.allCases, id: \.self) { mode in
              Text(mode.label).tag(mode)
            }
          }
          .accessibilityLabel("Answers come from")
          .accessibilityHint("Your PC answers with the model on it, or OpenRouter answers with its cloud models. Chats and memory stay on your PC either way.")
        } header: {
          Text("Who answers")
        } footer: {
          Text(settings.providerMode == .pc
            ? "Your PC is answering. The model runs on your PC, and chats and memory are stored there."
            : "OpenRouter is answering. Chats and memory are still stored on your PC — OpenRouter only writes the replies.")
        }

        Section {
          Toggle("Rolling chat summary", isOn: $settings.chatSummarySync)
            .accessibilityLabel("Rolling chat summary")
            .accessibilityHint("Keeps a short summary of each chat in its record on the PC, and brings the summary back when a chat continues.")
        } header: {
          Text("Chat records")
        } footer: {
          Text("Chats are always saved on the PC, in full, after every exchange. With this on, each chat's record also carries a short summary of the conversation so far, updated as you talk — and reopening a chat brings its summary back into the conversation.")
        }

        if settings.providerMode == .pc {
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
        }

        if settings.providerMode == .openRouter {
          Section {
            LabeledContent(
              "OpenRouter API key",
              value: settings.openRouterKeyPresent ? "Saved in Keychain" : "Not entered"
            )
            .accessibilityElement(children: .combine)
            SecureField("New OpenRouter API key", text: $openRouterKeyDraft)
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .accessibilityLabel("New OpenRouter API key")
            Button("Save OpenRouter key") {
              settings.setOpenRouterAPIKey(openRouterKeyDraft)
              openRouterKeyDraft = ""
              // Announce from the verified value, not the attempt
              // (build 4, design 17): the Keychain write used to
              // be taken on faith. Then check the key against
              // OpenRouter itself, so a mistyped key is named now
              // instead of at the first failed message.
              if settings.openRouterKeyPresent {
                Announce.post("OpenRouter key saved.")
                Task {
                  if await store.openRouterKeyWasRefused() {
                    Announce.post("OpenRouter did not accept that key.")
                  }
                }
              } else {
                Announce.post("The key was not saved.")
              }
            }
            .disabled(openRouterKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("Save OpenRouter key")
            if settings.openRouterKeyPresent {
              Button("Remove OpenRouter key", role: .destructive) {
                showingRemoveKeyConfirm = true
              }
              .accessibilityLabel("Remove OpenRouter key")
            }
            TextField("OpenRouter address", text: $settings.openRouterEndpoint)
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .keyboardType(.URL)
              .accessibilityLabel("OpenRouter address")
              .accessibilityHint("The address Doppelganger sends your messages to in OpenRouter mode.")
            Picker("Model", selection: $settings.openRouterModel) {
              ForEach(openRouterModelOptions, id: \.self) { choice in
                Text(choice).tag(choice)
              }
            }
            .accessibilityLabel("Model")
            .accessibilityHint("Which OpenRouter model answers.")
            Button {
              Task { await store.loadAvailableModels() }
            } label: {
              Label("Reload model list", systemImage: "arrow.clockwise")
            }
            .accessibilityLabel("Reload model list")
          } header: {
            Text("OpenRouter")
          } footer: {
            Text("The key is stored only in this phone's Keychain and is sent only to OpenRouter. The model list comes from OpenRouter itself — the starting pick is anthropic/claude-haiku-5.5. Chats and memory are still stored on your PC, and your standing instructions and remembered facts still apply.")
          }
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
      .confirmationDialog(
        "Remove the OpenRouter key?", isPresented: $showingRemoveKeyConfirm, titleVisibility: .visible
      ) {
        Button("Remove key", role: .destructive) {
          settings.setOpenRouterAPIKey("")
          Announce.post("OpenRouter key removed.")
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("The key cannot be read back once it is removed. You will need a new key from OpenRouter to use OpenRouter again.")
      }
    }
  }
}
