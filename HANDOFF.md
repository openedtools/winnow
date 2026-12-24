# Handoff: where Winnow stands

For the next person or coding agent picking up Winnow. The ground rules, build and test commands are in
[`CONTRIBUTING.md`](CONTRIBUTING.md); read it first. The macOS app in `Sources/Winnow` is the behavioral reference.

## Where things stand (December 2026)

- **macOS:** v0.1.1 is in real use on shoots. Labels, stars, rejects, filters, the loupe, the folder sidebar,
  Copy to Folder, drag out, and delete from a card all work.
- **Windows:** run and checked on Windows 11 at 125% and 150% scaling, through three verification passes and the
  v0.1.0 release test: the grid, culling and XMP sidecars, the loupe, drag out to Explorer and into Winnow,
  Copy to Folder, Recycle Bin and SD/USB deletes, and a 3,152-photo folder. `windows/src/Winnow.Core` is
  unit-tested; `windows/src/Winnow.App` (WPF) is checked by hand.
- **Both apps** carry the nine v0.1.0 feedback changes: include-subfolders toggle (`⇧⌘S` / `Ctrl+Shift+S`),
  sidebar folders that spring open during a drag, rounded toast and buttons, sort by file size, filter by file
  type, file size in the status bar, back-to-top button, and *Delete N Rejected…*.
- **Fast and reliable round (PRs #6 to #13, merged 2026-12-19, both platforms):** copies written whole and
  checked before they count as safe; a pulled card closes at once and reopens when it is back, with its label
  writes kept (across quits too) until that very card returns; one read of each RAW for its thumbnail and capture
  time; a faster folder scan; deletes that remove the right photos; an O(log n) job scheduler; and shared test
  cases in `Tests/SharedFixtures` that both test suites run. Each was red-teamed; see the PRs for details.
  Structure (issue #14): `PhotoStamp` is the one photo identity, and on the Mac side `Library` (list, selection,
  filter, sort) hands marks and undo to `Culling` and missing folders and pulled cards to `FolderPresence`. The
  Windows `Library` is not split yet.
- **Releases:** the Mac download is signed and notarized on the maintainer's Mac from v0.1.6 on; GitHub builds the
  Windows one, which is unsigned. Steps are in CONTRIBUTING.md. Publishing is the maintainer's call.

## Not yet verified

Done when each item is checked on real hardware, with the PR or note that checked it, or has a line saying
what is wrong. Add an item when a change can only be compile-checked; remove it once verified.

**macOS**
- [ ] The *Stars* filter menu: appears once a photo is rated, and picking each choice.
- [ ] The *Type* filter menu lists the right types and counts in a mixed RAW + JPEG folder.
- [ ] Picking each *Sort* option from the toolbar menu.
- [ ] A real drag from the grid resting on a closed sidebar folder springs it open, and resting near the edge
  scrolls the tree.
- [ ] **Thumbnail workers on a USB card reader** (#8): 12 decode workers were timed only on the internal SSD (3,000
  ARWs: first open 11.3 → 8.25 s). Time a large card through a reader; lower the cap if it is slower than 6.
- [ ] **A real card pulled mid-copy and mid-label** (#6, #7) on a physical card, not a disk image. Use a throwaway
  card, never one holding unbacked photos.

- [ ] **Copy to Folder ▸ JPG** (mac-jpeg-copy PR): the job is unit-tested and the sheet was checked as a picture. By
  hand: make JPGs of real RAWs, see the size, and that the sheet doesn't offer to clear the card afterward.

**iPhone and iPad**
- [ ] **Real camera RAWs on a real iPhone** (phone-culling PR): checked in the simulator with made-up DNG files only.
  With a card of ARWs: thumbnails appear quickly, zooming in turns sharp, a 3000-pixel JPG really is 3000 pixels.
- [ ] **Copying a few hundred JPGs on a real iPhone**: it stays awake until done, and doesn't run hot or get closed
  by iOS for using too much memory.

- [ ] **Save to Photos and Share with real camera RAWs** (phone-share PR): Photos took a made-up DNG in the simulator.
  Try ARWs, a message, AirDrop, and the share sheet on an iPad.
- [ ] **The light tap felt when marking** (phone-select PR): the simulator can't vibrate. Try it on an iPhone.
- [ ] **Looking at camera photos large before choosing** (camera-viewer PR): checked against a stand-in camera only.
  On a real one: how fast the large picture arrives while swiping, and what *Smaller, faster* really brings.
- [ ] **Marking over Wi-Fi** (camera-marks PR): on a real camera, mark some photos, switch the camera off, reconnect:
  the marks are back. Then download: each file opens with its color and stars.
- [ ] **Wi-Fi marks on the card** (card-marks PR): mark photos over Wi-Fi, then open the same card in a reader. Winnow
  should offer them. No offer means the camera's date or names don't match the files; the camera report shows both.
- [ ] **Bursts** (bursts PR): on a card with real continuous shooting, each burst is grouped as you remember it, and
  zooming in then tapping through the strip stays on the same spot and turns sharp quickly enough to compare.
  On the Mac (mac-bursts PR) also try the `K` key and the *Photo* menu item by hand: only the strip, the zoom, keep and
  undo were checked, in a window drawn off screen.
- [ ] **A long download from the camera** keeps the screen on until it ends, and the screen sleeps again after.

**Windows**
- [ ] **0.1.8, most important first.** Use a copy of a card, never the only copy.
  1. Folder with RAW and JPG, some photos rated, some rejected, default window size: no filter bar buttons overlap.
  2. *Copy to Folder* as JPG with upright (portrait) photos: they come out upright, at the size chosen.
  3. Copy a camera JPG shot in Adobe RGB as JPG: the colors match the original.
  4. Open a burst large: the strip shows, a click switches shots, the arrow keys still work.
  5. `K`, then Ctrl+Z: the other shots are rejected, then all come back.
  6. At 100%, drag to a face and press the arrow keys: the view stays on the face.
  7. Run the same JPG copy twice: the second says *already there*.
  8. Copy window at 150% scaling with JPG chosen: the Copy button stays on screen.
  9. *Rejected* filter: only rejects show; take the last one back and all photos return.
  10. Make 200 large JPGs and press Stop: the window keeps responding and no half files remain.
- [ ] **Bursts** (win-bursts PR): never run, only compiled and unit-tested. On a PC, open a burst in the loupe: the
  strip shows under the photo, a click changes shots, `K` and the button reject the rest, one Ctrl+Z brings them back.
  At 100%, drag to a face, then press the arrow keys: the face stays put, also as the sharper copy arrives.
- [ ] **First-run tips** (first-run-tips PR): only compile-checked and unit-tested on Windows. On a PC, with a
  fresh `settings.json`, open a folder: tip 1 shows; label 3 photos → tip 2; press F → tip 3; copy → gone.
  *Skip tips* and ⋯ ▸ *Show tips again* work, and the card never takes keyboard focus from the grid.
- [ ] **The v0.1.1 release zip, as downloaded.** Unzip `Winnow-0.1.1-Windows-x64.zip` from the draft release on a
  clean PC: SmartScreen warns (the app is unsigned), the app starts and opens a folder, and `Winnow.exe` →
  Properties → Details shows version 0.1.1. So far only its checksum has been checked.
- [ ] **The *Stars* filter menu:** appears once a photo is rated, and picking each choice.
- [ ] **A real touchpad swipe** in the grid and the loupe. Wheel scaling was checked with injected input only.
- [ ] **100% display scaling.** Runs so far were at 125% and 150%.
- [ ] **Everything from PRs #6 to #13** is unit-tested and compile-checked on a Mac only. On a PC: Copy to Folder
  (including a read-only photo, a full drive and a pulled card), pulling and reinserting a card while it is open
  (also under another drive letter), the thumbnail `.meta` files beside the cache, and a large folder's scan time.
- [ ] **Copy to Folder as JPG** (windows-jpeg-copy PR): which picture is used, its size, the capture details and the
  copy rules are unit-tested with a stand-in for the picture work; `Imaging/JpegRenderer.cs` and the dialog are only
  compile-checked. On a PC, with copies of real photos:
  - *RAW files* / *JPG* and the five sizes look right in the dialog, fit at 100% and 150% scaling, and are remembered
    the next time and after a restart.
  - Portrait photos (EXIF rotation 6 and 8), mirrored ones (2, 4, 5, 7) and upside down (3) come out upright, once.
  - The long side has exactly the pixels asked for, and a 3:2 RAW's preview loses its thin black bars.
  - Explorer ▸ Properties ▸ Details shows the date taken, camera, lens, exposure and place.
  - Colors match the original for sRGB, for Adobe RGB set in the camera (no profile inside), and for a file with an
    embedded profile such as Display P3.
  - HEIC (with the HEIF extension), PNG and 16-bit TIFF photos convert; a portrait HEIC is not turned twice.
  - Running the same copy twice says *already there* for every photo. This needs the Windows encoder to give the same
    bytes each time.
  - A few hundred large photos: time, memory, and *Stop*. A pulled card and a full drive stop with one reason.
  - Afterwards it never offers to delete anything from the card.
  - Choosing the originals' own folder through a mapped or `subst` drive letter is not recognized as the same folder.
    Nothing is overwritten, but the JPGs would land beside the RAWs.
- [ ] **Change-time cache key** is Mac only: on Windows, a metadata edit that keeps the modified time and size
  (exiftool -P) keeps the old cached capture time until Clear Cache.

## Working on the Windows app on a Windows PC

```powershell
winget install Microsoft.DotNet.SDK.11            # or whatever `winget search Microsoft.DotNet.SDK` shows for 11.x
git clone https://github.com/openedtools/winnow.git
cd winnow\windows
dotnet build Winnow.slnx
dotnet test  Winnow.slnx
dotnet run --project src\Winnow.App -- "C:\scratch\photos"
```

If the build or the tests fail on Windows after passing on a Mac, suspect path handling (`\` vs `/`, drive
roots), file locking, or case-insensitivity in tests first.

Name the branch for the work (`windows-<topic>`), keep commits small with a `windows:` prefix, and open a PR
against `main`. History only grows. The maintainer merges.

**Where things are:**
- All behavior and state: `src/Winnow.Core/Library.cs` (selection, cursor, labels, filters, undo, copy, delete).
  A logic bug is probably there and can be covered by a test in `tests/Winnow.Core.Tests`; write the failing test first.
- Window, keys and state → UI refresh: `src/Winnow.App/MainWindow.cs` (`OnPreviewKeyDown`, `UpdateChrome`).
- Hand-drawn grid, hit-testing, drag-out: `src/Winnow.App/Controls/PhotoGrid.cs`. Loupe: `Controls/LoupeView.cs`.
- Decoding and caches: `src/Winnow.App/Imaging/ImagePipeline.cs`, `Imaging/ImageDecoder.cs`.
- RAW preview extraction (managed code, unit-tested): `src/Winnow.Core/RawPreview.cs`, `JpegScanner.cs`,
  `TiffReader.cs`, `ExifReader.cs`.

## Testing safely

- Work on a copy of a card's photos in a scratch folder. Delete flows run only on throwaway copies.
- After a manual run, delete the `marks.json` it wrote: `~/Library/Application Support/Winnow/` on a Mac,
  `%APPDATA%\Winnow\` on Windows. Windows UI errors are logged to `%LOCALAPPDATA%\Winnow\winnow.log`; read it before guessing.
- A request that applies to both apps goes in one issue; the PR for each platform names the other's.

## Known gaps (not bugs)

- Windows has no LibRaw: 100% zoom of a RAW shows the embedded preview, not the developed RAW. *Copy as JPG* uses the
  camera's paired JPEG or that preview, so a RAW without a big enough one comes out smaller; the result says how many.
- On Windows, a RAW with no usable embedded JPEG shows a grey placeholder unless Microsoft's *Raw Image Extension*
  is installed; HEIC needs the *HEIF Image Extensions*.
- Windows is dark theme only, with no installer. The Windows app isn't code-signed yet.
- Windows memory on a big folder: a cold first pass over 3,152 photos settles around 1.6 GB of private bytes,
  0.55 GB with a warm thumbnail cache. Most of it is native memory from RAW preview extraction and large JPEG
  decodes; `GCConserveMemory`, fewer decode threads and a heap cap were measured and none was a clear win.
- macOS thumbnail memory was measured fine: 3,000 photos settle around 360 MB cold, 100 to 200 MB warm.
