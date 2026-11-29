# Full-Text & Spoiler-Safe Search (`search.rs`)

Provides ranked SQLite FTS5 search across library metadata, chapters, bookmarks, podcast descriptions, and timestamped transcript cues.

- Sanitizes user queries into safe FTS5 prefix-AND expressions (`fts_query`).
- Lazily rebuilds `search_fts` when `search_dirty` is flagged after library mutations.
- Supports optional `spoiler_safe` filtering: hides transcript and chapter matches occurring after the user's saved playback position on unfinished items, returning `spoiler_filtered` count so the UI can explain hidden matches.
