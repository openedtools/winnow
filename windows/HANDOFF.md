# Handoff: verifying Winnow for Windows

**Read this first if you are a Claude session running on the Windows PC.**

The Windows app was written and compile-checked on a Mac. Nothing in `src/Winnow.App` has ever been *run*.
The shared logic in `src/Winnow.Core` is tested (89 tests); the WPF layer is not. Your job is to be the
first real run, find what's wrong, and fix it.

## Ground rules

- **Never modify, move or delete originals.** Use a *copy* of a card's photos for everything, in a scratch folder.
  Never test the delete flows on anything but throwaway copies.
- The GitHub repo `openedtools/winnow` is **private**. Do not make it public, change the license, or change
  the commit author email. Never force-push.
- Unless the owner says otherwise in chat, commit your fixes to a branch named `windows-port` and push that
  branch (not `main`). Keep commits small, one problem each, message prefixed `windows:`.
- Don't take over the screen for long stretches. Prefer reading logs, `dotnet` output and the app's own
  behavior over clicking around blindly; screenshots are fine.
- When you are unsure whether something is a bug or intended, ask the owner.

## Setup

```powershell
winget install Microsoft.DotNet.SDK.11            # or whatever `winget search Microsoft.DotNet.SDK` shows for 11.x
git clone https://github.com/openedtools/winnow.git      # private: needs `gh auth login` first
cd winnow\windows
dotnet build Winnow.slnx
dotnet test  Winnow.slnx
```

Report immediately if the **build** or the **tests** fail: that means a Windows-specific problem in code
that passed on macOS, and it is the cheapest class of bug to fix. The likely suspects are path handling
(`\` vs `/`, drive roots), file-locking, and case-insensitivity in tests.

Then make a scratch folder with ~40–200 RAW files (copied from a card, not the card itself), including at
least some portrait-orientation shots, and run:

```powershell
dotnet run --project src\Winnow.App -- "C:\scratch\photos"
```

## Checklist

Tick these off and note anything that is wrong. Items marked ⚠ are the ones I'm least sure about.

**Startup and look**
- [ ] Window opens dark. Menus, scroll bars and the `⋯` menu are dark too (⚠ Fluent `ThemeMode.Dark` on .NET 11 — if the
      controls come up light, fix it in `App.xaml.cs`; the hand-drawn parts are always dark).
- [ ] Icons in the toolbar render (they use the *Segoe Fluent Icons* font, falling back to *Segoe MDL2 Assets*).
      Boxes or `?` mean the glyph code is wrong for that font.
- [ ] Welcome screen: *Open Folder…*, cards (a plugged-in SD card with a `DCIM` folder should appear), recents.

**Grid**
- [ ] Opening the folder shows thumbnails quickly and the status bar's "Caching n/N" counts up and finishes.
- [ ] Portrait photos are upright (⚠ EXIF orientation is applied manually in `Imaging/ImageDecoder.cs`).
- [ ] Scrolling is smooth with the mouse wheel and the scroll bar, including a few thousand photos if you have them
      (⚠ if it stutters, first try removing `RenderOptions.SetBitmapScalingMode(..., HighQuality)` in `Controls/PhotoGrid.cs`).
- [ ] Click, Ctrl-click, Shift-click, rubber-band selection (drag in an empty gap), Ctrl+A.
- [ ] Thumbnail-size slider and `[` `]`.
- [ ] Second open of the same folder is instant (disk cache in `%LOCALAPPDATA%\Winnow\thumbs`).

**Culling**
- [ ] `1`–`8` label, press again clears, `0`/`-` clears; the caption fills with the color; the filter bar counts update.
- [ ] `Alt+1`–`Alt+5` rating (⚠ `Alt` combos arrive as `Key.System`; check the star shows).
- [ ] `X`/`Delete` reject; badge appears; `Ctrl+Z` / `Ctrl+Y` undo and redo.
- [ ] Auto-advance chip: on moves to the next photo after labeling, off stays put. `A` toggles.
- [ ] `F` (labeled), `U` (unlabeled), `Shift+1`–`8` (color filters), `Shift+0` clears. Holding a digit key must *not* repeat.
- [ ] The `.xmp` sidecar appears next to the photo with the right label (open it in Notepad); clearing everything
      on a photo whose sidecar Winnow made removes it.

**Loupe**
- [ ] `Space`/`E`/double-click opens the loupe: photo shows instantly, sharpens a moment later.
- [ ] Arrow keys move through photos with no visible wait; mouse wheel moves between photos.
- [ ] `Z` toggles 100%; drag pans; the HUD says "100% of preview" for RAW. `Esc` backs out one level at a time.
- [ ] HUD text (name, "n of N", EXIF summary, label/stars) is readable and not clipped.

**Drag and drop (⚠ the part most likely to need work)**
- [ ] Drag a selection from the grid onto an Explorer window: files are *copied* (originals stay), the `.xmp` and
      paired JPEG come along.
- [ ] Drag a selection onto a folder in Winnow's own sidebar: copied there, toast says so, progress shows in the status bar.
- [ ] Drag a folder from Explorer onto the Winnow window: opens it. Dragging *photos out* of the grid must not
      show the "Drop a folder to open it" overlay.
- [ ] Sidebar: Favorites and Devices appear; clicking a folder opens it; the open folder is highlighted and the
      tree expands to it; right-click → *New Folder…* works (⚠ a second, grey TreeView selection highlight may
      show on top of the blue one; restyle if it looks wrong).

**Copy to Folder (`Ctrl+E`)**
- [ ] Selected vs. All shown; destination via the folder picker; optional subfolder; progress; Stop; summary.
- [ ] After a clean copy the "Free up space on the card" offer shows the photos that were not copied *and* have no
      label or rating, and *Delete Them from the Card…* leads to the delete dialog.

**Delete (use throwaway copies!)**
- [ ] On a normal drive: dialog offers *Move to Recycle Bin* and *Delete Permanently*. Recycle Bin really lands the
      files there (and the sidecar/JPEG with them) and the grid updates and selects a neighbor.
- [ ] On an SD card or USB stick: dialog says there is no Recycle Bin and offers only *Delete Permanently*.
- [ ] The *Delete N…* button appears only under the Unlabeled filter.

**Misc**
- [ ] `?` shows shortcuts; `I` toggles the inspector; `R` opens Explorer with the file selected; `Ctrl+B` hides the sidebar.
- [ ] Closing and reopening restores thumbnail size, sidebar and inspector visibility.
- [ ] DPI: check at 100% and 150% scaling if you can; text should be crisp, nothing misaligned.

## Second pass: changes not yet run on Windows

The first pass (PR #1) verified the main checklist above on Windows 11 at 125% scaling. These changes came
afterwards and have only been compile-checked:

- [ ] **Resizable sidebar.** Drag the thin strip on the sidebar's right edge: the width follows the pointer
      (180–520 px), it is remembered after a restart, and double-clicking the strip resets it to 230.
      The strip must not get in the way of the tree's scroll bar.
- [ ] **Folders created outside Winnow.** Open a folder, make a new subfolder of an *expanded* parent in
      Explorer, switch back to Winnow: the new folder appears within a moment (no restart), the open folder
      stays highlighted, and the tree does not jump. Renaming or deleting a folder in Explorer updates it too.
- [ ] **`R` with several photos selected** opens Explorer with *all* of them selected, not just the first.
      Also try a selection spread over several folders (include-subfolders on): at most three Explorer
      windows open.

Still not checked on Windows: drag-out to Explorer and drag-in of a folder, SD card/USB flows (including the
"no Recycle Bin" dialog), 150% scaling, folders of a few thousand photos, holding a digit key down.

## Third pass: small fixes from the second pass, run on Windows 11 at 150% (PR "windows: third pass")

- [x] **Mouse wheel scales with the wheel's delta.** Checked with injected wheel input (`mouse_event`, not a
      finger on a pad). Grid: one notch, 12 x delta 10 and 120 x delta 1 each move exactly the same distance.
      Loupe: one notch and 12 x 10 each move one photo; half a swipe (6 x 10) moves none; reversing drops the
      leftover. A real touchpad swipe has not been tried by a person yet.
- [x] **Refresh no longer drops a quick switch.** Real clicks (desktop, then Winnow 1.3 s after the previous
      activation): the refresh was queued for 736 ms, ran, and the new folder appeared.
- [x] **Sidebar grip.** 8 DIP; the blue line and tooltip show on hover. A grab at the grip's left edge resizes;
      a click on the tree's overlay scroll bar right next to it still pages the tree and leaves the width alone.
- [x] **Loupe on an unreadable file.** "Can't show this photo" on the garbage `.jpg`, also at 100% zoom. Arrowing
      to either neighbor, slowly or quickly, shows the photo with no leftover message.
- [x] **Memory on a big folder** (3,152 photos, thumbnail cache emptied first; private bytes, 40 s, about
      ±150 MB run to run):
      - as shipped: peak 1.68 GB, settles at 1.61 GB (warm cache: 0.55 GB);
      - `DOTNET_GCConserveMemory=7`: peak 1.50, settles 1.36;
      - 2 decode threads instead of 6: settles 1.31, and the pass takes about twice as long;
      - managed heap capped at 400 MB (`DOTNET_GCHeapHardLimit`): settles 1.14 GB, so most of it is native;
      - a forced full GC + finalizers at 35 s frees only about 20 MB (live managed heap about 360 MB);
      - skipping the disk-cache JPEG save changes nothing.
      None of the candidates is a clear win, so nothing was changed. What stays is native memory from the cold
      path (RAW preview extract + large JPEG decode), not GC slack and not the thumbnail LRU.

## How the code is organized (so you can find things fast)

- All behavior and state: `src/Winnow.Core/Library.cs` (selection, cursor, labels, filters, undo, copy, delete).
  If something is *logically* wrong, the fix is probably there and can be covered by a test in `tests/Winnow.Core.Tests`.
- Window, key handling and state→UI refresh: `src/Winnow.App/MainWindow.cs` (`OnPreviewKeyDown`, `UpdateChrome`).
- Hand-drawn grid, hit-testing, drag-out: `src/Winnow.App/Controls/PhotoGrid.cs`.
- Loupe: `Controls/LoupeView.cs`. Decoding and caches: `Imaging/ImagePipeline.cs`, `Imaging/ImageDecoder.cs`.
- RAW preview extraction (pure managed code, unit-tested): `src/Winnow.Core/RawPreview.cs`, `JpegScanner.cs`, `TiffReader.cs`, `ExifReader.cs`.
- The macOS app in `Sources/Winnow` is the behavioral reference. When behavior is ambiguous, match it.

## When you fix something

1. If the bug is in `Winnow.Core`, write the failing test first.
2. `dotnet build Winnow.slnx` and `dotnet test Winnow.slnx` must pass before you commit.
3. Commit with a message that says what was wrong and how you saw it, e.g. `windows: portrait JPEGs were sideways in the grid`.
4. Push the branch. At the end, send the owner a short list: what you verified, what you fixed, what still looks off.

## Known gaps (not bugs)

- No LibRaw: 100% zoom of a RAW is the embedded preview, not the developed RAW.
- A RAW with no embedded JPEG, or one that uses an unsupported preview (lossless/arithmetic JPEG), shows a grey
  placeholder unless Windows has a RAW codec installed (the Microsoft *Raw Image Extension*).
- HEIC needs Windows' HEIF codec (Microsoft Store *HEIF Image Extensions*) to show a picture.
- Dark theme only; no installer yet; the app is unsigned (SmartScreen will warn on a downloaded build).
