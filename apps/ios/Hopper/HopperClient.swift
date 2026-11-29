import Foundation
import UIKit

@MainActor
final class HopperClient: ObservableObject {
    let artwork = PodcastArtworkStore()
    private(set) var episodesByMedia: [String: PodcastEpisode] = [:]
    private(set) var showsById: [String: PodcastShow] = [:]
    private(set) var mediaById: [String: MediaItem] = [:]
    @Published var library = Library.empty {
        didSet {
            mediaById = Dictionary(library.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            showsById = Dictionary(podcasts.shows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            episodesByMedia.removeAll(keepingCapacity: true)
            for episode in podcasts.episodes {
                if let id = episode.originalId { episodesByMedia[id] = episode }
                if let id = episode.cleanedId { episodesByMedia[id] = episode }
            }
        }
    }
    func coverURLs(for episode: PodcastEpisode?) -> [String] {
        guard let episode else { return [] }
        return [episode.artworkUrl, showsById[episode.showId]?.artworkUrl].compactMap { $0 }
    }
    func artworkURL(for item: MediaItem) -> String? {
        guard item.hasArtwork == true, let hello, let token = library.artworkToken, !token.isEmpty else { return nil }
        let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token
        return "http://127.0.0.1:\(hello.port)/artwork/\(item.id)?grant=\(encoded)"
    }
    func coverURLs(for item: MediaItem) -> [String] {
        coverURLs(for: episodesByMedia[item.id]) + [artworkURL(for: item)].compactMap { $0 }
    }
    @Published var ready = false
    @Published var error: String?
    @Published var working = false
    private(set) var hello: Hello?
    var drainingShares = false
    var shareNoticeShown = false
    private var starting = false
    private var polling: Task<Void, Never>?
    private var eventsTask: Task<Void, Never>?
    let decoder: JSONDecoder = { let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase; return d }()
    let encoder: JSONEncoder = { let e = JSONEncoder(); e.keyEncodingStrategy = .convertToSnakeCase; return e }()

    func start() async {
        guard !starting else { return }; starting = true
        do {
            let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("Hopper", isDirectory: true)
            let name = UIDevice.current.name, path = root.path
            let data: Data = try await Task.detached(priority: .userInitiated) {
                try path.withCString { directory in
                    try name.withCString { deviceName in
                        guard let pointer = hopper_start(directory, deviceName) else { throw NSError(domain: "Hopper", code: 1, userInfo: [NSLocalizedDescriptionKey: "The library could not start."]) }
                        defer { hopper_free(pointer) }
                        return Data(String(cString: pointer).utf8)
                    }
                }
            }.value
            if let failure = try? decoder.decode(APIError.self, from: data) { throw failureError(failure.error) }
            hello = try decoder.decode(Hello.self, from: data)
            ready = true
            await refresh()
            connectEvents()
            await drainShareInbox()
            polling = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                    guard let self else { return }; await self.refresh()
                }
            }
        } catch { self.error = error.localizedDescription; starting = false }
    }

    private func connectEvents() {
        guard eventsTask == nil, let hello, let token = library.eventsToken, !token.isEmpty else { return }
        let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token
        guard let url = URL(string: "http://127.0.0.1:\(hello.port)/events?grant=\(encoded)") else { return }
        eventsTask = Task { [weak self] in
            defer { self?.eventsTask = nil }
            var req = URLRequest(url: url)
            req.timeoutInterval = 3600
            guard let (bytes, response) = try? await URLSession.shared.bytes(for: req),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return }
            do {
                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    if line.hasPrefix("event: change") {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        await self?.refresh()
                    }
                }
            } catch {}
        }
    }

    func request<T: Decodable>(_ path: String, method: String = "GET", body: Data? = nil) async throws -> T {
        guard let hello, let url = URL(string: "http://127.0.0.1:\(hello.port)/api/\(path)") else { throw failureError("The library is still starting.") }
        var request = URLRequest(url: url); request.httpMethod = method; request.httpBody = body
        request.timeoutInterval = path.hasPrefix("playback-download/") || path.hasPrefix("keep/") || path == "podcasts/command" ? 3700 : 90
        request.setValue("Bearer \(hello.token)", forHTTPHeaderField: "Authorization")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw failureError((try? decoder.decode(APIError.self, from: data).error) ?? "The device did not respond.")
        }
        return try decoder.decode(T.self, from: data)
    }
    func post<T: Decodable, B: Encodable>(_ path: String, _ body: B) async throws -> T {
        try await request(path, method: "POST", body: encoder.encode(body))
    }
    func refresh(sync: Bool = false) async {
        guard ready else { return }
        do {
            library = sync ? try await post("refresh", EmptyBody()) : try await request("library")
            connectEvents()
        } catch { self.error = error.localizedDescription }
    }
    func mediaURL(_ id: String) async throws -> URL {
        let location: PlaybackLocation = try await post("native-play/\(id)", EmptyBody())
        if let path = location.localPath { return URL(fileURLWithPath: path) }
        guard let path = location.path, let hello,
              let url = URL(string: "http://127.0.0.1:\(hello.port)/\(path)") else {
            throw failureError("Invalid playback location")
        }
        return url
    }

    func downloadForPlayback(_ id: String) async throws -> URL {
        let location: PlaybackLocation = try await post("playback-download/\(id)", EmptyBody())
        guard let path = location.localPath else { throw failureError("The download could not be saved.") }
        return URL(fileURLWithPath: path)
    }

    func pair(_ code: String) async {
        working = true; defer { working = false }
        do { library = try await post("pair", PairBody(code: code)) } catch { self.error = error.localizedDescription }
    }
    func keep(_ item: MediaItem) async {
        working = true; defer { working = false }
        do { let _: Ack = try await post("keep/\(item.id)", EmptyBody()); await refresh() } catch { self.error = error.localizedDescription }
    }
    func unpair(_ id: String) async {
        do { let _: Ack = try await request("peers/\(id)", method: "DELETE"); await refresh() } catch { self.error = error.localizedDescription }
    }
    func importFiles(_ urls: [URL]) async {
        working = true; defer { working = false }
        do {
            let root = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("Imports", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var paths: [String] = []
            for url in urls {
                let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
                let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let dest = folder.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.copyItem(at: url, to: dest); paths.append(dest.path)
            }
            let report: ImportReport = try await post("import", ImportBody(paths: paths))
            if let message = report.errors.first { error = message }
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    struct AnySuccess: Decodable {}

    func saveOverride(_ itemId: String, _ body: MediaOverrideBody) async throws {
        let _: AnySuccess = try await post("media/\(itemId)/override", body)
        await refresh()
    }
    func clearOverride(_ itemId: String) async throws {
        let _: Ack = try await request("media/\(itemId)/override", method: "DELETE")
        await refresh()
    }
    func setCompleted(_ item: MediaItem, completed: Bool) async {
        do {
            let pos = completed ? (item.duration ?? item.progress?.position ?? 0) : 0
            let _: AnySuccess = try await post("progress", ProgressBody(itemId: item.id, position: pos, duration: item.duration, completed: completed))
            await refresh()
        } catch { self.error = error.localizedDescription }
    }
    func saveShelf(_ body: ShelfBody) async throws -> Shelf {
        let shelf: Shelf = try await post("shelves", body)
        await refresh()
        return shelf
    }
    func deleteShelf(_ id: String) async throws {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let _: Ack = try await request("shelves/\(encoded)", method: "DELETE")
        await refresh()
    }
    func setShelfItem(shelfId: String, itemId: String, member: Bool) async throws {
        let encoded = shelfId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? shelfId
        if member {
            let _: Shelf = try await post("shelves/\(encoded)/items/\(itemId)", EmptyBody())
        } else {
            let _: Shelf = try await request("shelves/\(encoded)/items/\(itemId)", method: "DELETE")
        }
    }
    func addBookmark(_ body: BookmarkBody) async throws -> Bookmark {
        let bm: Bookmark = try await post("bookmarks", body)
        await refresh()
        return bm
    }
    func deleteBookmark(_ id: String) async {
        do {
            let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
            let _: Ack = try await request("bookmarks/\(encoded)", method: "DELETE")
            await refresh()
        } catch { self.error = error.localizedDescription }
    }
    func savePrefs(_ prefs: PlaybackPrefs) async {
        do {
            let _: PlaybackPrefs = try await post("prefs", prefs)
            await refresh()
        } catch { self.error = error.localizedDescription }
    }
    func search(_ body: SearchQueryBody) async -> SearchResponse? {
        try? await post("search", body)
    }
    func fillQueue(_ body: FillQueueBody) async throws -> FillQueueResult {
        let res: FillQueueResult = try await post("queue/fill", body)
        await refresh()
        return res
    }
    func transcript(for itemId: String) async -> [TranscriptCue] {
        (try? await request("transcript/\(itemId)")) ?? []
    }
    func jobAnalysis(_ jobId: String) async throws -> JobAnalysisView {
        let encoded = jobId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? jobId
        return try await request("podcasts/jobs/\(encoded)/analysis")
    }
    func rerenderJob(_ jobId: String, _ body: RerenderBody) async throws -> JobAnalysisView {
        working = true; defer { working = false }
        let encoded = jobId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? jobId
        let view: JobAnalysisView = try await post("podcasts/jobs/\(encoded)/rerender", body)
        await refresh()
        return view
    }
    private func failureError(_ message: String) -> Error { NSError(domain: "Hopper", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
