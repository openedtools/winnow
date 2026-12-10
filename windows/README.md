# Winnow for Windows

The Windows version of Winnow: the same fast first-pass culling, in a native WPF app on .NET 11.
Same keys, same XMP sidecars, same *copy, never move* rules as the [macOS app](../README.md).

> **Status: early, and run on a real Windows 11 PC.** The first run found and fixed the worst bugs
> (thumbnails failing to decode, a freeze on folders with thousands of subfolders). Labels, ratings,
> filters, the loupe, copy-to-folder and the Recycle Bin delete were checked there. Not yet checked:
> dragging photos out to Explorer, SD-card and USB flows, 150% display scaling and folders of several
> thousand photos. See [HANDOFF.md](HANDOFF.md) for what is verified and what is left.

## Build and run

You need the **.NET 11 SDK** on Windows 10 or 11.

```powershell
winget install Microsoft.DotNet.SDK.11          # if `winget search Microsoft.DotNet.SDK` shows a different id, use that
git clone https://github.com/openedtools/winnow.git
cd winnow\windows
dotnet build Winnow.slnx
dotnet test  Winnow.slnx
dotnet run --project src\Winnow.App
```

`dotnet run --project src\Winnow.App -- "D:\DCIM"` opens a folder (or a photo's folder) directly.

To produce a runnable folder you can copy around:

```powershell
dotnet publish src\Winnow.App -c Release -r win-x64 --self-contained true -o publish
publish\Winnow.exe
```

## What's in the box

| | |
|---|---|
| **Instant RAW previews** | Pulls the JPEG preview every RAW already carries (Sony ARW, Canon CR2/CR3, Nikon NEF, Fujifilm RAF, Olympus ORF, Panasonic RW2, Adobe DNG…) with a small managed TIFF/ISO-BMFF reader — about 1 ms per file. No Windows RAW codec needed. |
| **Everything from the Mac app** | Number-key color labels, stars, rejects, Labeled/Unlabeled/color filters, auto-advance, loupe with fit/100%, multi-select with rubber band, undo/redo, RAW+JPEG pairs, inspector, copy-to-folder with verification. |
| **Drag out** | Drag a selection from the grid into Explorer, Lightroom, etc. or onto a folder in Winnow's sidebar. Always a copy. |
| **Clear the card** | `Ctrl+Delete` or the red *Delete* button under *Unlabeled*. Fixed disks use the **Recycle Bin**. Memory cards and network drives have no Recycle Bin, so Winnow says so and offers only *Delete Permanently*. |
| **Sidecars** | `xmp:Label` / `xmp:Rating` next to each photo, plus a backup of your marks in `%APPDATA%\Winnow\marks.json` (for read-only cards). |

### Keys

Windows uses `Ctrl` where the Mac app uses `⌘`, and `Alt` where it uses `⌥`.

| Key | Action |
|---|---|
| `1`–`8`, `0`/`-` | Color label / clear |
| `Alt+1`–`Alt+5` | Star rating |
| `X`, `Delete` | Reject |
| `F`, `U`, `A` | Labeled only, Unlabeled only, auto-advance on/off |
| `Shift+1`–`Shift+8`, `Shift+0` | Filter by color / clear filters |
| `←` `→` `↑` `↓` (`Shift` extends) | Move |
| `Space` / `E`, `G`, `Z` | Loupe, grid, 100% |
| `Ctrl+A`, `Ctrl+Shift+A` | Select all / none |
| `Ctrl+Z`, `Ctrl+Y` | Undo / redo |
| `Ctrl+E` | Copy to folder |
| `Ctrl+Delete` | Delete selected photos from disk (asks first) |
| `Ctrl+Shift+Delete` | Delete every rejected photo from disk (asks first; also the red *Delete N Rejected…* button) |
| `Ctrl+O`, `Ctrl+R`, `Ctrl+B` | Open folder, reload, show/hide sidebar |
| `Ctrl+Shift+S` | Include photos in subfolders on/off (also the *Subfolders* button in the toolbar) |
| `I`, `R`, `[` `]`, `?` | Info panel, show in Explorer, thumbnail size, all shortcuts |

## Differences from the macOS app

- **100% zoom shows the embedded preview at native size, not the developed RAW.** The Mac app asks macOS to
  develop the RAW; Windows has no equivalent built in, and bundling LibRaw is a later step. For culling
  (sharpness, focus) the in-camera JPEG is usually exactly what you want, and the HUD says
  *"100% of preview"* so it is never ambiguous. (Photos that are themselves JPEG/TIFF/PNG show real pixels.)
- **Dark theme only**, using WPF's Fluent theme for menus and scroll bars.
- Settings live in the `⋯` menu rather than a Settings window.

## Layout

```
windows/
  Winnow.slnx
  src/Winnow.Core/     Cross-platform logic (net11.0): scanning, sidecars, library model, RAW preview
                       extraction, EXIF, export, card cleaner, scheduler. No UI, no Windows APIs.
  src/Winnow.App/      The WPF app (net11.0-windows). UI only — built in code, no XAML beyond App.xaml.
    Controls/          PhotoGrid (hand-drawn, virtualized), LoupeView, SidebarView, FilterBar, Inspector, Welcome
    Dialogs/           Copy to Folder, Delete, Shortcuts, prompt
    Imaging/           WIC decoding, EXIF orientation, thumbnail/preview/full caches
    Services/          Settings, Recycle Bin remover, dispatcher bridge
  tests/Winnow.Core.Tests/   xunit, 89 tests; runs on macOS, Linux and Windows
```

The split is deliberate: everything with logic lives in `Winnow.Core` so it can be built and tested anywhere.
`Winnow.App` is thin, and is the only part that needs Windows to run.

## Testing

```powershell
dotnet test Winnow.slnx
```

To also run the real-RAW check, point it at a folder of RAW files (it only reads them):

```powershell
$env:WINNOW_TEST_RAW_DIR = "D:\sample-raws"
dotnet test tests\Winnow.Core.Tests
```
