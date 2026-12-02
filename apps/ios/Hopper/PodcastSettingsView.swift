import SwiftUI
import UIKit

struct PodcastSettingsView: View {
    let show: PodcastShow
    @EnvironmentObject var client: HopperClient
    @Environment(\.dismiss) var dismiss
    @State private var newestFirst = false
    @State private var showRate: Double = 0
    @State private var copiedFeed = false

    private let rates: [Double] = [0.75, 1, 1.15, 1.25, 1.4, 1.5, 1.75, 2, 2.25, 2.5]

    private var cleanedFeedURL: String? {
        guard show.owner.id == client.library.device.id,
              let hello = client.hello,
              let token = client.library.feedToken, !token.isEmpty else { return nil }
        let encodedShow = show.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? show.id
        let encodedToken = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token
        return "http://127.0.0.1:\(hello.port)/feeds/\(encodedShow).xml?grant=\(encodedToken)"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Listening") {
                    Picker("Episode order", selection: $newestFirst) {
                        Text("Oldest first").tag(false)
                        Text("Newest first").tag(true)
                    }
                    Picker("Default playback speed", selection: $showRate) {
                        Text("Use default speed").tag(0.0)
                        ForEach(rates, id: \.self) { rate in
                            Text("\(rate.formatted())×").tag(rate)
                        }
                    }
                }
                if let feedURL = cleanedFeedURL {
                    Section {
                        Text(feedURL).font(.caption.monospaced()).foregroundColor(HopperTheme.muted).textSelection(.enabled)
                        Button(copiedFeed ? "Copied private RSS URL" : "Copy private RSS URL") {
                            UIPasteboard.general.string = feedURL
                            copiedFeed = true
                        }
                    } header: {
                        Text("Private cleaned RSS feed")
                    } footer: {
                        Text("Use this private local feed URL in another podcast player on this device to stream your ad-cut episodes.")
                    }
                }
                Section {
                    Button("Save settings") {
                        Task {
                            do {
                                var prefs = client.library.prefs ?? PlaybackPrefs()
                                if showRate > 0 { prefs.showRates[show.id] = showRate }
                                else { prefs.showRates.removeValue(forKey: show.id) }
                                await client.savePrefs(prefs)
                                let _ = try await client.podcast(PodcastCommand(ownerId: show.owner.id, action: "settings", showId: show.id, newestFirst: newestFirst, cutOptions: show.cutOptions))
                                dismiss()
                            } catch { client.error = error.localizedDescription }
                        }
                    }.disabled(client.working)
                }
                Section {
                    Button("Unsubscribe", role: .destructive) {
                        Task {
                            do {
                                let _ = try await client.podcast(PodcastCommand(ownerId: show.owner.id, action: "unsubscribe", showId: show.id))
                                dismiss()
                            } catch { client.error = error.localizedDescription }
                        }
                    }
                } footer: {
                    Text("Downloaded originals and cleaned episodes stay in your library.")
                }
            }
            .navigationTitle("Show settings")
            .toolbar { Button("Done") { dismiss() } }
            .onAppear {
                newestFirst = show.newestFirst
                showRate = client.library.prefs?.showRates[show.id] ?? 0
            }
        }
    }
}

struct CutAdsView: View {
    let show: PodcastShow
    var episode: PodcastEpisode? = nil
    @EnvironmentObject var client: HopperClient
    @Environment(\.dismiss) var dismiss
    @State private var options = CutOptions()
    @State private var count = 1
    private var episodes: [PodcastEpisode] {
        if let episode { return [episode] }
        return client.podcasts.episodes(for: show).filter { episode in
            !client.library.items.contains { $0.id == episode.playableId && $0.progress?.completed == true }
        }
    }
    private var connected: Bool { client.podcasts.hosts.first { $0.id == show.owner.id }?.agentAvailable == true }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Keep show promos", isOn: $options.keepPromos)
                } footer: { Text("Show promos include trailers and announcements for other shows.") }
                Section("Edit style") {
                    Picker("Fade at cuts", selection: $options.fadeMs) { Text("Off — direct stitch").tag(0); Text("Short · 20 ms").tag(20); Text("Soft · 100 ms").tag(100); Text("Long · 250 ms").tag(250) }
                    Picker("When uncertain", selection: $options.minimumConfidence) { Text("Keep it").tag(0.9); Text("Keep more").tag(0.98); Text("Allow more cuts").tag(0.75) }
                }
                if let episode { Section("Episode to prepare") { Text(episode.title) } }
                else { Section("Episodes to prepare") {
                    Picker("Unplayed episodes", selection: $count) { Text("Next episode").tag(1); Text("Next 5").tag(5); Text("Next 10").tag(10); Text("All · up to 500").tag(500) }
                    Toggle("Also clean future episodes", isOn: $options.autoProcess)
                } }
                Section {
                    Text("Runs on \(show.owner.name). Original files are kept. Chapters, supported transcripts and listening position follow the edited timeline.").font(.footnote).foregroundColor(HopperTheme.muted)
                    if !connected { Text("The ad-cutting agent is not connected on this desktop yet. Jobs will wait until it is available.").font(.footnote).foregroundColor(.orange) }
                    Button {
                        Task {
                            do {
                                let command: PodcastCommand
                                if let episode { command = PodcastCommand(ownerId: show.owner.id, action: "cut_episode", episodeId: episode.id, options: options) }
                                else { command = PodcastCommand(ownerId: show.owner.id, action: "cut", showId: show.id, episodeIds: Array(episodes.prefix(count)).map(\.id), options: options) }
                                let _ = try await client.podcast(command); dismiss()
                            }
                            catch { client.error = error.localizedDescription }
                        }
                    } label: { if client.working { ProgressView() } else { Text(episode != nil ? "Send to cutting room" : "Send \(min(count, episodes.count)) to cutting room") } }.disabled(client.working || episodes.isEmpty)
                }
            }.navigationTitle("Cut ads").toolbar { Button("Cancel") { dismiss() } }.onAppear { options = show.cutOptions }
        }
    }
}
