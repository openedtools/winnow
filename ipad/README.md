# Winnow for iPad

The same engine as the Mac app (`Sources/WinnowCore`, compiled into this app as is) with screens made for touch:

- **Open a card:** plug in a USB-C card reader, tap *Open a Card or Folder*, and pick the card in Files.
  Picked folders are remembered as bookmarks on the welcome screen.
- **Cull:** tap a photo, then swipe left and right. Tap a color (or press 1–8 on a keyboard) and Winnow moves to
  the next photo. Pinch or double-tap to check focus, swipe down or tap the grid button to go back.
- **Labels** go in XMP sidecars next to each photo on the card, so the Mac app, Lightroom and Bridge see them.
- **Copy:** filter to your picks, then *Copy* to the iPad (Files ▸ On My iPad ▸ Winnow) or any folder in Files.

## Build

```bash
cd ipad && xcodegen && open Winnow.xcodeproj
```

TestFlight: `ipad/scripts/testflight.sh` (account details stay outside the repo; see the top of the script).
