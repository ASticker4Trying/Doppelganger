import SwiftUI

@main
struct DoppelgangerApp: App {
  @StateObject private var store: ChatStore

  init() {
    _store = StateObject(wrappedValue: ChatStore())
  }

  var body: some Scene {
    WindowGroup {
      ContentView()
        .environmentObject(store)
        .environmentObject(store.settings)
        .environmentObject(store.speech)
    }
  }
}
