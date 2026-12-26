# Winnow

<img src="docs/icon.png" width="120" align="right" alt="Winnow icon">

**A fast, free photo culler for Mac and Windows, coming soon to iPhone and iPad.** Point it at a card or a folder of RAW files, fly through the
embedded previews, tap `1` for red, filter down to what you kept, and drag the keepers out to a folder.

Winnow is built for the first pass of a shoot: thousands of frames in, a few hundred keepers out, in
minutes instead of hours. It never modifies your RAW files and never moves your originals.

**New to culling?** Start with the [Getting started guide](docs/GETTING-STARTED.md): install, open a card, pick
your keepers and copy them out, step by step.

- Native Swift / SwiftUI + AppKit. No Electron, no catalog, no import step.
- Opens a folder instantly; thumbnails come from the JPEG preview already inside every RAW file.
- MIT licensed. Free forever.
- **Windows:** a native WPF version lives in [`windows/`](windows/README.md), with the same keys and the same sidecars.
- **iPhone and iPad:** coming soon to the App Store, in testing now. The app lives in [`ipad/`](ipad/README.md) and shares its engine with the Mac app.

## Download

Each [release](../../releases) has a **macOS** download (macOS 14 or later, Apple Silicon and Intel) and a **Windows**
download (Windows 10 or 11, 64-bit; nothing to install, it carries its own .NET).

- **macOS:** unzip, drag **Winnow** to Applications and open it. It is signed and notarized by Apple.
- **Windows:** unzip and run `Winnow\Winnow.exe`. It isn't code-signed yet, so if SmartScreen says
  "Windows protected your PC", click **More info → Run anyway**.

## Features

| | |
|---|---|
| **Instant RAW previews** | Uses the camera's embedded JPEG (via ImageIO), ~15–20 ms per frame. Sony ARW, Canon CR2/CR3, Nikon NEF, Fujifilm RAF, Olympus ORF, Panasonic RW2, Adobe DNG and more — anything macOS can read. |
| **Color labels on the number keys** | `1`–`8` = Red, Orange, Yellow, Green, Blue, Purple, Pink, Gray. Press again to clear. Works on the keypad too. |
| **Stars and rejects** | `⌥1`–`⌥5` rate, `X` or `` ` `` (left of `1`) rejects. A color or stars takes a reject back. |
| **Filter to what you kept** | `F` shows only labeled photos, `U` shows only the *unlabeled* ones (what's left to review or clear off the card). `⇧1`–`⇧8` filter by color. Counts per color on the filter bar. Once a photo has stars, a menu there shows only that many stars and up. |
| **Drag out** | Drag any selection from the grid into Finder, Lightroom, Capture One… or onto a folder in Winnow's own sidebar. Files are always *copied*. Paired JPEGs and sidecars come along. |
| **Copy as JPG** | *Copy to Folder* copies the files as shot, or makes a JPG of each at the size you pick, to send or post. |
| **Folder sidebar** | A Finder-style tree (Home, Desktop, Pictures, mounted cards and drives). Click a folder to cull it; drop photos on a folder to copy them there; right-click for *New Folder…*. `⌃⌘S` hides it. |
| **Clear the card** | `⌘⌫` (or the red *Delete* button under the Unlabeled filter) deletes the selected photos from disk — after a confirmation that says exactly what goes. Default is *Move to Trash*; *Delete Permanently* is a separate button. After a clean *Copy to Folder…*, Winnow offers to delete the photos you never labeled or rated. Labeled or rated photos are never offered, and a photo whose RAW can't be deleted keeps its sidecar and JPEG. |
| **Auto-advance** | After you label a photo Winnow jumps to the next. Toggle it with the *Auto-advance* chip in the filter bar or `A`. |
| **Export…** | Copy the shown or selected photos to a folder with progress, size verification, skip-if-already-there and safe renaming. Each file appears only once it is complete, so a pulled card or a full disk never leaves a half-written photo; the copy stops with one plain reason, and running it again finishes the rest. |
| **Loupe** | `Space`/`E` for a full-window view, `Z` for true 100%, arrow keys to move, neighbors pre-loaded. |
| **Bursts** | Three or more shots taken within a second of each other show as a strip under the loupe. Zoom stays on the same spot from shot to shot; `K` keeps the one you like and rejects the unmarked rest, in one undo. |
| **RAW + JPEG pairs** | Shot RAW+JPEG? They appear as one photo and travel together. |
| **Multi-select** | Click, ⇧-click, ⌘-click, rubber-band, ⌘A. Labels apply to the whole selection. |
| **Undo / redo** | `⌘Z` / `⇧⌘Z` for every label, rating and reject. |
| **Card-aware** | The welcome screen lists mounted cards and drives and finds the `DCIM` folder for you. Pull the card mid-cull and Winnow closes its photos at once and says so; put it back and they reopen where you were, labels intact. |
| **Inspector** | EXIF at a glance: camera, lens, shutter, aperture, ISO, focal length. |

## Keyboard shortcuts

| Key | Action |
|---|---|
| `1`–`8` | Set color label (press again to clear) |
| `0` or `-` | Clear label |
| `⌥1`–`⌥5`, `⌥0` | Star rating, clear rating |
| `` ` ``, `X` or `⌫` | Reject / un-reject |
| `K` | In the loupe: keep this shot of a burst, reject the rest |
| `⇧1`–`⇧8` | Filter by color (combine several) |
| `⇧0` | Clear all filters |
| `F` | Show labeled photos only |
| `U` | Show unlabeled photos only |
| `A` | Auto-advance after labeling on / off |
| `⌘A` | Select all shown photos |
| `⌘⌫` | Delete selected photos from disk (asks first) |
| `⇧⌘⌫` | Delete every rejected photo from disk (asks first) |
| `⇧⌘S` | Include photos in subfolders on / off |
| `⌃⌘S` | Show / hide the folder sidebar |
| `←` `→` `↑` `↓` | Move (hold `⇧` to extend the selection) |
| `Home` / `End`, `PgUp` / `PgDn` | Jump |
| `Space` or `E` | Grid ⇄ loupe |
| `G` | Back to grid |
| `Z` | Fit ⇄ 100% in the loupe |
| `I` | Toggle inspector |
| `[` `]` or `=` | Thumbnail size |
| `R` / `⇧⌘R` | Reveal in Finder |
| `⌘E` | Copy shown / selected photos to a folder |
| `⌘Z` / `⇧⌘Z` | Undo / redo |
| `?` | Show shortcuts |

## Where your decisions are stored

Winnow never touches your RAW files. Labels, ratings and rejects are saved as standard **XMP sidecars**
next to each photo (`DSC0001.xmp`, using `xmp:Label` and `xmp:Rating`), which Lightroom, Bridge, Capture
One, darktable and others read. So your culling follows the photos.

- If a sidecar already exists (for example from Lightroom), Winnow edits only the label/rating and
  leaves the develop settings alone.
- A sidecar Winnow created itself is removed when you clear everything on that photo.
- A backup copy of your marks is kept in `~/Library/Application Support/Winnow/marks.json`, so decisions
  survive even on a read-only card.
- Prefer no files written to the card? Turn off **Settings → Write labels and ratings to XMP sidecar files**.

## Build

Requires macOS 14+ and the Swift 6 toolchain (Xcode 16+ or the command-line tools). No Xcode project;
it is a Swift package.

```bash
./scripts/build-app.sh            # release build → build/Winnow.app (ad-hoc signed)
./scripts/build-app.sh debug      # debug build
./scripts/build-app.sh universal  # arm64 + x86_64
open build/Winnow.app
```

A copy you build yourself opens normally on the same Mac. The downloads on the releases page are signed and notarized;
see [CONTRIBUTING.md](CONTRIBUTING.md#making-a-release).

Run the tests:

```bash
swift test
```

Regenerate the icon: `swift scripts/make-icon.swift`.

## How it stays fast

- Thumbnails decode the embedded preview with `CGImageSourceCreateThumbnailAtIndex` instead of
  developing the RAW.
- A prioritized scheduler decodes what's on screen first (newest request wins), then quietly pre-caches
  the rest of the folder in the background.
- A 480 px JPEG disk cache means the second visit to a folder is instant (trimmed at 2 GB).
- The grid is a single custom-drawn view that only draws visible rows, so folder size barely affects scrolling.
- Loupe view pre-loads its neighbors; 100% zoom develops the real RAW only when you ask for it.

## Project layout

```
Sources/Winnow/
  Models/     Photo, ColorLabel, Library (the observable app model, undo, filters)
  Services/   ImagePipeline, Scheduler, FolderScanner, XMPSidecar, MarkStore, Exporter, ExifReader
  Views/      GridView (custom AppKit grid), LoupeView, ContentView, Inspector, Export sheet, Welcome
  Support/    KeyRouter (hardware-keycode shortcuts), Prefs
Tests/WinnowTests/
```

## Roadmap ideas

Contributions welcome. Things on the wish list:

- Filmstrip in the loupe, side-by-side compare / survey mode
- Near-duplicate grouping
- Sharpness / focus-peaking overlay and blink detection
- Rename / ingest with templates, IPTC captioning and keywords
- Tethered folder watching for live shoots
- Video clips in the grid

## Prior art

Winnow exists because the old workflow of Photo Mechanic is worth preserving: ingest quickly, cull
quickly, don't wait on a catalog. If you need a full-featured professional tool today, look at
Photo Mechanic, FastRawViewer and Lightroom Classic. Winnow is not affiliated with any of them.

## Contributing

Issues and pull requests are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md) for the ground rules
(originals are never modified, speed matters, test on copies).

## License

[MIT](LICENSE)
