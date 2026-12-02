import SwiftUI

/// All paths are library paths published by the desktop.
struct FolderContents: View {
    let path: String
    let searching: Bool
    let showCreatedDate: Bool
    let descendants: [MediaItem]
    let direct: [MediaItem]
    let children: [String]
    @EnvironmentObject var player: HopperPlayer
    @EnvironmentObject var client: HopperClient
    @State private var detail: MediaItem?
    @State private var editingItem: MediaItem?
    @State private var bookmarkDraft: BookmarkDraft?

    init(path: String, items: [MediaItem], searching: Bool = false, showCreatedDate: Bool = false) {
        self.path = path
        self.searching = searching
        self.showCreatedDate = showCreatedDate
        let prefix = path.isEmpty ? "" : path + "/"
        descendants = items.filter { path.isEmpty || $0.folder == path || $0.folder.hasPrefix(prefix) }
        direct = searching ? descendants : descendants.filter { $0.folder == path }
        children = Set(descendants.compactMap { item -> String? in
            guard item.folder != path else { return nil }
            return item.folder.dropFirst(prefix.count).split(separator: "/").first.map(String.init)
        }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        let prefix = path.isEmpty ? "" : path + "/"
        if !searching && !children.isEmpty {
            Section("Folders") {
                ForEach(children, id: \.self) { name in
                    NavigationLink(value: prefix + name) { Label(name, systemImage: "folder") }
                }
            }
        }
        if !descendants.isEmpty {
            Section {
                ForEach(direct) { item in
                    let done = item.progress?.completed == true
                    Button { player.playAll(descendants, startingAt: item) } label: { MediaRow(item: item, showCreatedDate: showCreatedDate) }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button { player.enqueue(item) } label: { Label("Queue", systemImage: "text.badge.plus") }
                            Button { player.playNext(item) } label: { Label("Next", systemImage: "text.insert") }.tint(HopperTheme.forest)
                            if item.canKeep { Button { Task { await client.keep(item) } } label: { Label("Keep", systemImage: "arrow.down") }.tint(.orange) }
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button {
                                Task { await client.setCompleted(item, completed: !done) }
                            } label: {
                                Label(done ? "Unplayed" : "Done", systemImage: done ? "arrow.uturn.backward" : "checkmark")
                            }.tint(HopperTheme.forest)
                        }
                        .contextMenu {
                            Button("Play", systemImage: "play.fill") { player.playAll(descendants, startingAt: item) }
                            Button("Play next", systemImage: "text.insert") { player.playNext(item) }
                            Button("Add to queue", systemImage: "text.badge.plus") { player.enqueue(item) }
                            Button("Details & chapters", systemImage: "list.bullet") { detail = item }
                            Button("Edit details", systemImage: "pencil") { editingItem = item }
                            Button("Add bookmark", systemImage: "bookmark") {
                                bookmarkDraft = BookmarkDraft(item: item, position: item.progress?.position ?? 0, quote: "")
                            }
                            Button(done ? "Mark unplayed" : "Mark finished", systemImage: done ? "arrow.uturn.backward.circle" : "checkmark.circle") {
                                Task { await client.setCompleted(item, completed: !done) }
                            }
                            if item.canKeep { Button("Keep on this device", systemImage: "arrow.down.circle") { Task { await client.keep(item) } } }
                        }
                }
            } header: {
                HStack {
                    Text(searching ? "Matches (\(descendants.count))" : "Media (\(descendants.count))")
                    Spacer()
                    Button(path.isEmpty || searching ? "Play all" : "Play folder") { player.playAll(descendants) }
                }
            }
            .sheet(item: $detail) { MediaDetailView(item: $0) }
            .sheet(item: $editingItem) { EditMetadataView(item: $0) }
            .sheet(item: $bookmarkDraft) { AddBookmarkView(draft: $0) }
        } else {
            Text(searching ? "No matching media" : "No media in this folder").foregroundStyle(.secondary)
        }
    }
}
