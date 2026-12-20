# Winnow for iPad and iPhone

The same engine as the Mac app (`Sources/WinnowCore`, compiled into this app as is) with screens made for touch:

- **Open a card:** plug in a USB-C card reader, tap *Open a Card or Folder*, and pick the card in Files.
  Picked folders are remembered as bookmarks on the welcome screen.
- **Cull:** tap a photo, then swipe left and right. Tap a color (or press 1–8 on a keyboard) and Winnow moves to
  the next photo. Pinch or double-tap to check focus, swipe down or tap the grid button to go back.
- **Labels** go in XMP sidecars next to each photo on the card, so the Mac app, Lightroom and Bridge see them.
- **From Camera:** take photos straight from a Sony camera over Wi-Fi, no Sony app (see below).
- **Copy:** filter to your picks, then *Copy* to the iPad (Files ▸ On My iPad ▸ Winnow) or any folder in Files.

## From Camera (Sony, over Wi-Fi)

On the camera, choose *Send to Smartphone ▸ Select on Smartphone* and join the network it shows (`DIRECT-…`) in the
iPad's or iPhone's Wi-Fi settings. In Winnow, *From Camera over Wi-Fi ▸ Connect* lists what the camera shares, grouped by day.
Pick photos, *Download*, and they open like a card: same grid, labels and Copy.

How it works (`Winnow/Camera/`):
- In that mode the camera is its own Wi-Fi network and a UPnP media server, the kind a smart TV reads from.
  Winnow fetches its description (`http://192.168.122.1:64321/DmsDesc.xml`, with fallbacks), then asks its
  ContentDirectory service to *Browse* `PushRoot` (shots picked on the camera) or `PhotoRoot` (the whole card),
  walking into date folders and paging through the list.
- Each photo comes in several sizes: a thumbnail (for the picker grid), a ~2 MP preview, and the original. Winnow
  downloads the original when the camera offers it, else the largest preview.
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
