import Foundation

struct Device: Codable, Identifiable { let id: String; let name: String }
struct Hello: Decodable { let port: Int; let token: String; let device: Device }
struct Source: Decodable { let deviceId: String; let name: String; let local: Bool; let online: Bool }
struct Peer: Decodable, Identifiable { let id: String; let name: String; let online: Bool; let error: String? }
struct Chapter: Decodable, Identifiable {
    let title: String; let start: Double; let end: Double?
    let artworkUrl: String?; let hidden: Bool?
    var id: String { "\(start)-\(title)" }
}
struct MediaProgress: Decodable {
    let position: Double; let duration: Double?; let completed: Bool; let updatedAt: UInt64
}
struct MediaItem: Decodable, Identifiable {
    let id: String; let title: String; let creator: String; let album: String
    let kind: String; let filename: String; let folder: String; let mime: String
    let bytes: UInt64; let duration: Double?; let chapters: [Chapter]
    let sources: [Source]; let progress: MediaProgress?
    let automaticDownload: Bool?
    var hasArtwork: Bool? = nil
    var addedAt: UInt64? = nil
    var fileCreatedAt: UInt64? = nil
    var tags: [String]? = nil
    var series: String? = nil
    var archived: Bool? = nil
    var hasOverride: Bool? = nil
    var bookmarkCount: Int? = nil
    var hasTranscript: Bool? = nil
    var canKeep: Bool { !isLocal || automaticDownload == true }
    var isLocal: Bool { sources.contains { $0.local && $0.online } }
    var isHidden: Bool {
        filename.hasPrefix(".") || folder.split(separator: "/").contains { $0.hasPrefix(".") }
    }
    var effectiveCreatedAt: UInt64 {
        if let created = fileCreatedAt, created > 0 { return created }
        if let added = addedAt, added > 0 { return added }
        return 0
    }
    var subtitle: String {
        if !creator.isEmpty { return creator }
        if let series, !series.isEmpty { return series }
        if !album.isEmpty { return album }
        return !folder.isEmpty ? folder : filename
    }
    var symbol: String {
        switch kind {
        case "video": return "play.rectangle.fill"
        case "audiobook": return "book.closed.fill"
        case "podcast": return "dot.radiowaves.left.and.right"
        default: return "waveform"
        }
    }
    var initials: String { title.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased() }
}
struct Shelf: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    var description: String
    var itemIds: [String]
}
struct Bookmark: Codable, Identifiable {
    let id: String
    let itemId: String
    let position: Double
    let note: String
    let quote: String
    var createdAt: UInt64? = nil
    var updatedAt: UInt64? = nil
}
struct PlaybackPrefs: Codable {
    var defaultRate: Double? = nil
    var kindRates: [String: Double] = [:]
    var showRates: [String: Double] = [:]
    var skipBack: Int? = nil
    var skipForward: Int? = nil
}
struct QueueState: Codable { var items: [String] = []; var current: String? }
struct Library: Decodable {
    let device: Device; let items: [MediaItem]; let peers: [Peer]; let queue: QueueState
    var home: Device? = nil
    var deliveries: [HomeDelivery]? = nil
    var podcasts: PodcastCatalogue? = nil
    var shelves: [Shelf]? = nil
    var bookmarks: [Bookmark]? = nil
    var prefs: PlaybackPrefs? = nil
    var artworkToken: String? = nil
    var eventsToken: String? = nil
    var feedToken: String? = nil
    static let empty = Library(device: Device(id: "", name: "This iPhone"), items: [], peers: [], queue: QueueState())
}
struct APIError: Decodable { let error: String }
struct Ack: Decodable { let ok: Bool }
struct Invite: Decodable { let code: String; let expiresIn: Int }
struct PlaybackLocation: Decodable { let path: String?; let localPath: String? }
struct PairBody: Encodable { let code: String }
struct ImportBody: Encodable { let paths: [String] }
struct ImportReport: Decodable { let added: Int; let skipped: Int; let errors: [String] }
struct EmptyBody: Encodable {}
struct ProgressBody: Codable {
    let itemId: String; let position: Double; let duration: Double?; let completed: Bool
}
struct MediaOverrideBody: Encodable {
    let title: String?
    let creator: String?
    let album: String?
    let series: String?
    let kind: String?
    let tags: [String]
    let archived: Bool
}
struct ShelfBody: Encodable {
    let id: String?
    let name: String
    let description: String
    let itemIds: [String]
}
struct BookmarkBody: Encodable {
    let itemId: String
    let position: Double
    let note: String
    let quote: String
}
struct FillQueueBody: Encodable {
    let minutes: Int
    let kind: String?
    let shelfId: String?
    let unplayedOnly: Bool
    let includePodcasts: Bool
}
struct FillQueueResult: Decodable {
    let itemIds: [String]
    let totalSeconds: Double
    let targetSeconds: Double
}
struct SearchQueryBody: Encodable {
    let query: String
    let spoilerSafe: Bool
    let kind: String?
    let shelfId: String?
    let limit: Int
}
struct SearchHit: Decodable, Identifiable {
    let itemId: String
    let sourceType: String
    let timestamp: Double
    let title: String
    let subtitle: String
    let snippet: String
    let kind: String
    var id: String { "\(sourceType)-\(itemId)-\(timestamp)-\(snippet.prefix(24))" }
    var badgeLabel: String {
        switch sourceType {
        case "transcript": return "Transcript"
        case "chapter": return "Chapter"
        case "bookmark": return "Bookmark"
        case "episode": return "Show notes"
        default: return "Library"
        }
    }
}
struct SearchResponse: Decodable {
    let hits: [SearchHit]
    let spoilerFiltered: Int
}
struct TranscriptCue: Decodable, Identifiable {
    let start: Double
    let end: Double
    let text: String
    var id: String { "\(start)-\(end)-\(text.prefix(16))" }
}

func mediaTime(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "0:00" }
    let total = max(0, Int(seconds)), hours = total / 3600, minutes = total / 60 % 60
    return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, total % 60) : String(format: "%d:%02d", minutes, total % 60)
}

func mediaDuration(_ seconds: Double?) -> String {
    guard let seconds, seconds.isFinite, seconds > 0 else { return "—" }
    let mins = max(1, Int((seconds / 60.0).rounded()))
    if mins < 60 { return "\(mins) min" }
    let h = mins / 60, m = mins % 60
    return m > 0 ? "\(h) hr \(m) min" : "\(h) hr"
}

func mediaShortDate(_ timestamp: UInt64) -> String? {
    guard timestamp > 0 else { return nil }
    return Date(timeIntervalSince1970: TimeInterval(timestamp)).formatted(date: .numeric, time: .omitted)
}
