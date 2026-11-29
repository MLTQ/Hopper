# Curation (`curation.rs`)

Implements Hopper's personal organization layer without ever mutating original source media files:

- **Metadata overlays** (`set_media_override`, `clear_media_override`): Lamport-versioned per-item overrides for title, creator, album, series, media kind, tags, and archived status. Synced deterministically across paired peers via `Snapshot`.
- **Shelves** (`save_shelf`, `delete_shelf`, `update_shelf_item`): User-created playlists/collections with soft-delete tombstones so removals converge cleanly across peers.
- **Bookmarks** (`add_bookmark`, `delete_bookmark`): Timestamped notes and transcript quotes attached to any library item, synced across peers.
- **Playback preferences** (`playback_prefs`, `set_playback_prefs`): Per-device remembered speeds by media kind and podcast show, plus custom skip intervals.
- **Fill My Time queue builder** (`fill_queue`): Packs an auto-built queue from available unplayed/in-progress items to match a target listening duration (5–720 minutes), optionally scoped to a shelf or media kind.
