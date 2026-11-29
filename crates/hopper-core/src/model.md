# model.rs

## Purpose
Serializable contracts shared by the local API, Iroh protocol, desktop and iOS clients.

## Contracts
- Media IDs are lowercase BLAKE3 hex; files with identical bytes share an ID.
- LocalMedia is private persistence data; only Media crosses the network.
- Progress orders by (Lamport revision, device ID), never furthest playback position.
- Timestamps, positions, and chapter boundaries use seconds. Queue is local to a device.
- Source availability is advisory; streaming still handles errors and tries other replicas.
- Snapshots default missing podcast catalogues for compatibility. Libraries merge explicitly paired
  show owners and advertise host capabilities; episode IDs differ from immutable media variant hashes.

Local Library adds home and deliveries; ImportReport adds item_ids. These do not change peer snapshot serialization.

Chapter artwork URLs and hidden cues are optional on the wire so old persisted media and peers still decode.

The local LibraryItem automatic_download flag describes the selected local copy. Peer snapshots contain ordinary media metadata.

Optional curation records (`MediaOverride`, `Shelf`, `Bookmark`) use the same `(Lamport revision, device ID)` convergence rules as `Progress` and sync inside `Snapshot` with `#[serde(default)]` for backwards compatibility. `PlaybackPrefs` stores per-device playback speed defaults (by media kind or podcast show). `Library` also carries per-run scoped capability tokens (`artwork_token`, `events_token`, `feed_token`) for local artwork, SSE updates, and private cleaned RSS export.
