# Organization & Edit Desk Integration Tests (`tests/organization_and_edit_desk.rs`)

End-to-end tests covering Hopper's curation, artwork, search, SSE, Edit Desk, and cleaned RSS features using real FFmpeg audio/image generation and local Iroh peer nodes:

- `curation_artwork_sync_fts5_spoiler_guard_and_fill_queue`: Verifies embedded JPEG artwork detection and lazy extraction (local + over Iroh to paired peers), non-destructive metadata overlays preserving original file bytes, shelf and bookmark Lamport sync, FTS5 search, Fill My Time queue packing, and authenticated SSE live notifications.
- `edit_desk_rerender_transcripts_spoiler_guard_and_cleaned_rss`: Verifies interactive Cutting Room segment inspection, local zero-LLM re-rendering after restoring a cut segment, remapped transcript retrieval, spoiler-safe FTS5 transcript filtering before/after listening progress, and private cleaned RSS 2.0 XML export.
