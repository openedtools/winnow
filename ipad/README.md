# Winnow for iPad and iPhone

The same engine as the Mac app (`Sources/WinnowCore`, compiled into this app as is) with screens made for touch:

- **Open a card:** plug in a USB-C card reader, tap *Open a Card or Folder*, and pick the card in Files.
  Picked folders are remembered as bookmarks on the welcome screen.
- **Cull:** tap a photo, then swipe left and right. Tap a color (or press 1–8 on a keyboard) and Winnow moves to
  the next photo. Pinch or double-tap to check focus, swipe down or tap the grid button to go back.
- **Labels** go in XMP sidecars next to each photo on the card, so the Mac app, Lightroom and Bridge see them.
- **Copy:** filter to your picks, then *Copy*. Choose the RAW files exactly as shot, or a JPG of each at 1080, 2048,
  3000 or 4096 pixels on the long side, or full size. They go to the device (Files ▸ On My iPhone or iPad ▸ Winnow)
  or any folder in Files. JPGs made on the device get their own folder, never beside the originals.
- **Thumbnail size:** five steps, by pinching the grid or from *Options*; an iPhone also has − and + at the bottom,
  from five photos across to one.

## Where the pictures come from

- **Grid and viewer:** the JPEG every camera puts inside its RAW, found by `RawPreview` (a port of the Windows app's
  reader). The RAW is not developed, so scrolling costs a few milliseconds a photo.
- **Zooming in, and JPGs larger than that preview:** the RAW itself, developed by Core Image. **Don't use ImageIO for
  this on iOS:** asked for the full picture of a RAW it returns the small JPEG inside, and reports the small JPEG's
  size as the photo's. The same call develops the RAW on a Mac, so a Mac test won't catch it.

## Build

```bash
cd ipad && xcodegen && open Winnow.xcodeproj
```

TestFlight: `ipad/scripts/testflight.sh` (account details stay outside the repo; see the top of the script).
