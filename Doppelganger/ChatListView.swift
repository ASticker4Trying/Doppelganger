import SwiftUI

/// The conversation log, straight from the PC. Rows are buttons in
/// words; rename and delete live inside each chat as well as in the
/// row's menu, so nothing depends on a gesture alone.
struct ChatListView: View {
  @EnvironmentObject private var store: ChatStore
  @EnvironmentObject private var speech: SpeechController
  @State private var searchText = ""
  @State private var showingChat = false

  private var displayedChats: [ChatConversation] {
    if store.searchResults != nil { return store.searchResults ?? [] }
    return store.chats
  }

  var body: some View {
    NavigationStack {
      Group {
        switch store.listState {
        case .loading where store.chats.isEmpty:
          VStack(spacing: 12) {
            ProgressView()
            Text("Loading chats from the PC…")
              .foregroundStyle(.secondary)
          }
          .accessibilityElement(children: .combine)
          .accessibilityLabel("Loading chats from the PC")
        case .failed(let message) where store.chats.isEmpty:
          VStack(alignment: .leading, spacing: 12) {
            Text(message)
              .foregroundStyle(.secondary)
            Button("Try again") {
              Task { await store.loadChats() }
            }
            .accessibilityLabel("Try loading chats again")
          }
          .padding()
        default:
          chatList
        }
      }
      .navigationTitle("Chats")
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          Button {
            speech.stop()
            store.startNewChat()
            showingChat = true
          } label: {
            Label("New chat", systemImage: "square.and.pencil")
          }
          .accessibilityLabel("New chat")
        }
      }
      .navigationDestination(isPresented: $showingChat) {
        ChatView()
      }
      .task {
        if store.listState == .idle {
          await store.loadChats()
        }
      }
      .refreshable {
        await store.loadChats()
      }
    }
  }

  private var chatList: some View {
    List {
      if store.searchResults != nil {
        Section {
          if displayedChats.isEmpty {
            Text("No chats match that search.")
              .foregroundStyle(.secondary)
          }
        } header: {
          Text("Search results")
        }
      }
      Section {
        ForEach(displayedChats) { chat in
          Button {
            speech.stop()
            Task {
              await store.openChat(chat)
              showingChat = true
            }
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(chat.title)
                .font(.headline)
                .foregroundStyle(.primary)
              Text(Self.subtitle(for: chat))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
          .accessibilityLabel("Open chat: \(chat.title). \(Self.subtitle(for: chat))")
          .contextMenu {
            Button(role: .destructive) {
              Task { await store.deleteChat(chat) }
            } label: {
              Label("Delete chat", systemImage: "trash")
            }
          }
        }
      }
    }
    .listStyle(.plain)
    .searchable(text: $searchText, prompt: "Search inside all chats")
    .onSubmit(of: .search) {
      Task { await store.search(query: searchText) }
    }
    .onChange(of: searchText) { _, newValue in
      if newValue.trimmingCharacters(in: .whitespaces).isEmpty {
        store.clearSearch()
      }
    }
  }

  static func subtitle(for chat: ChatConversation) -> String {
    let count = chat.messages.count
    let turns = count == 1 ? "1 message" : "\(count) messages"
    if let updated = chat.updated, let date = isoFormatter.date(from: updated) {
      return "\(turns), last active \(displayFormatter.string(from: date))"
    }
    return turns
  }

  private static let isoFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()

  private static let displayFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    return formatter
  }()
}
