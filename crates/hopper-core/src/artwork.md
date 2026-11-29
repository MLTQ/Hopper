# Embedded Artwork (`artwork.rs`)

Extracts and caches embedded cover art from local audio/audiobook files (MP3 ID3 APIC, M4A/M4B MP4 covr, FLAC pictures, etc.) into `<data_dir>/artwork/<media_id>.jpg` using FFmpeg on desktop.

- Never modifies user source files.
- Scales thumbnails to at most 512 px wide JPEG (capped at 2 MB) for fast UI rendering.
- Supports lazy extraction on demand via `Node::read_artwork(id)` so previously imported libraries gain cover art without re-importing.
- Gracefully no-ops on iOS or when FFmpeg is unavailable.
