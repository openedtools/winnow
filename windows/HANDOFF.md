# Handoff: working on the Windows app on a Windows PC

For a coding agent (or a person) on a Windows PC, verifying or fixing the Windows app in `windows/`. The ground rules for the whole repo are in [`CONTRIBUTING.md`](../CONTRIBUTING.md): originals are never modified or moved, existing sidecars are edited in place, and the macOS app is the behavioral reference.

**Where things stand (December 2026):** the Windows app has been run and checked on Windows 11 at 125% and 150% scaling, through three verification passes and the v0.1.0 release test. That covers the grid, culling and XMP sidecars, the loupe, drag out to Explorer and into Winnow, Copy to Folder, Recycle Bin and SD/USB deletes, a 3,152-photo folder, and the nine v0.1 feedback changes. `src/Winnow.Core` is unit-tested; `src/Winnow.App` (WPF) is checked by hand.

## Setup

```powershell
winget install Microsoft.DotNet.SDK.11            # or whatever `winget search Microsoft.DotNet.SDK` shows for 11.x
git clone https://github.com/openedtools/winnow.git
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

## Not yet verified on Windows

Done when each box is ticked, with the PR or note that checked it, or has a line saying what is wrong.

- [ ] **The v0.1.1 release zip, as downloaded.** Unzip `Winnow-0.1.1-Windows-x64.zip` from the draft release on a clean PC: SmartScreen warns (the app is unsigned), the app starts and opens a folder, and `Winnow.exe` → Properties → Details shows version 0.1.1. So far only its checksum has been checked.
- [ ] **A real touchpad swipe** in the grid and the loupe. Wheel scaling was checked with injected wheel input only.
- [ ] **100% display scaling.** Runs so far were at 125% and 150%.

Add new items here when a change can only be compile-checked; remove an item's line once it is verified.

## Branch and PR

Name the branch for the work (`windows-<topic>`), keep commits small with one problem each and a `windows:` prefix, push the branch, and open a PR against `main`. History only grows: new commits and ordinary pushes. The maintainer merges.

When you are unsure whether something is a bug or intended, check the macOS app's behavior, then ask the maintainer.

## Testing safely

- Work on a *copy* of a card's photos in a scratch folder, such as `C:\scratch\photos`. Delete flows run only on throwaway copies.
- Delete `%APPDATA%\Winnow\marks.json` after a manual run. UI errors are logged to `%LOCALAPPDATA%\Winnow\winnow.log`; read it before guessing.
- Prefer `dotnet` output, the log and the app's own behavior over long stretches of clicking. Screenshots are fine.

## How the code is organized (so you can find things fast)

- All behavior and state: `src/Winnow.Core/Library.cs` (selection, cursor, labels, filters, undo, copy, delete).
  If something is *logically* wrong, the fix is probably there and can be covered by a test in `tests/Winnow.Core.Tests`.
- Window, key handling and state→UI refresh: `src/Winnow.App/MainWindow.cs` (`OnPreviewKeyDown`, `UpdateChrome`).
- Hand-drawn grid, hit-testing, drag-out: `src/Winnow.App/Controls/PhotoGrid.cs`.
- Loupe: `Controls/LoupeView.cs`. Decoding and caches: `Imaging/ImagePipeline.cs`, `Imaging/ImageDecoder.cs`.
- RAW preview extraction (pure managed code, unit-tested): `src/Winnow.Core/RawPreview.cs`, `JpegScanner.cs`, `TiffReader.cs`, `ExifReader.cs`.
- The macOS app in `Sources/Winnow` is the behavioral reference. When behavior is ambiguous, match it.

## When you fix something

1. If the bug is in `Winnow.Core`, write the failing test first in `tests/Winnow.Core.Tests`.
2. `dotnet build Winnow.slnx` and `dotnet test Winnow.slnx` pass before you commit.
3. Commit with a message that says what was wrong and how you saw it, e.g. `windows: portrait JPEGs were sideways in the grid`.
4. Push the branch and open the PR. Its description lists what you verified, what you fixed, and what still looks off, and updates the list above.

## Known gaps (not bugs)

- No LibRaw: 100% zoom of a RAW is the embedded preview, not the developed RAW.
- A RAW with no embedded JPEG, or one that uses an unsupported preview (lossless/arithmetic JPEG), shows a grey
  placeholder unless Windows has a RAW codec installed (the Microsoft *Raw Image Extension*).
- HEIC needs Windows' HEIF codec (Microsoft Store *HEIF Image Extensions*) to show a picture.
- Dark theme only; no installer yet; the app is unsigned (SmartScreen will warn on a downloaded build).
- Memory on a big folder: a cold first pass over 3,152 photos settles around 1.6 GB of private bytes, 0.55 GB with a warm thumbnail cache. Most of it is native memory from RAW preview extraction and large JPEG decodes, not GC slack; `GCConserveMemory`, fewer decode threads and a heap cap were measured and none was a clear win.
