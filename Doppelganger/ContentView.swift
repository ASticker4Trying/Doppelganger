import SwiftUI

struct ContentView: View {
  @EnvironmentObject private var store: ChatStore
  @EnvironmentObject private var speech: SpeechController
  @Environment(\.scenePhase) private var scenePhase
  @State private var selectedTab = 0

  var body: some View {
    TabView(selection: $selectedTab) {
      ChatListView()
        .tabItem {
          Label("Chats", systemImage: "text.bubble")
        }
        .tag(0)
      SettingsView()
        .tabItem {
          Label("Settings", systemImage: "gearshape")
        }
        .tag(1)
    }
    // Read-aloud yields on any touch — including a tab switch,
    // which does not fire the chat's onDisappear (audit finding 22).
    .onChange(of: selectedTab) { _, _ in
      speech.stop()
    }
    .onAppear {
      // Pre-warm on open (feature 11): the model loads while he
      // is still deciding what to type.
      store.prewarm()
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active {
        store.prewarm()
        Task {
          await store.processOutbox()
          await store.refreshAwakeStatus()
        }
      }
    }
  }
}
