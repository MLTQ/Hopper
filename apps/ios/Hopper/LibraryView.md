# LibraryView.swift

## Purpose
Native library browsing, folder/type/search filters, file imports, chapters and offline-copy actions.

## Contracts
UI reflects real catalogue/availability. MediaArt is a local placeholder derived from ID/title.
Playback and downloads delegate to native owners; views never drive queue advancement. System
file importer uses explicit user-selected URLs. Details show all advertised sources.

HopperTheme is defined in HopperTheme.swift. Library/detail backgrounds use its local scene;
library rows stay solid for reading. Artwork retains dark ink over its fixed pale palette.

The empty library offers a pairing scan. The folder menu beside Play all filters the combined catalogue, including parent folders whose episodes all live in subfolders. Selecting a parent includes its descendants.

Library opens at the folder root. NavigationStack pushes one level per tap. FolderContents keeps sibling shows out of the branch queue. Podcast media uses available publisher artwork.

Media detail keeps the explicit Keep action available for temporary playback downloads, and includes Play Next, Edit Details, Mark Finished/Unplayed, and Bookmarks sections.

LibraryView also exposes the unified Inbox, Bookmarks gallery, synced custom Shelves, Smart Filter chips (All, Unplayed, In progress, On this device, Quick < 25m, Finished, Archived), sorting options (including File created newest/oldest, accessible directly in the filter bar across all collection views including Folders and Continue as well as inside pushed folders), Series/Book grouping, the "Right where you left off" hero card, FTS5 deep search with a spoiler-safe guard, and embedded media artwork via `/artwork/:id?grant=`. Hidden dotfiles and dot-directories are excluded from library listings, counts, and resume cards. In Folders view, changing sort preserves the folder hierarchy while sorting folder contents and showing effective file creation dates when sorted by creation date.
