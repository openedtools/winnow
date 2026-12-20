# Getting started with Winnow

This guide is for anyone new to culling. You don't need to know any photo jargon to use Winnow; the words
you need are explained as they come up.

## What Winnow is for

After a shoot you might have hundreds or thousands of photos. Most are near-copies, missed focus, or closed
eyes. **Culling** means going through them quickly and picking the keepers, *before* you spend time editing.

Winnow does only that one job, and does it fast:

1. Open the folder of photos (or the camera's memory card).
2. Look at each photo and press a number key to mark the ones you like.
3. Show only the marked photos.
4. Copy them to a folder, and edit those in Lightroom, Photos, darktable or any editor you like.

Winnow **never changes or moves your original photos**. Every time it "moves" a photo somewhere, it makes a
copy.

## A few words you'll see

- **RAW file:** what many cameras save when set to RAW (for example `.ARW` on Sony, `.CR3` on Canon, `.NEF`
  on Nikon). It holds everything the sensor saw. Most programs are slow to open RAW files; Winnow is fast
  because it shows the small JPEG preview the camera already tucked inside each one. JPEG photos work too.
- **Label:** a color tag you put on a photo, like a colored sticker. Winnow has eight.
- **Rating:** zero to five stars.
- **Reject:** a mark for "this one can go".
- **Sidecar (`.xmp` file):** a tiny text file Winnow saves next to a photo with its label and rating
  (`DSC0001.ARW` gets `DSC0001.xmp`). Lightroom, Bridge, Capture One and darktable read these, so your picks
  show up there too.

## 1. Install it

Download the latest version from the [Releases page](../../../releases). Pick the file for your computer.

**On a Mac** (macOS 14 Sonoma or newer):

1. Open the downloaded `Winnow-…-macOS.zip`. You get **Winnow**.
2. Drag **Winnow** into your **Applications** folder.
3. Open it. The first time, macOS says it can't check the app, because Winnow is made by a hobbyist and isn't
   registered with Apple. Close that message, open **System Settings → Privacy & Security**, scroll down, and click
   **Open Anyway** next to the Winnow message. You only do this once.

**On Windows** (Windows 10 or 11, 64-bit):

1. Right-click the downloaded `Winnow-…-Windows-x64.zip` and choose **Extract All**.
2. Open the extracted folder and double-click **Winnow.exe**. Nothing else to install.
3. If a blue box says "Windows protected your PC", click **More info**, then **Run anyway**. You only do this
   once.

## 2. Open your photos

- Put your memory card in the computer (or copy the photos to a folder first, which is safer).
- In Winnow, click the card on the welcome screen, or use **Open Folder…** (`⌘O` on a Mac, `Ctrl+O` on
  Windows). For a card, Winnow finds the `DCIM` folder where cameras keep photos.
- Photos inside folders within that folder are hidden at first. To see them too, turn on **Include
  Subfolders** (`⇧⌘S` on a Mac, `Ctrl+Shift+S` on Windows).

Thumbnails appear almost at once. The folder list on the left works like Finder or Explorer: click any folder
to look at its photos.

The first time, three short tips appear at the bottom of the window as you go: how to label, how to see only
your picks, and how to copy them out. Choose **Got it** to move on, or **Skip tips** to hide them. To see them
again: **Help ▸ Show Tips Again** on a Mac, or the **⋯** menu ▸ **Show tips again** on Windows.

## 3. Pick your keepers

Click the first photo, then:

| Do this | Press |
|---|---|
| Look at the photo big | `Space` (press again to go back to the grid) |
| Check sharpness up close | `Z` in the big view (press again to fit) |
| Next / previous photo | the arrow keys `→` `←` |
| Mark a keeper | `1` (red). Use `2`–`8` for other colors if you want groups, like "best" and "maybe" |
| Remove a mark | press the same number again |
| Give stars | `⌥1`–`⌥5` on a Mac, `Alt+1`–`Alt+5` on Windows |
| Reject | `X` |
| Undo a mistake | `⌘Z` on a Mac, `Ctrl+Z` on Windows |

After you mark a photo, Winnow jumps to the next one on its own, so you can keep one finger on the number
keys. (Turn that off with `A`.) Press `?` at any time to see every shortcut.

A simple first system: press `1` on anything you'd show a friend, and skip everything else.

## 4. See only the keepers

- Press `F` to show only marked photos. Press `F` again to show everything.
- Press `U` to show only the photos you *haven't* marked.
- `⇧1`–`⇧8` show just one color.

## 5. Copy the keepers out

With the keepers showing, select them all (`⌘A` / `Ctrl+A`), then either:

- drag them onto a folder in Finder, Explorer, or Winnow's own folder list, or
- choose **Copy to Folder…** (`⌘E` on a Mac, `Ctrl+E` on Windows) and pick a folder.

They are copies; the originals stay where they were. If you shot RAW+JPEG, the JPEG comes along, and so do
the sidecars with your marks.

## 6. Clear the card (optional)

When your keepers are safely copied, Winnow can delete the rest from the card for you. Press `U` to show
the unmarked photos, then use the red **Delete** button. It tells you exactly what will go before it deletes,
and photos go to the Trash (or Recycle Bin) unless you choose **Delete Permanently**. Marked photos are never
offered for deletion.

## Safety tips

- **Copy your photos to the computer before culling**, especially the first few times. Then nothing you do
  on the card can lose a shoot.
- Don't format the card in the camera until your keepers are copied *and* backed up.
- Don't want `.xmp` files written to your card? Turn off **Write labels and ratings to XMP sidecar files** (in Settings on
  a Mac, in the menu on Windows). Your marks are still remembered on your computer.

## Questions

**Will my picks show in Lightroom?** Yes, when the sidecars sit next to the photos. Import the folder in
Lightroom Classic, or use *Metadata → Read Metadata from Files* if the photos are already in your catalog.

**Does Winnow edit photos?** No. It's for choosing. Edit the keepers in any editor.

**Why does the 100% view on Windows look softer?** On Windows, Winnow shows the camera's built-in preview at
full size rather than developing the RAW. It's good for checking focus but isn't the full resolution.

**Something went wrong.** Please [open an issue](../../../issues) with what you did, what you expected, your
camera model and your Mac or Windows version.
