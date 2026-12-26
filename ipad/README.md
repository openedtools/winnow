# Winnow for iPad and iPhone

The same engine as the Mac app (`Sources/WinnowCore`, compiled into this app as is) with screens made for touch:

- **Open a card:** plug in a USB-C card reader, tap *Open a Card or Folder*, and pick the card in Files.
  Picked folders are remembered as bookmarks on the welcome screen.
- **Cull:** tap a photo, then swipe left and right. Tap a color (or press 1–8 on a keyboard) and Winnow moves to
  the next photo. Pinch or double-tap a spot to check focus there, swipe down or tap the grid button to go back.
- **Bursts:** three or more shots taken within a second of each other show as a strip under the photo. Tap one to see
  it; zoomed in, the same spot stays on screen, to compare focus. *Keep This, Reject N* rejects the others that have
  no marks yet (one Undo), and the next color you give moves past them. Not on an iPhone on its side: no room.
- **Keyboard:** left and right arrows move between photos, on one photo and in the grid, where up and down move by a
  row. Space or Return opens the photo with the white frame, Space or Esc goes back. 1–8 label, 0 clears, X or \` (left of 1) rejects,
  Z zooms, F and U filter, ? lists every key. With a keyboard attached, a keyboard button opens that list too. Zoomed in, keys keep the zoom and the spot from photo to photo.
- **Several at once:** *Select*, tap photos (press and hold one for *Select to Here*), or with a keyboard Shift-click the
  first and Shift-click the last. If you moved to a photo with the arrows or opened it, one Shift-click selects from there. Then a color, stars, reject,
  *Delete* or Copy for all of them. A photo a filter hides is let go, so only what is on screen is ever marked or copied.
- **Filter** by labeled, color or stars. The viewer shows shutter speed, aperture, ISO and focal length.
- **First-run tips:** the Mac's three (`TipGuide`), worded for touch. *Options ▸ Show Tips Again* repeats them.
- **Labels** go in XMP sidecars next to each photo on the card, so the Mac app, Lightroom and Bridge see them.
- **From Camera:** take photos straight from a Sony camera over Wi-Fi, no Sony app (see below).
- **Photos on This iPhone (or iPad):** the device's own photo library (`PhotosLibrary.swift`), with chips for RAW, All,
  Screenshots and Rejected. It opens on RAW when there are any. Mark with the same bar; marks stay in Winnow
  (`photos-marks.json`), since Photos has no place for them. *Delete N Rejected* and the trash button go through iOS's
  own question, into Recently Deleted. RAW comes from the album iOS keeps (`smartAlbumRAW`): asking each photo for its
  file types is slow in a big library. A RAW and JPG shot together are one photo there, and go together.
  *Select* and Shift-click work here too, to delete many at once; screenshots also have *Select All*.
  *Taken Together* shows photos taken within 3 seconds of each other (`TakenTogether.swift`), with a strip of that moment
  under the large photo. *Keep This, Reject N* (K) rejects the others that have no marks yet and goes to the next moment.
  *Reject Both* or *Reject All N* (Shift with X or \`) rejects the ones without marks, this photo too. Bursts on a card have it as well.
  Once something is marked, a second row of chips shows only your colors (several at once), stars or rejects, with Undo
  and *Clear* beside them: rejects, colors and stars, or all marks at once, never the photos. With colors or stars picked
  out, Clear is only for the photos shown. A card has the same under *Options ▸ Clear Marks*, for the whole folder.
  *Go On Where You Left Off* opens the photo looked at last time, or the next older one if it was deleted.
  Arrows, Space, Return, Esc, 1–8, X or \`, Z and ⌘Z work here as they do on a card. Zoomed in, the arrow keys stay on the same
  spot from photo to photo, as on the Mac.
- **Copy:** filter to your picks, then *Copy*. Choose the RAW files exactly as shot, or a JPG of each at 1080, 2048,
  3000 or 4096 pixels on the long side, or full size. They go to the device (Files ▸ On My iPhone or iPad ▸ Winnow)
  or any folder in Files. JPGs made on the device get their own folder, never beside the originals.
- **Save to Photos and Share:** on the same *Copy* sheet, for everything shown, or for one photo from the button in
  the viewer. This asks only to add to Photos. The files are made in a temporary
  folder first by the same copy job (`Outbox.swift`), without labels files or a RAW's paired JPG. Saving the same
  photo twice adds it twice: with add-only access Winnow can't tell it is already there.
- **Delete:** the trash button on one photo, *Select* for several, or *Options ▸ Delete Rejected*. Winnow always asks
  first (`DeleteFlow.swift`), and a RAW takes its paired JPG and labels file with it. iOS has no Trash on a memory card,
  so it is for good. Not possible while photos are being copied.
- **Thumbnail size:** five steps, by pinching the grid or from *Options*; an iPhone also has − and + at the bottom,
  from five photos across to one.

## Where the pictures come from

- **Grid and viewer:** the JPEG every camera puts inside its RAW, found by `RawPreview` (a port of the Windows app's
  reader). The RAW is not developed, so scrolling costs a few milliseconds a photo.
- **Zooming in, and JPGs larger than that preview:** the RAW itself, developed by Core Image. **Don't use ImageIO for
  this on iOS:** asked for the full picture of a RAW it returns the small JPEG inside, and reports the small JPEG's
  size as the photo's. The same call develops the RAW on a Mac, so a Mac test won't catch it.

## From Camera (Sony, over Wi-Fi)

On the camera, choose *Send to Smartphone ▸ Select on Smartphone* and join the network it shows (`DIRECT-…`) in the
iPad's or iPhone's Wi-Fi settings. In Winnow, *From Camera over Wi-Fi ▸ Connect* lists what the camera shares, grouped by day.
Tap a photo to see it large and swipe through the rest; mark
each one with the usual colors, stars or Reject. A color or stars picks the photo to download, a reject lets it go;
*Choose* (or the circle in the grid) picks without marking. *Full size*
brings the photo as shot; *Smaller, faster* brings the camera's own ~2 MP JPEG. *Download*, and they open like a
card: same grid, labels and Copy.

How it works (`Winnow/Camera/`, with the reading of lists and naming of files in `Sources/WinnowCore/CameraCatalog.swift`,
where `swift test` covers it):
- In that mode the camera is its own Wi-Fi network and a UPnP media server, the kind a smart TV reads from.
  Winnow fetches its description (`http://192.168.122.1:64321/DmsDesc.xml`, with fallbacks), then asks its
  ContentDirectory service to *Browse* `PushRoot` (shots picked on the camera) or `PhotoRoot` (the whole card),
  walking into date folders and paging through the list.
- Each photo comes in several sizes: a thumbnail (for the picker grid), a ~2 MP preview, and the original. Winnow
  downloads the original when the camera offers it, else the largest preview.
- When the camera goes away partway through the list, Winnow keeps what came, says some photos are missing and offers
  *Try Again*. A folder it can't read costs only that folder. A download stops after two photos in a row get no answer.
- Marks made before a download are kept on the device by `CameraMarks` (`camera-marks.json`), saved at every tap, so a
  dropped connection loses nothing: reconnecting brings them back and picks the keepers not yet downloaded. A
  download gives each file its marks, sidecar included. The card itself is never written to or deleted from.
- When the same photos are later opened from a card in a reader, Winnow offers to add those marks (`CardMarks.swift`).
  A pair needs the same file number and the same capture time (within 2 seconds); if the camera gives only a day, the
  same size to the byte as well. Photos already marked on the card are left alone, and one Undo takes it all back.
- The large view (`CameraViewer.swift`) shows that ~2 MP preview, never the original. It fetches the photo on screen,
  the next two and the one before, and stops requests for photos already swiped past.
- Only unicast: the camera's known address, the Wi-Fi's router address, and one SSDP question sent straight to
  each (no multicast, so no special Apple entitlement). The session refuses cellular data. Nothing goes to the internet.
- Downloads go to the app's own folder (`Application Support/Camera Downloads/<model> <date>`), written whole and
  never overwriting: a repeat of the same photo is skipped (by size, or by its bytes when the camera gives no size).
  The welcome screen lists these folders from disk (the app's own folder moves when it updates, so they are not
  kept as Recent bookmarks); press and hold one to delete it. *Copy* then puts picks in Files as usual.
- *Details* (in the ⋯ menu) shows everything the camera answered, with a Share button, for anything unexpected.

What the a7 II actually does: **not yet checked on the camera** (expected: JPEGs in full size, RAW files only as
previews).

Simulator testing without a camera: debug builds also try the address in the `WINNOW_CAMERA_HOST` environment
variable (`SIMCTL_CHILD_WINNOW_CAMERA_HOST=127.0.0.1 xcrun simctl launch …`) against a stand-in server on port 64321.

## Build

```bash
cd ipad && xcodegen && open Winnow.xcodeproj
```

TestFlight: `ipad/scripts/testflight.sh` (account details stay outside the repo; see the top of the script).
