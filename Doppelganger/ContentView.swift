import SwiftUI

struct ContentView: View {
  var body: some View {
    TabView {
      ChatListView()
        .tabItem {
          Label("Chats", systemImage: "text.bubble")
        }
      SettingsView()
        .tabItem {
          Label("Settings", systemImage: "gearshape")
        }
    }
  }
}
