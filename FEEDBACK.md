# Feedback for both apps

Requests that apply to **both** the macOS and the Windows app. Each platform ticks its own column
when its change is merged. Newest round first.

- [v0.1.0 release test (December 2026)](#v010-release-test-december-2026)
  - [1. Include subfolders, in plain sight](#1-include-subfolders-in-plain-sight)
  - [2. Sidebar folders spring open during a drag](#2-sidebar-folders-spring-open-during-a-drag)
  - [3. The toast should not be a capsule](#3-the-toast-should-not-be-a-capsule)
  - [4. Button highlights are rounded rectangles, not ovals](#4-button-highlights-are-rounded-rectangles-not-ovals)
  - [5. Sort by file size](#5-sort-by-file-size)
  - [6. Filter by file type](#6-filter-by-file-type)
  - [7. File size in the status bar](#7-file-size-in-the-status-bar)
  - [8. Back-to-top button in the grid](#8-back-to-top-button-in-the-grid)
  - [9. Delete all rejected photos](#9-delete-all-rejected-photos)

## v0.1.0 release test (December 2026)

<table>
  <tr><th colspan="3">Status</th></tr>
  <tr><th>Request</th><th>Windows</th><th>macOS</th></tr>
  <tr><td>1. Include subfolders, in plain sight</td><td>Done (branch <code>windows-v0.1-feedback</code>)</td><td>Done (branch <code>macos-v0.1-feedback</code>)</td></tr>
  <tr><td>2. Sidebar folders spring open during a drag</td><td>Done (branch <code>windows-v0.1-feedback</code>)</td><td>Done (branch <code>macos-v0.1-feedback</code>)</td></tr>
  <tr><td>3. The toast should not be a capsule</td><td>Done (branch <code>windows-v0.1-feedback</code>)</td><td>Done (branch <code>macos-v0.1-feedback</code>)</td></tr>
  <tr><td>4. Button highlights are rounded rectangles, not ovals</td><td>Done (branch <code>windows-v0.1-feedback</code>)</td><td>Done (branch <code>macos-v0.1-feedback</code>)</td></tr>
  <tr><td>5. Sort by file size</td><td>Done (branch <code>windows-v0.1-feedback</code>)</td><td>Done (branch <code>macos-v0.1-feedback</code>)</td></tr>
  <tr><td>6. Filter by file type</td><td>Done (branch <code>windows-v0.1-feedback</code>)</td><td>Done (branch <code>macos-v0.1-feedback</code>)</td></tr>
  <tr><td>7. File size in the status bar</td><td>Done (branch <code>windows-v0.1-feedback</code>)</td><td>Done (branch <code>macos-v0.1-feedback</code>)</td></tr>
  <tr><td>8. Back-to-top button in the grid</td><td>Done (branch <code>windows-v0.1-feedback</code>)</td><td>Done (branch <code>macos-v0.1-feedback</code>)</td></tr>
  <tr><td>9. Delete all rejected photos</td><td>Done (branch <code>windows-v0.1-feedback</code>)</td><td>Done (branch <code>macos-v0.1-feedback</code>)</td></tr>
</table>

### 1. Include subfolders, in plain sight

**What was seen.** Opening a parent such as Pictures shows only the few photos sitting directly in it, though its
subfolders hold many more. He wants to see everything under a parent folder in one grid.

**Why.** Both apps already have the setting, but it is hard to find and takes effect only on the next open.
- Windows had it only in the *More* (⋯) menu.
- macOS has it only on the welcome screen: `Sources/Winnow/Views/WelcomeView.swift` (the "Include subfolders when
  opening a folder" toggle). `Library.open` reads `Pref.includeSubfolders` once, when a folder opens
  (`Sources/Winnow/Models/Library.swift`).

**What Windows did.**
- A *Subfolders* button in the toolbar, next to Reload. It lights up when on.
- Clicking it, or `Ctrl+Shift+S`, flips the setting and re-reads the open folder at once, with a toast saying
  which mode is on.
- The *More* menu item does the same.
- The "No photos in this folder" screen offers *Include Subfolders*.

**For macOS.** The same: a toolbar toggle bound to `includeSubfolders` that calls `reload()` on change,
`⌘⇧S` as the shortcut, and the button on the empty-folder screen. Keep the welcome-screen toggle.

### 2. Sidebar folders spring open during a drag

**What was seen.** While dragging photos to a folder, resting on a parent folder should open it after a moment, so
you can keep going down to the right subfolder.

**Where this applies.** Winnow's own sidebar, which accepts drags from the grid. Finder already spring-loads folders
natively. On Windows, Explorer's left pane expands a folder you rest on, but its main pane does not, and Winnow
cannot change that.

**What Windows did.** Resting a drag from the grid on a closed sidebar folder for 0.7 s expands it. Resting near
the top or bottom edge of the tree scrolls it.

**For macOS.** In `Sources/Winnow/Views/SidebarView.swift`, `PhotoDropDelegate` already handles
targeting. Start a 0.7 s timer in `dropEntered` that sets `node.isExpanded = true` (the
`DisclosureGroup` already loads children on that change), and cancel it in `dropExited` and `performDrop`.
Only for drags that came from Winnow's grid (`lib.dragIDs` not empty).

### 3. The toast should not be a capsule

**What was seen.** The toast (for example "Auto-advance on") looked like an oblong oval, which felt tacky
and out of step with the rest of the app.

**What Windows did.** The toast is now a small panel with 8-point corners (the radius the app's tiles and fields
use), a hairline border and a soft shadow. On Windows the old corner radius was larger than the toast itself,
so WPF drew a true ellipse.

**For macOS.** In `Sources/Winnow/Views/ContentView.swift`, `ToastView`: replace `Capsule()` with
`RoundedRectangle(cornerRadius: 8, style: .continuous)`, add a hairline stroke (`.white.opacity(0.1)`,
1 pt), and keep the material and shadow. Check that it matches the inspector and sheet panels.

### 4. Button highlights are rounded rectangles, not ovals

**What was seen.** The hover and selected highlights on toolbar buttons and filter chips were ovals, like the old toast.

**What Windows did.** Buttons and chips now use 6-point corners; the Grid/Loupe switch frame uses 8. Color dots stay round.

**For macOS.** In `Sources/Winnow/Views/ContentView.swift`, the filter-bar chips fill `Capsule()` for their
active state (the Labeled/Unlabeled, auto-advance, color and hide-rejected chips, and the delete chip).
Use `RoundedRectangle(cornerRadius: 6, style: .continuous)` instead. Do the same for the capsule badges over the
loupe if they read as ovals. Check `Toolbar.swift` buttons too.

### 5. Sort by file size

**What Windows did.** *File Size* in the sort menu, largest first; photos of equal size keep name order.

**For macOS.** Add a `fileSize` case to `SortKey` in `Sources/Winnow/Models/Library.swift` (the toolbar's sort
picker lists `SortKey.allCases`) and sort by `fileSize` descending where the visible list is rebuilt. Add a test.

### 6. Filter by file type

**What was asked.** Show only one kind of file, for example just the ARWs or just the JPEGs.

**What Windows did.**
- `PhotoFilter` gained a file type: an extension in capitals (`ARW`, `JPG`), or `RAW` for any RAW format.
- The library counts photos per type.
- A *Type* button in the filter bar, after hide-rejected, opens a menu: *All Types*, *All RAW* (when the folder
  mixes RAW and non-RAW), then each type with its count. It appears only when the folder has more than one type.
- *All* in the filter bar clears it with the other filters.
- A RAW with a paired JPEG counts as its RAW type; the JPEG travels with it as before.

**For macOS.** Add `fileType: String?` to `PhotoFilter` (count it in `isActive`, check it in `matches`), a
per-type count next to the label counts, and a `Menu` in the filter bar with the same entries. Add a test like
`FilterByFileTypeAndCountsPerType` in `windows/tests/Winnow.Core.Tests/LibraryTests.cs`.
### 7. File size in the status bar

**What was asked.** Show the file size in the bottom bar when a thumbnail is clicked, to help decide quickly
whether to cull it.

**What Windows did.** The status bar's left text reads `DSC05886.ARW  ·  24.6 MB` for one photo, and
`3 selected  ·  71.2 MB` (the total) for several. It comes from `Library.SelectionSummary` in Core, with a test.

**For macOS.** In `Sources/Winnow/Views/ContentView.swift`, the status bar shows the file name or
`"\(lib.selectionCount) selected"`. Add the size with `ByteCountFormatter` (as `InspectorView.swift` already does),
and the selection's total for several photos. Put the text in `Library` so a test can cover it.
### 8. Back-to-top button in the grid

**What was seen.** Changing the sort order keeps the current photo in view, which can leave the grid far down the
list, and you had to scroll back up by hand.

**What Windows did.** A small up-arrow button (8-point corners, dark fill, hairline border, soft shadow) appears at
the bottom right of the grid once it is scrolled more than a screen down. Clicking it scrolls to the top. The
`Home` key still moves the cursor to the first photo.

**For macOS.** In `Sources/Winnow/Views/GridView.swift`, overlay the same button at the bottom trailing corner,
shown when the scroll offset is more than one viewport height, and scroll to the first item on click. Keep it a
rounded rectangle, not a circle or capsule (see items 3 and 4).
### 9. Delete all rejected photos

**What was asked.** Reject photos while culling (marking them for deletion), then delete every reject in one step,
to clean up SD cards and get rid of duplicates. He was unsure whether pressing Delete deletes a file; it only rejects.

**What Windows did.**
- `Library.RejectedPhotos()` lists every rejected photo in the folder, including ones the filter hides (Core, with a test).
- A red *Delete N Rejected…* button in the filter bar, next to the existing *Delete N…*, whenever anything is
  rejected. `Ctrl+Shift+Delete` does the same.
- It goes through the usual delete dialog: says what will go and how much space it frees, warns about labeled or
  rated photos, offers only *Delete Permanently* on a card, and uses the Recycle Bin on fixed disks. Paired JPEGs
  and sidecars go with their RAW.

**For macOS.** In `Sources/Winnow/Views/ContentView.swift`, add a *Delete N Rejected…* button beside the existing
`Delete \(lib.visibleCount)…` one, shown when `lib.rejectedCount > 0`, that sends every rejected photo
(not just the visible ones) through `DeleteFlow`. Add `⇧⌘⌫` as its shortcut, a `rejectedPhotos` helper on
`Library`, and a test that hidden rejects are included.