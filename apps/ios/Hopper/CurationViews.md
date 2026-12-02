# CurationViews.swift

## Purpose
Native SwiftUI views and sheets for Hopper's personal organization layer, FTS5 deep search, synced transcripts, and the interactive podcast Edit desk.

## Contracts
- `InboxSectionView`: Merges unplayed, non-archived, non-hidden podcast episodes and newly added media items in reverse-chronological order with Play, Play Next, Queue, Mark Finished, and Edit actions. `inboxCount` applies the same dotfile exclusion.
- `BookmarksSectionView` & `AddBookmarkView`: Browse, jump to, create, and delete synced timestamped bookmarks with notes and optional transcript quotes.
- `SeriesGroupsSectionView`: Groups multi-part audiobooks and series by `series`, `album`, `folder`, or `title` with aggregate progress and one-tap continuation.
- `DeepSearchSectionView`: Displays ranked SQLite FTS5 matches across transcripts, chapters, bookmarks, and show notes, including the spoiler-safe hidden count banner.
- `EditMetadataView`: Edits non-destructive Lamport-versioned metadata overlays, shelf memberships, completion state, and archive flags without mutating original source files.
- `ShelfEditorView`: Creates, renames, describes, or soft-deletes synced user shelves.
- `FillTimeView`: Packs an auto-built Up Next queue from `/api/queue/fill` to match a 5–720 minute listening window.
- `TranscriptSheetView`: Live-synced transcript viewer that highlights and scrolls to the active spoken line, filters cues, seeks on tap, and bookmarks quotes.
- `EditDeskView`: Inspects detected ad/promo candidate segments on a visual timeline, previews original audio before a splice, and triggers zero-LLM local re-renders.
