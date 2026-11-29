# Curation UI (`ui/curation.js`)

Provides desktop UI views and dialogs for Hopper's personal organization layer:

- `editMetadataDialog`: Non-destructive metadata overlay editor (title, creator, album, series, media kind, tags, shelf membership, played/unplayed, archived).
- `shelfDialog`: Create, rename, describe, or delete synced user shelves.
- `bookmarkDialog`: Create timestamped bookmarks with notes and optional transcript quotes.
- `fillTimeDialog`: "Fill my time" commute/walk queue builder backed by `POST /api/queue/fill`.
- `shortcutsDialog`: Keyboard shortcut reference modal.
- `renderInbox`, `renderBookmarksView`, `renderSeriesGroups`, `renderSearchResults`: Renderers for the unified Inbox, Bookmarks gallery, multi-file Series/Book grouping, and FTS5 deep search matches (including spoiler-guard counts).
