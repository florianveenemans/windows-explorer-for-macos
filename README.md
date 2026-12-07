# Explorer for Mac

A native macOS file manager laid out like Windows File Explorer (Swift + SwiftUI, macOS 15+).

## Build and install

```bash
./build.sh            # builds build/Explorer.app
./build.sh install    # also copies it to ~/Applications
swift test            # file-operation tests (copy/move/rename, conflicts, undo, search, archives, progress)
```

The build is signed with a local self-signed certificate (made once by `scripts/signing-identity.sh`,
kept in `~/Library/Application Support/explorer-mac-signing/`), so every build has the same identity
and macOS keeps the folder permissions you granted. An ad-hoc signature would change with each build
and make macOS ask again.

`scripts/check-drag.sh` checks that dragging files out gives other apps what Finder gives them (a
file URL per file plus the legacy filename list), in the details and icon views, including the
details view's safety net. Run it after a macOS update or a change to drag code. Note that an
Explorer that is still running keeps its old code: quit it and open it again after installing.

## What's in it

- Compress to ZIP file / Extract all (zip, tar, tar.gz/bz2/xz, 7z, rar) from the right-click menu
  or the "…" menu. An archive with one folder inside isn't nested twice. Both can be undone.
- Progress window for copies, moves, compressing and extracting: percentage, speed, time left,
  Pause and Cancel (a cancelled item is removed, finished ones stay). Click the status bar
  progress to bring the window back.
- Drop files onto sidebar folders, tabs (hold over a tab to switch to it) and address-bar parts.
  Drop a folder between the Quick access items to pin it there.
- Home page (the default for new windows and tabs): pinned folders as tiles (drop files on them),
  and recently opened files from macOS's Recents (right-click → Open file location).
- Each folder remembers its own view and sort. Folders that are mostly pictures/videos open in
  Large icons the first time.
- Icon views: click, ⌘-click, Shift-click, drag on empty space for a selection box, drag icons to
  move or copy the whole selection (to folders here or other apps), drop onto a folder icon.
- Tabs in the title bar: ⌘T new tab, ⌘W close, Ctrl+Tab to switch, drag a tab to reorder,
  right-click a folder → Open in new tab. Each window remembers its tabs.
- Views: Details, Medium icons, Large icons (with picture/PDF/video thumbnails).
- Preview pane (Alt+P): Quick Look preview of the selected file plus its details.
- Search: shows matches in this folder instantly, then searches every subfolder (Folder column
  shows where each result is; right-click → Open file location).
- Undo/redo for rename, move, copy, delete, new folder (shared by all windows). Undoing a copy or
  new folder moves it to the Trash; undoing a delete puts the item back.
- Sidebar: **Quick access** (pinned folders, drag to reorder, right-click to pin/unpin),
  **Recent** (last visited folders), **This Mac** folder tree (home, iCloud Drive, Applications, drives).
- Address bar with clickable breadcrumbs; click an empty spot (or ⌘L / Alt+D) to type a path (`~` works).
- Details view: Name, Date modified, Type, Size; click a header to sort; folders stay on top.
- Command bar: New (folder, text document), Cut, Copy, Paste, Rename, Delete, Sort, View (hidden items), More.
- Right-click menus: Open, Open with, Open in new window, Pin, Cut/Copy, Copy as path, Rename,
  Move to Trash, Open in Terminal, Show in Finder, Properties.
- Drag and drop: drag files out to other apps, or onto a folder (move on the same disk, copy to
  another disk, hold Option to copy).
- The list refreshes by itself when files change elsewhere.

## Shortcuts (Ctrl or ⌘ both work)

| Key | Action |
|---|---|
| Enter / double-click | Open |
| F2 | Rename (selects the name without extension) |
| Delete | Move to Trash |
| Ctrl+C / X / V | Copy / Cut / Paste (Ctrl+Alt+V moves) |
| Ctrl+Shift+C | Copy path |
| Ctrl+A | Select all |
| Ctrl+Z / Ctrl+Y (or ⌘⇧Z) | Undo / Redo |
| Ctrl+T / Ctrl+W | New tab / Close tab |
| Ctrl+Tab / Ctrl+Shift+Tab | Next / previous tab (also ⌘⇧] / ⌘⇧[) |
| Ctrl+1 … Ctrl+8, Ctrl+9 | Go to tab 1–8, last tab |
| Alt+P | Preview pane |
| Ctrl+Shift+2 / 3 / 6 | Large icons / Medium icons / Details |
| Arrow keys (icon views) | Move selection (Shift extends) |
| Ctrl+Shift+N | New folder |
| Ctrl+N | New window at this folder (⌘N: new window at home) |
| Alt+← / Alt+→ / Alt+↑ | Back / Forward / Up |
| Ctrl+L or Alt+D | Type a path |
| Ctrl+F or Ctrl+E | Search this folder |
| F5 or Ctrl+R | Refresh |
| Alt+Enter or Ctrl+I | Properties |

## Notes

- Deleting and "Replace" always go to the Trash, never straight to permanent delete.
- `Sources/Explorer/DebugDriver.swift` is a test hook that replays keys/clicks and snapshots the
  window. It does nothing unless `EXPLORER_DEBUG_SCRIPT` is set.

## License

MIT, see [LICENSE](LICENSE).
