# Models.swift

Library includes an optional PodcastCatalogue, retaining decode compatibility with older cores.

## Purpose
Typed local API contracts and media formatting. JSON uses snake_case through client strategies.

## Contracts
Media IDs are content hashes, sources indicate replicas, and only local+online implies available
offline. Queue is per-device. ProgressBody is also the durable pending-checkpoint representation.

Library now decodes optional Home and delivery status fields.

Playable chapter entries accept optional artwork URLs and hidden artwork markers from newer hosts.

The local library distinguishes automatic downloads from other local sources. Native playback locations contain either a local file path or a scoped streaming path.

Library and MediaItem also decode synced curation overlays (tags, series, archived, hasOverride, bookmarkCount, hasTranscript, hasArtwork, addedAt, fileCreatedAt), shelves, bookmarks, playback preferences, scoped grant tokens (artworkToken, eventsToken, feedToken), FTS5 search responses, Fill My Time queue requests, and timestamped transcript cues. `MediaItem.isHidden` identifies dotfiles and dot-directories; `MediaItem.effectiveCreatedAt` prefers a positive `fileCreatedAt` before falling back to `addedAt`.
