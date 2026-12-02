# PlayerView.swift

## Purpose
Queue editing, persistent mini player, full transport, video and chapter presentation.

## Contracts
Views delegate all operations to HopperPlayer. Dismissing a view does not destroy playback.
Slider commits a seek only on release. Queue supports explicit reorder/delete. Codec errors
surface through the client. User-selected video shares the same native player as audio.

The mini-player and speed control use the shared hopperGlass modifier without changing size
or radius. Queue/full-player backgrounds use hopperScene. Primary transport keeps a contrast-safe
accent fill. Playback, scrubbing and queue contracts are unchanged.

The full and mini player show current chapter artwork. Silent image cues stay out of the chapter menu.

The player shows when an episode is downloading or temporarily saved, and distinguishes permanent local files.

QueueView displays total remaining duration across queued items and offers Fill My Time auto-packing (`FillTimeView`) and queue clearing. PlayerView includes per-show/per-kind remembered playback speeds (`0.75×`–`2.5×`), a sleep timer (15–60 minutes, end of chapter, end of item), one-tap timestamp bookmarking (auto-capturing the current transcript cue), the live synced transcript viewer (`TranscriptSheetView`), and an in-player bookmarks list.
