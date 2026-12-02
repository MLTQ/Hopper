import SwiftUI
import UniformTypeIdentifiers

struct MediaArt: View {
    @EnvironmentObject var client: HopperClient
    let item: MediaItem
    var size: CGFloat = 52
    var body: some View {
        let colors: [Color] = [.init(red: 0.77, green: 0.83, blue: 0.71), .init(red: 0.70, green: 0.80, blue: 0.78), .init(red: 0.84, green: 0.72, blue: 0.59), .init(red: 0.77, green: 0.76, blue: 0.85)]
        let index = Int(item.id.prefix(2), radix: 16) ?? 0
        PodcastCover(urls: client.coverURLs(for: item), size: size) {
            ZStack {
                RoundedRectangle(cornerRadius: size / 10).fill(LinearGradient(colors: [colors[index % colors.count], colors[index % colors.count].opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing))
                Circle().stroke(.white.opacity(0.25), lineWidth: 1).frame(width: size * 0.9).offset(x: size * 0.25, y: -size * 0.2).clipped()
                Text(item.initials).font(.system(size: size * 0.36, weight: .regular, design: .serif)).foregroundColor(Color(red: 0.19, green: 0.34, blue: 0.26))
            }.frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size / 10)).accessibilityHidden(true)
        }
    }
}

struct MediaRow: View {
    let item: MediaItem
    var showCreatedDate: Bool = false
    var body: some View {
        let done = item.progress?.completed == true
        let tags = Array((item.tags ?? []).prefix(3))
        let bmCount = item.bookmarkCount ?? 0
        let subtitleText: String = {
            if showCreatedDate, let date = mediaShortDate(item.effectiveCreatedAt) {
                return "\(item.subtitle) · \(date)"
            }
            return item.subtitle
        }()
        HStack(spacing: 13) {
            MediaArt(item: item)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    .foregroundColor(done ? HopperTheme.muted : HopperTheme.ink)
                HStack(spacing: 5) {
                    Text(subtitleText).font(.caption).foregroundColor(HopperTheme.muted).lineLimit(1)
                    if done {
                        Text("✓ Played").font(.caption2.weight(.semibold)).foregroundColor(HopperTheme.forest)
                    }
                    if item.hasTranscript == true {
                        Image(systemName: "text.quote").font(.caption2).foregroundColor(HopperTheme.muted)
                    }
                    if bmCount > 0 {
                        Text("☆ \(bmCount)").font(.caption2).foregroundColor(HopperTheme.muted)
                    }
                }
                if !tags.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(tags, id: \.self) { tag in
                            Text("#\(tag)")
                                .font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(HopperTheme.surface)
                                .clipShape(Capsule())
                                .foregroundColor(HopperTheme.muted)
                        }
                    }
                }
                if let progress = item.progress, progress.position > 0, !done, let duration = item.duration, duration > 0 {
                    ProgressView(value: min(progress.position / duration, 1)).tint(HopperTheme.forest).frame(maxWidth: 130)
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 4) {
                if let dur = item.duration, dur > 0 {
                    Text(mediaTime(dur)).font(.caption2.monospacedDigit()).foregroundColor(HopperTheme.muted)
                }
                if item.isLocal {
                    Image(systemName: "arrow.down.circle.fill").foregroundColor(HopperTheme.muted).font(.caption)
                }
            }
        }.padding(.vertical, 6)
    }
}

struct LibraryView: View {
    @EnvironmentObject var client: HopperClient
    @EnvironmentObject var player: HopperPlayer
    @State private var search = ""
    @State private var filter = "all"
    @State private var smartFilter = "all"
    @AppStorage("hopper.sort") private var sortBy = "folder"
    @AppStorage("hopper.groupSeries") private var groupSeries = false
    @AppStorage("hopper.spoilerSafe") private var spoilerSafe = false
    @State private var path: [String] = []
    @State private var importing = false
    @State private var deepSearch: SearchResponse?
    @State private var searchTask: Task<Void, Never>?
    @State private var editingItem: MediaItem?
    @State private var creatingShelf = false
    @State private var editingShelf: Shelf?

    private var activeShelf: Shelf? {
        guard filter.hasPrefix("shelf:") else { return nil }
        let id = String(filter.dropFirst("shelf:".count))
        return client.library.shelves?.first { $0.id == id }
    }

    private var isCollectionView: Bool {
        filter != "inbox" && filter != "bookmarks"
    }

    private func matchesSmart(_ item: MediaItem) -> Bool {
        let pos = item.progress?.position ?? 0
        let done = item.progress?.completed == true
        if smartFilter == "archived" { return item.archived == true }
        if item.archived == true { return false }
        switch smartFilter {
        case "unplayed": return !done && pos == 0
        case "in_progress": return !done && pos > 0
        case "local": return item.isLocal
        case "quick": return !done && (item.duration ?? 0) > 0 && (item.duration ?? 0) <= 1500
        case "finished": return done
        default: return true
        }
    }

    private var showCreatedDate: Bool {
        sortBy == "created_desc" || sortBy == "created_asc"
    }

    private var sortLabel: String {
        switch sortBy {
        case "created_desc": return "Created (newest)"
        case "created_asc": return "Created (oldest)"
        case "recent": return "Recently added"
        case "title": return "Title A–Z"
        case "short": return "Shortest"
        case "long": return "Longest"
        case "played": return "Recently played"
        default: return "Folder & title"
        }
    }

    @ViewBuilder
    private var sortPickerContent: some View {
        Picker("Sort by", selection: $sortBy) {
            Text("Folder & title").tag("folder")
            Text("File created (newest)").tag("created_desc")
            Text("File created (oldest)").tag("created_asc")
            Text("Recently added").tag("recent")
            Text("Title A–Z").tag("title")
            Text("Shortest first").tag("short")
            Text("Longest first").tag("long")
            Text("Recently played").tag("played")
        }
    }

    private var items: [MediaItem] {
        let shelfSet: Set<String>? = activeShelf.map { Set($0.itemIds) }
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = client.library.items.filter { item in
            if item.isHidden { return false }
            if let shelfSet, !shelfSet.contains(item.id) { return false }
            if filter == "continue" {
                if item.archived == true || !((item.progress?.position ?? 0) > 0 && item.progress?.completed != true) { return false }
            } else if ["audiobook", "audio", "video"].contains(filter) {
                if item.kind != filter { return false }
            }
            if filter != "folders" && filter != "continue" && !matchesSmart(item) { return false }
            if filter == "folders" && item.archived == true { return false }
            if q.isEmpty { return true }
            let tags = (item.tags ?? []).joined(separator: " ")
            return "\(item.title) \(item.creator) \(item.album) \(item.series ?? "") \(item.folder) \(item.filename) \(tags)"
                .localizedCaseInsensitiveContains(q)
        }
        return filtered.sorted { a, b in
            switch sortBy {
            case "created_desc":
                let ac = a.effectiveCreatedAt, bc = b.effectiveCreatedAt
                if ac != bc { return ac > bc }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            case "created_asc":
                let ac = a.effectiveCreatedAt > 0 ? a.effectiveCreatedAt : UInt64.max
                let bc = b.effectiveCreatedAt > 0 ? b.effectiveCreatedAt : UInt64.max
                if ac != bc { return ac < bc }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            case "recent":
                let aa = a.addedAt ?? 0, ba = b.addedAt ?? 0
                if aa != ba { return aa > ba }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            case "title":
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            case "short":
                return (a.duration ?? .infinity) < (b.duration ?? .infinity)
            case "long":
                return (a.duration ?? 0) > (b.duration ?? 0)
            case "played":
                return (a.progress?.updatedAt ?? 0) > (b.progress?.updatedAt ?? 0)
            default:
                if a.folder != b.folder { return a.folder.localizedStandardCompare(b.folder) == .orderedAscending }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
        }
    }

    private var resumeItem: MediaItem? {
        guard filter == "all", smartFilter == "all", search.isEmpty else { return nil }
        return client.library.items
            .filter { !$0.isHidden && $0.archived != true && ($0.progress?.position ?? 0) > 0 && $0.progress?.completed != true }
            .max { ($0.progress?.updatedAt ?? 0) < ($1.progress?.updatedAt ?? 0) }
    }

    private var headerCopy: (String, String) {
        if let shelf = activeShelf {
            return (shelf.name, shelf.description.isEmpty ? "A curated shelf synced across your devices." : shelf.description)
        }
        switch filter {
        case "inbox": return ("Fresh in the hopper.", "New episodes and recently added audio, ready for triage.")
        case "continue": return ("Pick up the thread.", "Right where you left off. Wherever you are.")
        case "audiobook": return ("Another chapter.", "Long stories. A little time for yourself.")
        case "audio": return ("Good company.", "The voices, sounds, and songs you keep coming back to.")
        case "video": return ("Worth a watch.", "A little something for the bigger picture.")
        case "folders": return ("Folders.", "Browse your shared and imported hierarchy.")
        case "bookmarks": return ("Marked moments.", "Your saved timestamps, notes, and transcript quotes.")
        default: return ("In the hopper.", "Your collection. Everywhere you are.")
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("GOOD THINGS, LINED UP.").font(.system(size: 9, weight: .semibold)).tracking(2).foregroundColor(HopperTheme.muted)
                            Spacer()
                            if let shelf = activeShelf {
                                Button("Edit shelf") { editingShelf = shelf }.font(.caption.weight(.semibold))
                            }
                        }
                        Text(headerCopy.0).font(.system(size: 36, weight: .regular, design: .serif)).foregroundColor(HopperTheme.forest)
                        Text(headerCopy.1).font(.subheadline).foregroundColor(HopperTheme.muted)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                viewChip("all", label: "All (\(client.library.items.filter { !$0.isHidden && $0.archived != true }.count))", icon: "square.stack")
                                viewChip("inbox", label: "Inbox (\(inboxCount(for: client.library)))", icon: "sparkles")
                                viewChip("continue", label: "Continue", icon: "clock")
                                viewChip("audiobook", label: "Audiobooks", icon: "book.closed")
                                viewChip("audio", label: "Audio", icon: "waveform")
                                viewChip("video", label: "Video", icon: "play.rectangle")
                                viewChip("folders", label: "Folders", icon: "folder")
                                viewChip("bookmarks", label: "Bookmarks (\((client.library.bookmarks ?? []).count))", icon: "bookmark")
                                ForEach(client.library.shelves ?? []) { shelf in
                                    viewChip("shelf:\(shelf.id)", label: "\(shelf.name) (\(shelf.itemIds.count))", icon: "books.vertical")
                                }
                                Button {
                                    creatingShelf = true
                                } label: {
                                    Label("New shelf", systemImage: "plus")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 10).padding(.vertical, 6)
                                        .background(HopperTheme.surface)
                                        .clipShape(Capsule())
                                }.buttonStyle(.plain)
                            }
                        }

                        if isCollectionView {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    Menu {
                                        sortPickerContent
                                    } label: {
                                        Label(sortLabel, systemImage: "arrow.up.arrow.down")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 10).padding(.vertical, 5)
                                            .background(sortBy != "folder" ? HopperTheme.forest : HopperTheme.surface)
                                            .foregroundColor(sortBy != "folder" ? .white : HopperTheme.ink)
                                            .clipShape(Capsule())
                                    }
                                    if filter != "folders" && filter != "continue" {
                                        Divider().frame(height: 18)
                                        ForEach([
                                            ("all", "All"),
                                            ("unplayed", "Unplayed"),
                                            ("in_progress", "In progress"),
                                            ("local", "On this device"),
                                            ("quick", "Quick < 25m"),
                                            ("finished", "Finished"),
                                            ("archived", "Archived")
                                        ], id: \.0) { key, label in
                                            Button {
                                                smartFilter = key
                                            } label: {
                                                Text(label)
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                                    .background(smartFilter == key ? HopperTheme.forest : HopperTheme.surface)
                                                    .foregroundColor(smartFilter == key ? .white : HopperTheme.ink)
                                                    .clipShape(Capsule())
                                            }.buttonStyle(.plain)
                                        }
                                        Divider().frame(height: 18)
                                        Button {
                                            groupSeries.toggle()
                                        } label: {
                                            Label("Series", systemImage: "square.stack.3d.up")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 10).padding(.vertical, 5)
                                                .background(groupSeries ? HopperTheme.forest : HopperTheme.surface)
                                                .foregroundColor(groupSeries ? .white : HopperTheme.ink)
                                                .clipShape(Capsule())
                                        }.buttonStyle(.plain)
                                    }
                                    if search.trimmingCharacters(in: .whitespaces).count >= 2 {
                                        Button {
                                            spoilerSafe.toggle()
                                        } label: {
                                            Label("Spoiler-safe", systemImage: "shield.lefthalf.filled")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 10).padding(.vertical, 5)
                                                .background(spoilerSafe ? HopperTheme.forest : HopperTheme.surface)
                                                .foregroundColor(spoilerSafe ? .white : HopperTheme.ink)
                                                .clipShape(Capsule())
                                        }.buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }.padding(.vertical, 12).listRowBackground(HopperTheme.background).listRowSeparator(.hidden)
                }

                if let resume = resumeItem, let progress = resume.progress {
                    Section {
                        Button {
                            Task { await player.play(resume) }
                        } label: {
                            HStack(spacing: 14) {
                                MediaArt(item: resume, size: 62)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text("RIGHT WHERE YOU LEFT OFF").font(.system(size: 9, weight: .bold)).tracking(1.4).foregroundColor(HopperTheme.muted)
                                    Text(resume.title).font(.headline).lineLimit(1)
                                    let left = resume.duration.map { max(0, $0 - progress.position) }
                                    Text("\(resume.subtitle) · \(mediaTime(progress.position)) in\(left.map { " · \(mediaTime($0)) left" } ?? "")")
                                        .font(.caption).foregroundColor(HopperTheme.muted).lineLimit(1)
                                    if let dur = resume.duration, dur > 0 {
                                        ProgressView(value: min(progress.position / dur, 1)).tint(HopperTheme.forest)
                                    }
                                }
                                Spacer()
                                Image(systemName: "play.circle.fill").font(.system(size: 36)).foregroundColor(HopperTheme.forest)
                            }.padding(12).background(HopperTheme.surface).clipShape(RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(.plain).listRowBackground(HopperTheme.background).listRowSeparator(.hidden)
                    }
                }

                if let deepSearch, !search.trimmingCharacters(in: .whitespaces).isEmpty {
                    DeepSearchSectionView(response: deepSearch, spoilerSafe: spoilerSafe)
                }

                if !client.ready {
                    HStack { ProgressView(); Text("Opening your hopper…").font(.subheadline) }.listRowBackground(HopperTheme.background)
                } else if filter == "inbox" {
                    InboxSectionView(query: search) { editingItem = $0 }
                } else if filter == "bookmarks" {
                    BookmarksSectionView(query: search)
                } else if client.library.items.allSatisfy(\.isHidden) {
                    VStack(spacing: 18) {
                        Image(systemName: "tray.and.arrow.down").font(.system(size: 47, weight: .ultraLight)).foregroundColor(HopperTheme.muted)
                        Text("Good things go in here.").font(.system(size: 23, design: .serif))
                        Text("Scan the invitation on your desktop to play its shared media.").font(.subheadline).foregroundColor(HopperTheme.muted).multilineTextAlignment(.center)
                        ScanPairButton().buttonStyle(.borderedProminent)
                        Button("Add a file") { importing = true }
                    }.frame(maxWidth: .infinity).padding(.vertical, 40).listRowBackground(HopperTheme.background).listRowSeparator(.hidden)
                } else if groupSeries && filter != "folders" {
                    SeriesGroupsSectionView(items: items)
                } else {
                    let flatSearch = filter == "folders"
                        ? !search.isEmpty
                        : (!search.isEmpty || sortBy != "folder" || smartFilter != "all" || activeShelf != nil || filter == "continue")
                    FolderContents(path: "", items: items, searching: flatSearch, showCreatedDate: showCreatedDate)
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).hopperScene()
            .navigationTitle("hopper.").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Find titles, transcripts, notes…")
            .onChange(of: search) { _ in triggerDeepSearch() }
            .onChange(of: spoilerSafe) { _ in triggerDeepSearch() }
            .refreshable { await client.refresh(sync: true) }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Picker("Collection", selection: $filter) {
                            Text("Everything").tag("all")
                            Text("Inbox (\(inboxCount(for: client.library)))").tag("inbox")
                            Text("Continue listening").tag("continue")
                            Text("Audiobooks").tag("audiobook")
                            Text("Audio").tag("audio")
                            Text("Video").tag("video")
                            Text("Folders").tag("folders")
                            Text("Bookmarks (\((client.library.bookmarks ?? []).count))").tag("bookmarks")
                            if let shelves = client.library.shelves, !shelves.isEmpty {
                                Divider()
                                ForEach(shelves) { shelf in
                                    Text("Shelf: \(shelf.name)").tag("shelf:\(shelf.id)")
                                }
                            }
                        }
                        Divider()
                        sortPickerContent
                        Toggle("Group series & books", isOn: $groupSeries)
                        Toggle("Spoiler-safe search", isOn: $spoilerSafe)
                        Divider()
                        Button("New shelf…", systemImage: "plus.rectangle.on.folder") { creatingShelf = true }
                    } label: { Image(systemName: "line.3.horizontal.decrease") }.accessibilityLabel("Filter and sort library")
                }
                ToolbarItem(placement: .navigationBarTrailing) { Button { importing = true } label: { Image(systemName: "plus") }.disabled(!client.ready).accessibilityLabel("Add media") }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.audio, .movie, UTType(filenameExtension: "m4b") ?? .audio], allowsMultipleSelection: true) { result in
                switch result { case .success(let urls): Task { await client.importFiles(urls) }; case .failure(let error): client.error = error.localizedDescription }
            }
            .sheet(item: $editingItem) { EditMetadataView(item: $0) }
            .sheet(isPresented: $creatingShelf) { ShelfEditorView(existing: nil) }
            .sheet(item: $editingShelf) { shelf in
                ShelfEditorView(existing: shelf) {
                    if filter == "shelf:\(shelf.id)" { filter = "all" }
                }
            }
            .navigationDestination(for: String.self) { folder in
                List {
                    FolderContents(path: folder, items: items, searching: !search.isEmpty, showCreatedDate: showCreatedDate)
                }
                .listStyle(.plain).scrollContentBackground(.hidden).hopperScene()
                .navigationTitle(folder.split(separator: "/").last.map(String.init) ?? "Folders")
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Menu {
                            sortPickerContent
                        } label: {
                            Label("Sort", systemImage: "arrow.up.arrow.down")
                        }
                        .accessibilityLabel("Sort folder items")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func viewChip(_ key: String, label: String, icon: String) -> some View {
        Button {
            filter = key
        } label: {
            Label(label, systemImage: icon)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 11).padding(.vertical, 6)
                .background(filter == key ? HopperTheme.forest : HopperTheme.surface)
                .foregroundColor(filter == key ? .white : HopperTheme.ink)
                .clipShape(Capsule())
        }.buttonStyle(.plain)
    }

    private func triggerDeepSearch() {
        searchTask?.cancel()
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else {
            deepSearch = nil
            return
        }
        let kindFilter = ["audiobook", "audio", "video"].contains(filter) ? filter : nil
        let shelfId = activeShelf?.id
        let safe = spoilerSafe
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            let result = await client.search(SearchQueryBody(
                query: q,
                spoilerSafe: safe,
                kind: kindFilter,
                shelfId: shelfId,
                limit: 20
            ))
            guard !Task.isCancelled else { return }
            deepSearch = result
        }
    }
}

struct MediaDetailView: View {
    let item: MediaItem
    @EnvironmentObject var client: HopperClient
    @EnvironmentObject var player: HopperPlayer
    @Environment(\.dismiss) var dismiss
    @State private var editing = false
    @State private var bookmarkDraft: BookmarkDraft?

    private var currentItem: MediaItem {
        client.mediaById[item.id] ?? item
    }
    private var itemBookmarks: [Bookmark] {
        (client.library.bookmarks ?? []).filter { $0.itemId == item.id }
    }

    var body: some View {
        let live = currentItem
        let done = live.progress?.completed == true
        NavigationStack {
            List {
                Section {
                    HStack(alignment: .top, spacing: 16) {
                        MediaArt(item: live, size: 88)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(live.title).font(.headline)
                            Text(live.creator.isEmpty ? live.kind : live.creator).font(.subheadline).foregroundColor(HopperTheme.muted)
                            let meta = [live.series, live.album, live.folder.isEmpty ? live.filename : live.folder]
                                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                            if !meta.isEmpty {
                                Text(meta).font(.caption).foregroundColor(HopperTheme.muted)
                            }
                            let dateSuffix = mediaShortDate(live.effectiveCreatedAt).map { " · \($0)" } ?? ""
                            Text("\(mediaDuration(live.duration)) · \(String(format: "%.1f MB", Double(live.bytes) / 1024 / 1024))\(dateSuffix)")
                                .font(.caption2).foregroundColor(HopperTheme.muted)
                            if let tags = live.tags, !tags.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 4) {
                                        ForEach(tags, id: \.self) { tag in
                                            Text("#\(tag)").font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(HopperTheme.surface).clipShape(Capsule())
                                        }
                                    }
                                }
                            }
                        }
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            Button("Play") { Task { await player.play(live) } }.buttonStyle(.borderedProminent)
                            Button("Play next") { player.playNext(live) }.buttonStyle(.bordered)
                            Button("Queue") { player.enqueue(live) }.buttonStyle(.bordered)
                            Button("Edit details") { editing = true }.buttonStyle(.bordered)
                            Button(done ? "Mark unplayed" : "Mark finished") {
                                Task { await client.setCompleted(live, completed: !done) }
                            }.buttonStyle(.bordered)
                            Button("Bookmark") {
                                bookmarkDraft = BookmarkDraft(item: live, position: live.progress?.position ?? 0, quote: "")
                            }.buttonStyle(.bordered)
                        }.padding(.vertical, 4)
                    }
                    if live.canKeep {
                        Button("Keep on this device") { Task { await client.keep(live) } }.disabled(client.working)
                    } else if live.isLocal {
                        Label("On this device", systemImage: "checkmark.circle.fill").font(.caption.weight(.semibold)).foregroundColor(HopperTheme.forest)
                    }
                }

                Section("Available from") {
                    ForEach(live.sources, id: \.deviceId) { source in
                        Label(source.name + (source.local ? " (this device)" : "") + (source.online ? "" : " · offline"),
                              systemImage: source.local ? "iphone" : "desktopcomputer")
                    }
                }

                if !itemBookmarks.isEmpty {
                    Section("Bookmarks") {
                        ForEach(itemBookmarks) { bm in
                            Button {
                                Task { await player.play(live, at: bm.position) }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Label(bm.note.isEmpty ? (bm.quote.isEmpty ? "Saved moment" : bm.quote) : bm.note, systemImage: "bookmark.fill")
                                            .font(.subheadline).lineLimit(2)
                                        Spacer()
                                        Text(mediaTime(bm.position)).font(.caption.monospacedDigit()).foregroundColor(HopperTheme.forest)
                                    }
                                    if !bm.quote.isEmpty && !bm.note.isEmpty {
                                        Text("“\(bm.quote)”").font(.caption.italic()).foregroundColor(HopperTheme.muted).lineLimit(2)
                                    }
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    Task { await client.deleteBookmark(bm.id) }
                                } label: { Label("Delete", systemImage: "trash") }
                            }
                        }
                    }
                }

                if !live.chapters.isEmpty {
                    Section("Chapters") {
                        ForEach(live.chapters.filter { $0.hidden != true }) { chapter in
                            Button {
                                Task { await player.play(live, at: chapter.start) }
                            } label: {
                                HStack {
                                    Text(chapter.title)
                                    Spacer()
                                    Text(mediaTime(chapter.start)).foregroundColor(HopperTheme.muted).monospacedDigit()
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("In your collection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .sheet(isPresented: $editing) { EditMetadataView(item: live) }
            .sheet(item: $bookmarkDraft) { AddBookmarkView(draft: $0) }
        }
    }
}
