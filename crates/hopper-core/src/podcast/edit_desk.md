# Edit Desk, Transcripts & Cleaned RSS (`podcast/edit_desk.rs`)

Exposes the deep podcast preparation capabilities already computed by Hopper's core:

- **Synced Transcripts** (`transcript_for_item`): Returns timestamped `Vec<Cue>` for a cleaned or original podcast media ID so the player can render a live clickable transcript drawer.
- **Interactive Cutting Room Inspection** (`job_analysis`): Returns the full detected ad/promo segments (timestamps, kind, confidence, agent reason, cut/excluded state) and retained timeline spans for a job without bloating peer snapshots.
- **Zero-LLM Local Re-rendering** (`rerender_job`): Lets users exclude individual false-positive ad segments or adjust fade/promo settings and immediately re-stitch locally from the cached `Analysis` + untouched original file, remapping chapters, transcripts, and soundbites.
- **Private Cleaned RSS Export** (`cleaned_rss`): Generates a valid RSS 2.0 XML feed for any locally owned show pointing to cleaned (or downloaded) local media via scoped playback grants.
