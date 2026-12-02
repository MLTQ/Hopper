import SwiftUI

struct BookmarkDraft: Identifiable {
    let item: MediaItem
    let position: Double
    let quote: String
    var id: String { "\(item.id)-\(Int(position))-\(quote.prefix(16))" }
}

func inboxCount(for library: Library) -> Int {
    let itemsById = Dictionary(library.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var episodeIds = Set<String>()
    var count = 0
    for ep in library.podcasts?.episodes ?? [] {
        if let orig = ep.originalId { episodeIds.insert(orig) }
        if let clean = ep.cleanedId { episodeIds.insert(clean) }
        let media = ep.playableId.flatMap { itemsById[$0] }
        if media?.progress?.completed != true && media?.archived != true {
            count += 1
        }
    }
    for item in library.items {
        if !item.isHidden && !episodeIds.contains(item.id) && item.archived != true && item.progress?.completed != true {
            count += 1
        }
    }
    return count
}

struct InboxEntry: Identifiable {
    let id: String
    let sortAt: Int64
    let title: String
    let subtitle: String
    let duration: Double?
    let episode: PodcastEpisode?
    let show: PodcastShow?
    let item: MediaItem?
}

struct InboxSectionView: View {
    @EnvironmentObject var client: HopperClient
    @EnvironmentObject var player: HopperPlayer
    let query: String
    let onEdit: (MediaItem) -> Void
    @State private var preparingEpisodeId: String?

    private var entries: [InboxEntry] {
        let showsById = client.showsById
        let itemsById = client.mediaById
        var episodeMediaIds = Set<String>()
        var list: [InboxEntry] = []

        for ep in client.podcasts.episodes {
            if let orig = ep.originalId { episodeMediaIds.insert(orig) }
            if let clean = ep.cleanedId { episodeMediaIds.insert(clean) }
            let item = ep.playableId.flatMap { itemsById[$0] }
            if item?.progress?.completed == true || item?.archived == true { continue }
            guard let show = showsById[ep.showId] else { continue }
            list.append(InboxEntry(
                id: "ep-\(ep.id)",
                sortAt: ep.published,
                title: ep.title,
                subtitle: show.title,
                duration: item?.duration ?? ep.duration,
                episode: ep,
                show: show,
                item: item
            ))
        }

        for item in client.library.items {
            if item.isHidden || episodeMediaIds.contains(item.id) || item.archived == true || item.progress?.completed == true { continue }
            list.append(InboxEntry(
                id: "media-\(item.id)",
                sortAt: Int64(item.addedAt ?? 0),
                title: item.title,
                subtitle: item.subtitle,
                duration: item.duration,
                episode: nil,
                show: nil,
                item: item
            ))
        }

        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return Array(list.filter { entry in
            q.isEmpty || "\(entry.title) \(entry.subtitle)".localizedCaseInsensitiveContains(q)
        }.sorted { $0.sortAt > $1.sortAt }.prefix(80))
    }

    var body: some View {
        if entries.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle").font(.largeTitle).foregroundColor(HopperTheme.forest)
                Text("Inbox zero.").font(.system(size: 22, design: .serif))
                Text("Every new podcast episode and freshly added file is caught up.")
                    .font(.subheadline).foregroundColor(HopperTheme.muted).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity).padding(.vertical, 44).listRowBackground(HopperTheme.background).listRowSeparator(.hidden)
        } else {
            Section("Inbox · \(entries.count) unplayed") {
                ForEach(entries) { entry in
                    if let ep = entry.episode, let show = entry.show {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 12) {
                                if let item = entry.item {
                                    MediaArt(item: item, size: 46)
                                } else {
                                    PodcastCover(urls: client.coverURLs(for: ep), size: 46) {
                                        HopperTheme.surface.overlay(Image(systemName: "dot.radiowaves.left.and.right"))
                                    }
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(ep.cleanedId != nil ? "Cleaned" : entry.item != nil ? "Downloaded" : "New episode")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(ep.cleanedId != nil ? HopperTheme.forest.opacity(0.18) : HopperTheme.surface)
                                            .clipShape(Capsule())
                                        Text(entry.subtitle).font(.caption).foregroundColor(HopperTheme.muted).lineLimit(1)
                                        if let dur = entry.duration {
                                            Text("· \(mediaTime(dur))").font(.caption).foregroundColor(HopperTheme.muted)
                                        }
                                    }
                                    Text(entry.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                }
                            }
                            HStack(spacing: 10) {
                                Button(entry.item != nil ? "Play" : "Get & play") {
                                    playEpisode(ep, show: show, enqueue: false)
                                }.buttonStyle(.borderedProminent).controlSize(.small)
                                if let item = entry.item {
                                    Button("Next") { player.playNext(item) }.buttonStyle(.bordered).controlSize(.small)
                                    Button("Done") { Task { await client.setCompleted(item, completed: true) } }.buttonStyle(.bordered).controlSize(.small)
                                } else {
                                    Button("Queue") { playEpisode(ep, show: show, enqueue: true) }.buttonStyle(.bordered).controlSize(.small)
                                }
                                if preparingEpisodeId == ep.id { ProgressView().controlSize(.small) }
                            }.disabled(preparingEpisodeId != nil)
                        }.padding(.vertical, 6).listRowBackground(HopperTheme.background)
                    } else if let item = entry.item {
                        VStack(alignment: .leading, spacing: 8) {
                            Button { Task { await player.play(item) } } label: {
                                MediaRow(item: item)
                            }.buttonStyle(.plain)
                            HStack(spacing: 10) {
                                Button("Play") { Task { await player.play(item) } }.buttonStyle(.borderedProminent).controlSize(.small)
                                Button("Next") { player.playNext(item) }.buttonStyle(.bordered).controlSize(.small)
                                Button("Done") { Task { await client.setCompleted(item, completed: true) } }.buttonStyle(.bordered).controlSize(.small)
                                Button("Edit") { onEdit(item) }.buttonStyle(.bordered).controlSize(.small)
                            }
                        }.padding(.vertical, 4).listRowBackground(HopperTheme.background)
                    }
                }
            }
        }
    }

    private func playEpisode(_ episode: PodcastEpisode, show: PodcastShow, enqueue: Bool) {
        preparingEpisodeId = episode.id
        Task {
            defer { preparingEpisodeId = nil }
            do {
                var id = episode.playableId
                if id == nil {
                    id = try await client.podcast(PodcastCommand(ownerId: show.owner.id, action: "download", episodeId: episode.id)).mediaId
                }
                await client.refresh()
                guard let item = client.library.items.first(where: { $0.id == id }) else {
                    throw NSError(domain: "Hopper", code: 1, userInfo: [NSLocalizedDescriptionKey: "The episode is being shared by its desktop. Refresh and try again."])
                }
                if enqueue { player.enqueue(item) } else { await player.play(item) }
            } catch { client.error = error.localizedDescription }
        }
    }
}

struct BookmarksSectionView: View {
    @EnvironmentObject var client: HopperClient
    @EnvironmentObject var player: HopperPlayer
    let query: String

    private var bookmarks: [Bookmark] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (client.library.bookmarks ?? []).filter { bm in
            guard !q.isEmpty else { return true }
            let item = client.mediaById[bm.itemId]
            return "\(bm.note) \(bm.quote) \(item?.title ?? "") \(item?.creator ?? "")".localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        if bookmarks.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "bookmark").font(.largeTitle).foregroundColor(HopperTheme.muted)
                Text("No bookmarks yet.").font(.system(size: 22, design: .serif))
                Text("Tap the bookmark icon in the player while listening to save a timestamp with a note or transcript quote.")
                    .font(.subheadline).foregroundColor(HopperTheme.muted).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity).padding(.vertical, 44).listRowBackground(HopperTheme.background).listRowSeparator(.hidden)
        } else {
            Section("Bookmarks · \(bookmarks.count) saved") {
                ForEach(bookmarks) { bm in
                    let item = client.mediaById[bm.itemId]
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            if let item { MediaArt(item: item, size: 42) }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item?.title ?? "Audio item").font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text("\(item?.subtitle ?? "") · Saved at \(mediaTime(bm.position))")
                                    .font(.caption).foregroundColor(HopperTheme.muted).lineLimit(1)
                            }
                            Spacer()
                            if let item {
                                Button {
                                    Task { await player.play(item, at: bm.position) }
                                } label: {
                                    Label(mediaTime(bm.position), systemImage: "play.fill").font(.caption.monospacedDigit())
                                }.buttonStyle(.bordered).controlSize(.small)
                            }
                        }
                        if !bm.quote.isEmpty {
                            Text("“\(bm.quote)”")
                                .font(.caption.italic())
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(HopperTheme.surface)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        if !bm.note.isEmpty {
                            Text(bm.note).font(.subheadline)
                        }
                    }
                    .padding(.vertical, 6)
                    .listRowBackground(HopperTheme.background)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            Task { await client.deleteBookmark(bm.id) }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }
}

struct SeriesGroup: Identifiable {
    let name: String
    let members: [MediaItem]
    var id: String { name }
}

struct SeriesGroupsSectionView: View {
    @EnvironmentObject var player: HopperPlayer
    let items: [MediaItem]

    private var groups: [SeriesGroup] {
        var map: [String: [MediaItem]] = [:]
        for item in items {
            let key: String
            if let s = item.series, !s.isEmpty { key = s }
            else if !item.album.isEmpty { key = item.album }
            else if !item.folder.isEmpty { key = item.folder }
            else { key = item.title }
            map[key, default: []].append(item)
        }
        return map.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .compactMap { name in map[name].map { SeriesGroup(name: name, members: $0) } }
    }

    var body: some View {
        Section("Series & groups · \(groups.count)") {
            ForEach(groups) { group in
                if let first = group.members.first {
                    let totalDur = group.members.reduce(0.0) { $0 + ($1.duration ?? 0) }
                    let listened = group.members.reduce(0.0) { sum, m in
                        if m.progress?.completed == true { return sum + (m.duration ?? 0) }
                        return sum + (m.progress?.position ?? 0)
                    }
                    let doneCount = group.members.filter { $0.progress?.completed == true }.count
                    let resume = group.members.first { $0.progress?.completed != true } ?? first
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            MediaArt(item: first, size: 54)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(group.name).font(.headline).lineLimit(2)
                                Text("\(first.creator.isEmpty ? first.kind : first.creator) · \(group.members.count) part\(group.members.count == 1 ? "" : "s") · \(mediaDuration(totalDur))")
                                    .font(.caption).foregroundColor(HopperTheme.muted)
                                HStack(spacing: 8) {
                                    ProgressView(value: min(max(listened / max(totalDur, 1), 0), 1))
                                        .tint(HopperTheme.forest).frame(maxWidth: 120)
                                    Text("\(doneCount)/\(group.members.count) done").font(.caption2).foregroundColor(HopperTheme.muted)
                                }
                            }
                            Spacer()
                            Button(listened > 0 && doneCount < group.members.count ? "Continue" : "Play all") {
                                player.playAll(group.members, startingAt: resume)
                            }.buttonStyle(.borderedProminent).controlSize(.small)
                        }
                        if group.members.count > 1 {
                            DisclosureGroup("Show \(group.members.count) tracks") {
                                ForEach(Array(group.members.enumerated()), id: \.element.id) { idx, member in
                                    Button {
                                        player.playAll(group.members, startingAt: member)
                                    } label: {
                                        HStack {
                                            Text("\(idx + 1). \(member.title)").font(.subheadline).lineLimit(1)
                                            Spacer()
                                            Text(member.progress?.completed == true ? "✓" : mediaTime(member.duration ?? 0))
                                                .font(.caption.monospacedDigit()).foregroundColor(HopperTheme.muted)
                                        }.padding(.vertical, 4)
                                    }.buttonStyle(.plain)
                                }
                            }.font(.caption).foregroundColor(HopperTheme.muted)
                        }
                    }.padding(.vertical, 6).listRowBackground(HopperTheme.background)
                }
            }
        }
    }
}

struct DeepSearchSectionView: View {
    @EnvironmentObject var client: HopperClient
    @EnvironmentObject var player: HopperPlayer
    let response: SearchResponse
    let spoilerSafe: Bool

    private var deepHits: [SearchHit] {
        Array(response.hits.filter { $0.sourceType != "media" }.prefix(15))
    }

    var body: some View {
        if !deepHits.isEmpty || response.spoilerFiltered > 0 {
            Section {
                if response.spoilerFiltered > 0 {
                    HStack(spacing: 6) {
                        Image(systemName: "shield.lefthalf.filled")
                        Text("\(response.spoilerFiltered) later match\(response.spoilerFiltered == 1 ? "" : "es") hidden by spoiler guard")
                    }.font(.caption.weight(.semibold)).foregroundColor(HopperTheme.forest)
                        .listRowBackground(HopperTheme.surface)
                }
                if deepHits.isEmpty && spoilerSafe {
                    Text("All deep matches occurred ahead of your current playback position.")
                        .font(.caption).foregroundColor(HopperTheme.muted)
                        .listRowBackground(HopperTheme.background)
                }
                ForEach(deepHits) { hit in
                    Button {
                        if let item = client.mediaById[hit.itemId] {
                            Task { await player.play(item, at: hit.timestamp) }
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Text(hit.badgeLabel)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(HopperTheme.surface)
                                .clipShape(Capsule())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(hit.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(hit.snippet).font(.caption).foregroundColor(HopperTheme.muted).lineLimit(2)
                            }
                            Spacer()
                            Text(hit.timestamp > 0 ? mediaTime(hit.timestamp) : "Open")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundColor(HopperTheme.forest)
                        }.padding(.vertical, 3)
                    }.buttonStyle(.plain).listRowBackground(HopperTheme.background)
                }
            } header: {
                Text("Deep matches · Transcripts, chapters & bookmarks")
            }
        }
    }
}

struct EditMetadataView: View {
    let item: MediaItem
    @EnvironmentObject var client: HopperClient
    @Environment(\.dismiss) var dismiss
    @State private var title = ""
    @State private var creator = ""
    @State private var kind = "audio"
    @State private var series = ""
    @State private var album = ""
    @State private var tagsText = ""
    @State private var archived = false
    @State private var selectedShelves: Set<String> = []
    @State private var initialShelves: Set<String> = []
    @State private var saving = false

    private var completed: Bool { item.progress?.completed == true }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $title)
                    TextField("Creator / Author", text: $creator)
                    Picker("Media kind", selection: $kind) {
                        Text("Audiobook").tag("audiobook")
                        Text("Audio").tag("audio")
                        Text("Podcast").tag("podcast")
                        Text("Video").tag("video")
                    }
                    TextField("Series / Book group", text: $series)
                    TextField("Album", text: $album)
                    TextField("Tags (comma-separated)", text: $tagsText)
                } header: {
                    Text("Details")
                } footer: {
                    Text("Changes stay in Hopper. Your original file on disk is never modified.")
                }

                if let shelves = client.library.shelves, !shelves.isEmpty {
                    Section("Shelves") {
                        ForEach(shelves) { shelf in
                            Toggle(shelf.name, isOn: Binding(
                                get: { selectedShelves.contains(shelf.id) },
                                set: { isOn in
                                    if isOn { selectedShelves.insert(shelf.id) }
                                    else { selectedShelves.remove(shelf.id) }
                                }
                            ))
                        }
                    }
                }

                Section {
                    Toggle("Archived", isOn: $archived)
                } footer: {
                    Text("Hide from main hopper views without deleting the file.")
                }

                Section {
                    Button(completed ? "Mark unplayed" : "Mark finished") {
                        Task {
                            await client.setCompleted(item, completed: !completed)
                            dismiss()
                        }
                    }
                    if item.hasOverride == true {
                        Button("Reset metadata edits", role: .destructive) {
                            Task {
                                do {
                                    try await client.clearOverride(item.id)
                                    dismiss()
                                } catch { client.error = error.localizedDescription }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Edit details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(saving || title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                title = item.title
                creator = item.creator
                kind = item.kind
                series = item.series ?? ""
                album = item.album
                tagsText = (item.tags ?? []).joined(separator: ", ")
                archived = item.archived == true
                let memberIds = Set((client.library.shelves ?? []).filter { $0.itemIds.contains(item.id) }.map(\.id))
                selectedShelves = memberIds
                initialShelves = memberIds
            }
        }
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            do {
                let tags = tagsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                try await client.saveOverride(item.id, MediaOverrideBody(
                    title: title.trimmingCharacters(in: .whitespaces),
                    creator: creator.trimmingCharacters(in: .whitespaces),
                    album: album.trimmingCharacters(in: .whitespaces),
                    series: series.trimmingCharacters(in: .whitespaces),
                    kind: kind,
                    tags: tags,
                    archived: archived
                ))
                for shelf in client.library.shelves ?? [] {
                    let had = initialShelves.contains(shelf.id)
                    let wants = selectedShelves.contains(shelf.id)
                    if wants && !had {
                        try await client.setShelfItem(shelfId: shelf.id, itemId: item.id, member: true)
                    } else if !wants && had {
                        try await client.setShelfItem(shelfId: shelf.id, itemId: item.id, member: false)
                    }
                }
                await client.refresh()
                dismiss()
            } catch { client.error = error.localizedDescription }
        }
    }
}

struct ShelfEditorView: View {
    var existing: Shelf?
    var onDeleted: (() -> Void)? = nil
    @EnvironmentObject var client: HopperClient
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var description = ""
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Shelf name (e.g. Weekend walks)", text: $name)
                    TextField("Description (optional)", text: $description)
                } footer: {
                    Text("Group tracks, episodes, or audiobooks into a custom shelf that syncs across your paired devices.")
                }
                if let existing {
                    Section {
                        Button("Delete shelf", role: .destructive) {
                            Task {
                                do {
                                    try await client.deleteShelf(existing.id)
                                    onDeleted?()
                                    dismiss()
                                } catch { client.error = error.localizedDescription }
                            }
                        }
                    } footer: {
                        Text("Media files in your library are not affected.")
                    }
                }
            }
            .navigationTitle(existing == nil ? "New shelf" : "Edit shelf")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(existing == nil ? "Create" : "Save") {
                        saving = true
                        Task {
                            defer { saving = false }
                            do {
                                _ = try await client.saveShelf(ShelfBody(
                                    id: existing?.id,
                                    name: name.trimmingCharacters(in: .whitespaces),
                                    description: description.trimmingCharacters(in: .whitespaces),
                                    itemIds: existing?.itemIds ?? []
                                ))
                                dismiss()
                            } catch { client.error = error.localizedDescription }
                        }
                    }.disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                name = existing?.name ?? ""
                description = existing?.description ?? ""
            }
        }
    }
}

struct AddBookmarkView: View {
    let draft: BookmarkDraft
    @EnvironmentObject var client: HopperClient
    @Environment(\.dismiss) var dismiss
    @State private var note = ""
    @State private var quote = ""
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text(draft.item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Spacer()
                        Text(mediaTime(draft.position)).font(.subheadline.monospacedDigit()).foregroundColor(HopperTheme.forest)
                    }
                }
                Section("Note") {
                    TextField("Why did this moment stand out?", text: $note, axis: .vertical).lineLimit(3...6)
                }
                Section("Transcript quote (optional)") {
                    TextField("Short quote or topic", text: $quote, axis: .vertical).lineLimit(2...4)
                }
            }
            .navigationTitle("Add bookmark")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        Task {
                            defer { saving = false }
                            do {
                                _ = try await client.addBookmark(BookmarkBody(
                                    itemId: draft.item.id,
                                    position: draft.position,
                                    note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                                    quote: quote.trimmingCharacters(in: .whitespacesAndNewlines)
                                ))
                                dismiss()
                            } catch { client.error = error.localizedDescription }
                        }
                    }.disabled(saving)
                }
            }
            .onAppear { quote = draft.quote }
        }
    }
}

struct FillTimeView: View {
    @EnvironmentObject var client: HopperClient
    @EnvironmentObject var player: HopperPlayer
    @Environment(\.dismiss) var dismiss
    @State private var minutes = 30
    @State private var kind = ""
    @State private var shelfId = ""
    @State private var unplayedOnly = true
    @State private var building = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach([15, 25, 40, 60, 90], id: \.self) { preset in
                                Button("\(preset) min") { minutes = preset }
                                    .buttonStyle(.bordered)
                                    .tint(minutes == preset ? HopperTheme.forest : HopperTheme.muted)
                            }
                        }.padding(.vertical, 4)
                    }
                    Stepper("Window: \(minutes) min", value: $minutes, in: 5...720, step: 5)
                } header: {
                    Text("Listening window")
                } footer: {
                    Text("Tell Hopper how long you have. It will pack an Up Next queue from your collection to fit the window.")
                }

                Section("Scope") {
                    Picker("Focus on", selection: $kind) {
                        Text("Anything in library").tag("")
                        Text("Podcasts").tag("podcast")
                        Text("Audiobooks").tag("audiobook")
                        Text("Audio").tag("audio")
                    }
                    Picker("From shelf", selection: $shelfId) {
                        Text("All shelves").tag("")
                        ForEach(client.library.shelves ?? []) { shelf in
                            Text(shelf.name).tag(shelf.id)
                        }
                    }
                    Toggle("Unplayed & in-progress only", isOn: $unplayedOnly)
                }

                Section {
                    Button {
                        building = true
                        Task {
                            defer { building = false }
                            do {
                                let res = try await client.fillQueue(FillQueueBody(
                                    minutes: minutes,
                                    kind: kind.isEmpty ? nil : kind,
                                    shelfId: shelfId.isEmpty ? nil : shelfId,
                                    unplayedOnly: unplayedOnly,
                                    includePodcasts: true
                                ))
                                let items = res.itemIds.compactMap { client.mediaById[$0] }
                                guard !items.isEmpty else {
                                    client.error = "No matching playable items found for that window."
                                    return
                                }
                                player.playAll(items, startingAt: items.first)
                                dismiss()
                            } catch { client.error = error.localizedDescription }
                        }
                    } label: {
                        if building { ProgressView() } else { Text("Build queue & play") }
                    }.disabled(building)
                }
            }
            .navigationTitle("Fill my time")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }
    }
}

struct TranscriptSheetView: View {
    @EnvironmentObject var player: HopperPlayer
    @Environment(\.dismiss) var dismiss
    let onBookmarkCue: (TranscriptCue) -> Void
    @State private var filter = ""

    private var visibleCues: [TranscriptCue] {
        let q = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return player.transcriptCues }
        return player.transcriptCues.filter { $0.text.localizedCaseInsensitiveContains(q) }
    }

    private var activeId: String? {
        player.currentCue()?.id
    }

    var body: some View {
        NavigationStack {
            Group {
                if player.transcriptCues.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "text.quote").font(.largeTitle).foregroundColor(HopperTheme.muted)
                        Text("No synced transcript").font(.system(size: 22, design: .serif))
                        Text("No timestamped transcript is available for this item yet.")
                            .font(.subheadline).foregroundColor(HopperTheme.muted).multilineTextAlignment(.center)
                    }.padding(32)
                } else {
                    ScrollViewReader { proxy in
                        List(visibleCues) { cue in
                            let isActive = cue.id == activeId
                            HStack(alignment: .top, spacing: 10) {
                                Button {
                                    player.seek(cue.start)
                                } label: {
                                    HStack(alignment: .top, spacing: 10) {
                                        Text(mediaTime(cue.start))
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                            .foregroundColor(HopperTheme.forest)
                                            .frame(width: 46, alignment: .leading)
                                        Text(cue.text)
                                            .font(.subheadline.weight(isActive ? .semibold : .regular))
                                            .foregroundColor(HopperTheme.ink)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }.buttonStyle(.plain)
                                Button {
                                    dismiss()
                                    onBookmarkCue(cue)
                                } label: {
                                    Image(systemName: "bookmark").font(.caption).foregroundColor(HopperTheme.muted).padding(6)
                                }.buttonStyle(.borderless).accessibilityLabel("Bookmark quote")
                            }
                            .padding(.vertical, 4)
                            .listRowBackground(isActive ? HopperTheme.surface : HopperTheme.background)
                            .id(cue.id)
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .onChange(of: activeId) { newId in
                            guard filter.isEmpty, let newId else { return }
                            withAnimation { proxy.scrollTo(newId, anchor: .center) }
                        }
                    }
                }
            }
            .hopperScene()
            .searchable(text: $filter, prompt: "Filter transcript lines…")
            .navigationTitle("Transcript")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

struct EditDeskView: View {
    let jobId: String
    @EnvironmentObject var client: HopperClient
    @EnvironmentObject var player: HopperPlayer
    @Environment(\.dismiss) var dismiss
    @State private var analysis: JobAnalysisView?
    @State private var loading = true
    @State private var rerendering = false
    @State private var activeCuts: Set<Int> = []
    @State private var fadeMs = 20
    @State private var keepPromos = true

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    VStack(spacing: 12) { ProgressView(); Text("Loading Edit desk…").font(.subheadline).foregroundColor(HopperTheme.muted) }
                } else if let view = analysis {
                    let total = max(view.sourceDuration, 1)
                    let cleanDuration = max(0, total - view.removedSeconds)
                    Form {
                        Section {
                            Text("\(view.showTitle) · Original \(mediaTime(total)) → Cleaned \(mediaTime(cleanDuration))")
                                .font(.subheadline).foregroundColor(HopperTheme.muted)
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 6).fill(Color(red: 0.42, green: 0.56, blue: 0.38))
                                    ForEach(view.segments) { seg in
                                        let left = CGFloat(seg.start / total) * geo.size.width
                                        let width = max(3, CGFloat((seg.end - seg.start) / total) * geo.size.width)
                                        let isCut = activeCuts.contains(seg.index)
                                        Rectangle()
                                            .fill(isCut ? Color(red: 0.79, green: 0.41, blue: 0.27) : seg.excluded ? Color(red: 0.83, green: 0.65, blue: 0.33) : Color.white.opacity(0.25))
                                            .frame(width: width)
                                            .offset(x: left)
                                    }
                                }.clipShape(RoundedRectangle(cornerRadius: 6))
                            }.frame(height: 24)
                            HStack(spacing: 14) {
                                Label("Kept (\(mediaTime(cleanDuration)))", systemImage: "circle.fill").foregroundColor(Color(red: 0.42, green: 0.56, blue: 0.38))
                                Label("Cut (\(mediaTime(view.removedSeconds)))", systemImage: "circle.fill").foregroundColor(Color(red: 0.79, green: 0.41, blue: 0.27))
                            }.font(.caption2)
                        } header: {
                            Text("Timeline")
                        } footer: {
                            Text("Uncheck any cut to restore it and re-render locally without calling your audio agent again.")
                        }

                        Section("Detected segments (\(view.segments.count))") {
                            if view.segments.isEmpty {
                                Text("No candidate ad segments were reported by the agent.").font(.caption).foregroundColor(HopperTheme.muted)
                            }
                            ForEach(view.segments) { seg in
                                VStack(alignment: .leading, spacing: 6) {
                                    Toggle(isOn: Binding(
                                        get: { activeCuts.contains(seg.index) },
                                        set: { on in
                                            if on { activeCuts.insert(seg.index) }
                                            else { activeCuts.remove(seg.index) }
                                        }
                                    )) {
                                        HStack(spacing: 6) {
                                            Text(seg.kind.uppercased())
                                                .font(.caption2.weight(.bold))
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(HopperTheme.surface).clipShape(Capsule())
                                            Text("\(mediaTime(seg.start)) – \(mediaTime(seg.end))").font(.subheadline.weight(.semibold).monospacedDigit())
                                            Text("· \(Int((seg.confidence * 100).rounded()))%").font(.caption).foregroundColor(HopperTheme.muted)
                                        }
                                    }.disabled(!seg.wouldCut && !seg.excluded)
                                    Text(seg.reason.isEmpty ? "No note provided by agent" : seg.reason)
                                        .font(.caption).foregroundColor(HopperTheme.muted)
                                    if let origId = view.originalId, let origItem = client.mediaById[origId] {
                                        Button {
                                            Task { await player.play(origItem, at: max(0, seg.start - 3)) }
                                        } label: {
                                            Label("Preview original at \(mediaTime(max(0, seg.start - 3)))", systemImage: "play.circle")
                                                .font(.caption)
                                        }.buttonStyle(.borderless)
                                    }
                                }.padding(.vertical, 4)
                            }
                        }

                        Section("Stitch options") {
                            Picker("Crossfade at cuts", selection: $fadeMs) {
                                Text("Off — direct stitch").tag(0)
                                Text("Short · 20 ms").tag(20)
                                Text("Soft · 100 ms").tag(100)
                                Text("Long · 250 ms").tag(250)
                            }
                            Toggle("Keep show promos", isOn: $keepPromos)
                        }

                        Section {
                            Button {
                                applyRerender(view)
                            } label: {
                                if rerendering { ProgressView() } else { Text("Apply & re-render locally") }
                            }.disabled(rerendering)
                            if let outId = view.outputId, let cleanItem = client.mediaById[outId] {
                                Button("Play cleaned episode") {
                                    Task {
                                        await player.play(cleanItem)
                                        dismiss()
                                    }
                                }
                            }
                        }
                    }
                } else {
                    Text("Job analysis is only stored on the show’s owning desktop.").foregroundColor(HopperTheme.muted).padding()
                }
            }
            .navigationTitle(analysis?.episodeTitle ?? "Edit desk")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .task { await loadAnalysis() }
        }
    }

    private func loadAnalysis() async {
        loading = true
        defer { loading = false }
        do {
            let loaded = try await client.jobAnalysis(jobId)
            analysis = loaded
            activeCuts = Set(loaded.segments.filter(\.activeCut).map(\.index))
            fadeMs = loaded.options.fadeMs
            keepPromos = loaded.options.keepPromos
        } catch {
            client.error = error.localizedDescription
        }
    }

    private func applyRerender(_ view: JobAnalysisView) {
        rerendering = true
        Task {
            defer { rerendering = false }
            do {
                let excluded = view.segments.filter { $0.wouldCut && !activeCuts.contains($0.index) }.map(\.index)
                let updated = try await client.rerenderJob(jobId, RerenderBody(
                    excludedSegments: excluded,
                    fadeMs: fadeMs,
                    keepPromos: keepPromos
                ))
                analysis = updated
                activeCuts = Set(updated.segments.filter(\.activeCut).map(\.index))
            } catch {
                client.error = error.localizedDescription
            }
        }
    }
}
