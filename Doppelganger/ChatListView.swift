import SwiftUI

/// The conversation log, straight from the PC — summaries only, so
/// opening the app no longer downloads every message of every chat
/// (audit finding 14). Rows are buttons in words; pin and delete
/// live in the row's menu, delete always asks first (finding 1),
/// and a labeled Reload button stands in for pull-to-refresh,
/// which VoiceOver cannot do (finding 15).
///
/// Build 4: pin and delete are also VoiceOver custom actions on
/// every row — summary rows and search results alike (finding
/// 10; a context menu alone is the easiest gesture to miss, and
/// search rows had no menu at all) — and returning from a chat
/// restores focus to the row he opened (finding 11).
struct ChatListView: View {
  @EnvironmentObject private var store: ChatStore
  @EnvironmentObject private var speech: SpeechController
  @State private var searchText = ""
  @State private var showingChat = false
  @State private var pendingDeletion: ChatSummary?
  @State private var lastOpenedID: String?
  @AccessibilityFocusState private var focusedChatID: String?

  var body: some View {
    NavigationStack {
      Group {
        switch store.listState {
        case .loading where store.summaries.isEmpty:
          VStack(spacing: 12) {
            ProgressView()
            Text("Loading chats from the PC…")
              .foregroundStyle(.secondary)
          }
          .accessibilityElement(children: .combine)
          .accessibilityLabel("Loading chats from the PC")
        case .failed(let message) where store.summaries.isEmpty:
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
        ToolbarItem(placement: .secondaryAction) {
          Button {
            Task { await store.loadChats() }
          } label: {
            Label("Reload chats", systemImage: "arrow.clockwise")
          }
          .accessibilityLabel("Reload chats")
        }
      }
      .navigationDestination(isPresented: $showingChat) {
        ChatView()
      }
      .confirmationDialog(
        "Delete this chat?", isPresented: deletionBinding, titleVisibility: .visible
      ) {
        Button("Delete chat", role: .destructive) {
          if let summary = pendingDeletion {
            Task { await store.deleteChat(id: summary.id) }
          }
          pendingDeletion = nil
        }
        Button("Cancel", role: .cancel) {
          pendingDeletion = nil
        }
      } message: {
        Text("This removes “\(pendingDeletion?.title ?? "this chat")” from the PC as well. It cannot be undone.")
      }
      .task {
        if store.listState == .idle {
          await store.loadChats()
        }
        await store.loadAvailableModels()
      }
    }
  }

  private var deletionBinding: Binding<Bool> {
    Binding(
      get: { pendingDeletion != nil },
      set: { if !$0 { pendingDeletion = nil } }
    )
  }

  private var chatList: some View {
    List {
      if let message = store.listStatusMessage {
        Section {
          Text(message)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
      }
      if let results = store.searchResults {
        Section {
          if results.isEmpty {
            Text("No chats match that search.")
              .foregroundStyle(.secondary)
              .accessibilityElement(children: .combine)
          } else {
            ForEach(results) { chat in
              Button {
                speech.stop()
                lastOpenedID = chat.id
                store.openChat(full: chat)
                showingChat = true
              } label: {
                VStack(alignment: .leading, spacing: 2) {
                  Text(chat.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                  Text(Self.subtitle(count: chat.messages.count, updated: chat.updated))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
              }
              .accessibilityLabel("Open chat: \(chat.title). \(Self.subtitle(count: chat.messages.count, updated: chat.updated))\(store.isPinned(chat.id) ? ". Pinned." : "")")
              .accessibilityFocused($focusedChatID, equals: chat.id)
              .accessibilityActions {
                Button(store.isPinned(chat.id) ? "Unpin chat" : "Pin chat") {
                  store.togglePin(id: chat.id)
                }
                Button("Delete chat", role: .destructive) {
                  pendingDeletion = ChatSummary(
                    id: chat.id, title: chat.title, model: chat.model,
                    messageCount: chat.messages.count, created: chat.created, updated: chat.updated)
                }
              }
              .contextMenu {
                Button {
                  store.togglePin(id: chat.id)
                } label: {
                  Label(
                    store.isPinned(chat.id) ? "Unpin chat" : "Pin chat",
                    systemImage: store.isPinned(chat.id) ? "pin.slash" : "pin")
                }
                Button(role: .destructive) {
                  pendingDeletion = ChatSummary(
                    id: chat.id, title: chat.title, model: chat.model,
                    messageCount: chat.messages.count, created: chat.created, updated: chat.updated)
                } label: {
                  Label("Delete chat", systemImage: "trash")
                }
              }
            }
          }
        } header: {
          Text("Search results")
        }
      }
      Section {
        if store.summaries.isEmpty && store.searchResults == nil && store.listState == .loaded {
          Text("No chats yet. Your chats live on the PC.")
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
        ForEach(store.summaries) { summary in
          Button {
            speech.stop()
            lastOpenedID = summary.id
            store.openChat(summary: summary)
            showingChat = true
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(summary.title)
                .font(.headline)
                .foregroundStyle(.primary)
              Text(Self.subtitle(count: summary.messageCount, updated: summary.updated))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
          .accessibilityLabel(
            "Open chat: \(summary.title). \(Self.subtitle(count: summary.messageCount, updated: summary.updated))\(store.isPinned(summary.id) ? ". Pinned." : "")")
          .accessibilityFocused($focusedChatID, equals: summary.id)
          .accessibilityActions {
            Button(store.isPinned(summary.id) ? "Unpin chat" : "Pin chat") {
              store.togglePin(id: summary.id)
            }
            Button("Delete chat", role: .destructive) {
              pendingDeletion = summary
            }
          }
          .contextMenu {
            Button {
              store.togglePin(id: summary.id)
            } label: {
              Label(
                store.isPinned(summary.id) ? "Unpin chat" : "Pin chat",
                systemImage: store.isPinned(summary.id) ? "pin.slash" : "pin")
            }
            Button(role: .destructive) {
              pendingDeletion = summary
            } label: {
              Label("Delete chat", systemImage: "trash")
            }
          }
        }
      }
    }
    .listStyle(.plain)
    .onAppear {
      // Back from a chat: focus returns to the row he opened
      // instead of the top of the list (build 4, finding 11).
      if let lastOpenedID {
        focusedChatID = lastOpenedID
      }
    }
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

  static func subtitle(count: Int, updated: String?) -> String {
    let turns = count == 1 ? "1 message" : "\(count) messages"
    if let updated, let date = isoFormatter.date(from: updated) {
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
