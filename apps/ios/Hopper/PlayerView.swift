import SwiftUI
import AVKit

struct QueueView: View {
    @EnvironmentObject var player: HopperPlayer
    @EnvironmentObject var client: HopperClient
    @State private var fillingTime = false

    private var remainingSeconds: Double {
        player.queuedItems.reduce(0.0) { sum, item in
            guard let dur = item.duration, dur > 0 else { return sum }
            let pos = (item.progress?.completed == false) ? (item.progress?.position ?? 0) : 0
            return sum + max(0, dur - pos)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if player.queuedItems.isEmpty {
                    VStack(spacing: 15) {
                        Image(systemName: "text.line.first.and.arrowtriangle.forward").font(.largeTitle)
                        Text("A little room for more.").font(.system(size: 24, design: .serif))
                        Text("Add a few things from your library or auto-pack a queue for your walk.")
                            .font(.subheadline).multilineTextAlignment(.center)
                        Button {
                            fillingTime = true
                        } label: {
                            Label("Fill my time", systemImage: "clock")
                        }.buttonStyle(.borderedProminent)
                    }.foregroundColor(HopperTheme.muted).frame(maxWidth: .infinity).padding(.vertical, 70).listRowBackground(HopperTheme.background).listRowSeparator(.hidden)
                } else {
                    Section {
                        HStack {
                            Text("\(player.queuedItems.count) item\(player.queuedItems.count == 1 ? "" : "s") · \(mediaDuration(remainingSeconds)) remaining")
                                .font(.caption).foregroundColor(HopperTheme.muted)
                            Spacer()
                            Button("Clear") { player.clearQueue() }.font(.caption.weight(.semibold)).foregroundColor(.orange)
                        }.listRowBackground(HopperTheme.background)
                    }
                    ForEach(player.queuedItems) { item in
                        Button {
                            Task { await player.play(item) }
                        } label: {
                            HStack {
                                if item.id == player.currentId {
                                    Image(systemName: "waveform").foregroundColor(HopperTheme.forest)
                                }
                                MediaRow(item: item)
                            }
                        }.buttonStyle(.plain).listRowBackground(HopperTheme.background)
                    }
                    .onDelete { player.remove(at: $0) }
                    .onMove { player.move(from: $0, to: $1) }
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).hopperScene()
            .navigationTitle("Up next")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        fillingTime = true
                    } label: {
                        Label("Fill time", systemImage: "clock")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) { EditButton() }
            }
            .sheet(isPresented: $fillingTime) { FillTimeView() }
        }
    }
}

struct MiniPlayer: View {
    @EnvironmentObject var player: HopperPlayer
    let open: () -> Void
    var body: some View {
        if let item = player.current {
            HStack(spacing: 12) {
                Button(action: open) { HStack(spacing: 12) { PlayingCover(item: item, size: 40); VStack(alignment: .leading, spacing: 4) { Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1); Text(player.loading ? (player.downloadStatus ?? "Connecting…") : item.subtitle).font(.caption).foregroundColor(HopperTheme.muted).lineLimit(1) }; Spacer() } }.buttonStyle(.plain)
                Button { player.toggle() } label: { Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.title3).frame(width: 40, height: 40) }.accessibilityLabel(player.playing ? "Pause" : "Play")
                Button { player.next() } label: { Image(systemName: "forward.end.fill").frame(width: 30, height: 40) }.accessibilityLabel("Next item")
            }.padding(.horizontal, 17).padding(.vertical, 9).hopperGlass()
        }
    }
}

struct PlayerView: View {
    @EnvironmentObject var player: HopperPlayer
    @EnvironmentObject var client: HopperClient
    @Environment(\.dismiss) var dismiss
    @State private var scrubbing = false
    @State private var scrubPosition = 0.0
    @State private var showingTranscript = false
    @State private var bookmarkDraft: BookmarkDraft?
    @State private var editingItem: MediaItem?

    private let speeds: [Float] = [0.75, 1, 1.15, 1.25, 1.4, 1.5, 1.75, 2, 2.25, 2.5]

    var body: some View {
        NavigationStack {
            ScrollView {
                if let item = player.current {
                    let chapter = player.currentChapter()
                    let subtitleText = [chapter?.title, item.subtitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                    let itemBookmarks = (client.library.bookmarks ?? []).filter { $0.itemId == item.id }
                    VStack(spacing: 24) {
                        Text(player.playing ? "IN YOUR OWN WORLD" : "PAUSED").font(.system(size: 10, weight: .semibold)).tracking(2).foregroundColor(HopperTheme.muted).padding(.top, 16)
                        if item.kind == "video" { VideoPlayer(player: player.engine).frame(height: 230) }
                        else { PlayingCover(item: item, size: 250).shadow(color: .black.opacity(0.08), radius: 20, y: 10) }
                        VStack(spacing: 8) {
                            Text(item.title).font(.system(size: 26, weight: .regular, design: .serif)).multilineTextAlignment(.center)
                            Text(subtitleText).font(.subheadline).foregroundColor(HopperTheme.muted).multilineTextAlignment(.center)
                        }
                        VStack(spacing: 8) {
                            Slider(value: Binding(get: { scrubbing ? scrubPosition : min(player.position, max(player.duration, 1)) }, set: { scrubPosition = $0 }), in: 0...max(player.duration, 1)) { editing in scrubbing = editing; if !editing { player.seek(scrubPosition) } }
                            HStack { Text(mediaTime(player.position)); Spacer(); Text(mediaTime(player.duration)) }.font(.caption.monospacedDigit()).foregroundColor(HopperTheme.muted)
                        }
                        HStack(spacing: 30) {
                            Button { player.next(-1) } label: { Image(systemName: "backward.end.fill").font(.title3) }.accessibilityLabel("Previous item")
                            Button { player.skip(-15) } label: { Image(systemName: "gobackward.15").font(.title) }.accessibilityLabel("Back 15 seconds")
                            Button { player.toggle() } label: { Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.title).frame(width: 68, height: 68).foregroundColor(.white).background(HopperTheme.accent).clipShape(Circle()) }.accessibilityLabel(player.playing ? "Pause" : "Play")
                            Button { player.skip(30) } label: { Image(systemName: "goforward.30").font(.title) }.accessibilityLabel("Forward 30 seconds")
                            Button { player.next() } label: { Image(systemName: "forward.end.fill").font(.title3) }.accessibilityLabel("Next item")
                        }
                        HStack(spacing: 10) {
                            Menu {
                                ForEach(speeds, id: \.self) { speed in
                                    Button("\(speed.formatted())×") { player.rememberRate(speed) }
                                }
                            } label: {
                                Text("\(player.rate.formatted())×").font(.subheadline.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 8).hopperGlass(radius: 8)
                            }.accessibilityLabel("Playback speed")

                            Menu {
                                Button("Off") { player.setSleepTimer("off") }
                                Button("15 minutes") { player.setSleepTimer("15") }
                                Button("30 minutes") { player.setSleepTimer("30") }
                                Button("45 minutes") { player.setSleepTimer("45") }
                                Button("60 minutes") { player.setSleepTimer("60") }
                                Button("End of current chapter") { player.setSleepTimer("chapter") }
                                Button("End of current item") { player.setSleepTimer("track") }
                            } label: {
                                Text(player.sleepLabel).font(.subheadline.weight(.semibold).monospacedDigit()).padding(.horizontal, 12).padding(.vertical, 8).hopperGlass(radius: 8)
                            }.accessibilityLabel("Sleep timer")

                            Button {
                                let cue = player.currentCue(at: player.position)
                                bookmarkDraft = BookmarkDraft(item: item, position: player.position, quote: cue?.text ?? "")
                            } label: {
                                Label("Bookmark", systemImage: "bookmark").labelStyle(.iconOnly).font(.subheadline.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 8).hopperGlass(radius: 8)
                            }.accessibilityLabel("Add bookmark")

                            Button {
                                showingTranscript = true
                            } label: {
                                Label("Transcript", systemImage: "text.quote").labelStyle(.iconOnly).font(.subheadline.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 8).hopperGlass(radius: 8)
                            }.accessibilityLabel("Synced transcript")

                            Spacer()
                            Text(player.downloadStatus ?? (item.automaticDownload == true ? "Saved 30d" : item.isLocal ? "On device" : "Streaming"))
                                .font(.system(size: 9)).tracking(1).foregroundColor(HopperTheme.muted).lineLimit(1)
                        }

                        if !itemBookmarks.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("BOOKMARKS").font(.caption).tracking(2).foregroundColor(HopperTheme.muted)
                                ForEach(itemBookmarks) { bm in
                                    Button {
                                        player.seek(bm.position)
                                    } label: {
                                        HStack {
                                            Text("☆ \(bm.note.isEmpty ? (bm.quote.isEmpty ? "Saved moment" : bm.quote) : bm.note)")
                                                .lineLimit(1)
                                            Spacer()
                                            Text(mediaTime(bm.position)).font(.caption.monospacedDigit())
                                        }.padding(.vertical, 6)
                                    }
                                    Divider()
                                }
                            }
                        }

                        if player.playbackChapters.contains(where: { $0.hidden != true }) {
                            VStack(alignment: .leading, spacing: 14) {
                                Text("CHAPTERS").font(.caption).tracking(2).foregroundColor(HopperTheme.muted)
                                ForEach(player.playbackChapters.filter { $0.hidden != true }) { chapter in
                                    Button { player.seek(chapter.start) } label: {
                                        HStack {
                                            Text(chapter.title)
                                            Spacer()
                                            Text(mediaTime(chapter.start)).font(.caption.monospacedDigit())
                                        }.padding(.vertical, 9)
                                    }
                                    Divider()
                                }
                            }
                        }
                    }.padding(.horizontal, 26).padding(.bottom, 40)
                }
            }
            .hopperScene()
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "chevron.down") }.accessibilityLabel("Close player")
                }
                ToolbarItem(placement: .principal) {
                    Text("hopper.").font(.system(size: 21, weight: .semibold, design: .serif))
                }
                if let item = player.current {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button { editingItem = item } label: { Image(systemName: "pencil") }.accessibilityLabel("Edit details")
                    }
                }
            }
            .sheet(isPresented: $showingTranscript) {
                TranscriptSheetView { cue in
                    if let item = player.current {
                        bookmarkDraft = BookmarkDraft(item: item, position: cue.start, quote: cue.text)
                    }
                }
            }
            .sheet(item: $bookmarkDraft) { AddBookmarkView(draft: $0) }
            .sheet(item: $editingItem) { EditMetadataView(item: $0) }
        }
    }
}

private struct PlayingCover: View {
    @EnvironmentObject var player: HopperPlayer
    let item: MediaItem
    let size: CGFloat
    var body: some View {
        if let image = player.playbackCover {
            Image(uiImage: image).resizable().scaledToFill().frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size / 10)).accessibilityHidden(true)
        } else { MediaArt(item: item, size: size) }
    }
}
