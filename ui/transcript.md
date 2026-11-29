# Synced Transcript Drawer (`ui/transcript.js`)

Manages the slide-over transcript viewer for the currently playing item:

- Fetches timestamped cues from `GET /api/transcript/:id`.
- Highlights and scrolls to the active spoken line as playback progresses.
- Supports in-transcript filtering, click-to-seek on any line, and one-click bookmarking of any cue quote.
