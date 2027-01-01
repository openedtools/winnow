# Decisions

Choices made in this project, newest first. Read the entries that touch what you are changing. Lessons that would help other projects go in the shared lessons note instead.

Add an entry when a choice is made or an approach fails:

```

## 2027-01-01: RAW photos of 40 megapixels and up stay out of Winnow's own delete on iPhone and iPad
Why: developers report on Apple's forum (thread 806349) that one 48 MP Apple RAW photo in a delete can keep iOS from ever asking, and that later deletes then hang too. One of them, on iOS 27.0, says until a restart. Apple support knows of the fault (FB18720533) and has no workaround to recommend. It fits what the owner sees on an iPhone 16 Pro Max, but is not proven there. The other photos are deleted as usual; the big ones are offered the "Winnow Rejects" album, and Photos deletes them. No Mac or Windows match: the photo library is only on iPhone and iPad. Chosen by Claude.
Don't retry: reproducing it in the simulator with a made-up 48 MP DNG without a preview. iOS 26.5 asks as it should there.

## 2026-12-28: When iOS never asks about a photo delete, the rejects can go in an album
Why: on a real iPhone (iOS 27.2) the question still never appears. It is asked by iOS's own photo service (`assetsd`, shown by the Home Screen process), so a stuck one outlives closing Winnow and updating it. What first jams it on that phone is not known; iOS 27.3 in the simulator asks as it should. After 12 seconds of silence Winnow says so. The next time it is opened, Delete offers "Ask Again" or "Put in an Album" ("Winnow Rejects"), and Photos deletes from there with its own question. Tested with iOS's question helper frozen. No Mac or Windows match: the photo library is only on iPhone and iPad. Chosen by Claude.
Don't retry: making the album, or trying the delete again, in the same run of Winnow. Photos takes one change at a time from an app, so everything after a stuck delete waits behind it and never reaches iOS. And don't tell people that reopening Winnow fixes the question: it doesn't.

## 2026-12-26: The photo library filters by color, and marks can be cleared all at once
Why: asked for by the owner. Colors could be given there but not picked out again. The marks get a row of their own, because behind the other chips nobody would find them. Clearing asks first, is one Undo and never touches a photo. With colors or stars picked out it clears only what is shown. Not on the Mac or Windows: there Select All and the clear keys (0, Alt or Option with 0, X with only rejects showing) do it.

## 2026-12-24: Reject a whole moment or burst, and a list of keys on iPhone and iPad
Why: asked for by the owner. Often none of the near copies is worth keeping. It rejects only photos without marks, as one step to undo, and the button says so ("Reject 2 Unmarked") when some stay. Shift with the reject key, on every platform. The Mac and Windows already listed their keys under ?; iPhone and iPad now do too, and show them only with a keyboard attached.

## 2026-12-24: "Taken Together" on iPhone and iPad goes by time, 3 seconds from one photo to the next
Why: near copies fill a phone's library, and the owner likes Winnow most for cleaning that up. It never looks at the pictures, so it only puts photos side by side: all of a moment's photos show in a strip, and "Keep This, Reject N" marks the unmarked others as one step to undo. Nothing is deleted without iOS's own question. Longer than 3 seconds joins different scenes. Screenshots are left out. The burst rule for cards (three or more within a second) stays as it is. Chosen by Claude.
Don't retry: leaving screenshots out in the Photos search itself (`(mediaSubtypes & x) == 0`). It finds no photos at all; ask each photo instead.

## 2026-12-24: The photo library offers to go on where you left off, and Select All only for screenshots
Why: a big library takes more than one sitting. It is an offer, so the library still opens on the newest photos. If that photo was deleted, it goes to the next older one. Select All stays out of the other filters: those photos deserve a look first. No Mac or Windows match: the photo library is only on iPhone and iPad. Chosen by Claude.

## 2026-12-23: A new JPG never shares a name with another photo's files
Why: `DSC00001.jpg` made beside another shoot's `DSC00001.ARW` wrote its marks into that photo's `DSC00001.xmp`, and the next scan took the two for a pair. The JPG is now called `DSC00001-1.jpg`. This also happens beside your own copied RAW of the same photo, on purpose: telling them apart isn't worth the risk.
Don't retry: leaving the name and skipping the marks. The JPG would still pair with the other RAW, and deleting one would delete both.

## 2026-12-23: A Shift-click starts from the white frame, if you put it there
Why: the owner didn't expect to need a Shift-click just to mark the start. After the arrow keys or opening a photo, one Shift-click selects from that photo. The frame sits on the first photo by itself, and moves by itself after a delete or a new filter; from there a Shift-click still picks one photo, so nothing unmeant is selected right before a delete. Replaces "never starts from the white frame" below.

## 2026-12-23: Shift-click selects a range on iPhone and iPad
Why: asked for by the owner, to delete many photos at once. A plain click opens a photo there, so the first Shift-click picks that photo and starts selecting, and the next one picks everything between. It never starts from the white frame: that could pick photos nobody meant, right before a delete. The photo library keeps picks by Photos' own ids, because places shift when the library changes. The Mac and Windows already had Shift-click.

## 2026-12-23: A color takes a reject back, and rejects get their own filter
Why: asked for by the owner. Stars already did it; a color means keeping just as much. The same color pressed on a rejected photo takes the reject back and leaves the color. *Rejected* shows only the rejects, and on iPhone and iPad the button to delete them all sits under them. Same rule and filter on the Mac, Windows, iPhone and iPad.

## 2026-12-23: ` rejects too, and X stays
Why: the owner wanted reject beside the number keys. It is left of 1 on US keyboards; many others have § there, which works as well (not on Windows).

## 2026-12-23: On a card, keys keep the zoom from photo to photo
Why: the owner compares neighbors before choosing, and those are not always a burst. The Mac always keeps it. A tapped color still starts the next photo whole outside a burst, since fingers can't swipe on while zoomed in.

## 2026-12-23: Arrow keys on iPad go through a UIKeyCommand that asks to go first
Why: on a real iPad with a keyboard, left and right did nothing on a photo shown large, though the same SwiftUI shortcuts worked in the iPhone simulator. The likely cause is iPadOS using arrows to move its own focus; `wantsPriorityOverSystemBehavior` is UIKit's setting for that and SwiftUI has none. Confirmed on a real iPad the same day. The Wi-Fi camera viewer uses it too.

## 2026-12-23: The photo library has the same keys as a card
Why: asked for by the owner, to go back and forth between neighbors with a keyboard before choosing. The grid had no keys at all, and one photo had only left and right. The row rule for up and down moved to `GridMath`, shared with the Mac's grid. The Wi-Fi camera grid still has no arrow keys. Zoomed in, keys keep the zoom and the spot, as on the Mac, to compare the same detail; a tapped color or a swipe starts the next photo whole.

## 2026-12-23: A photo library delete stops waiting after 12 seconds without iOS's question
Why: on a real iPhone a second batch of 60 got no question and no answer, and the button stayed gray for good. Winnow now says so and gives the button back. iOS can't be told to drop the first request, so its question may still come later, and a second try can bring the same question twice; answering both is safe. The cause inside iOS is not known. The same picture was made in the simulator by freezing iOS's question helper, and by a first delete right after the simulator started, which took about 30 seconds.

## 2026-12-23: The iPhone's own photo library gets its own screen, not a folder
Why: asked for by the owner, to cull the RAW photos already on the phone. Apple gives out photos as library items, not files, so making them look like a folder would mean copying each one out first. The screen reuses the mark bar and the mark rules. Deleting always goes through iOS's own question and lands in Recently Deleted, so unlike a card it can be taken back. Full access is asked for only when this screen is opened; Save to Photos still asks for adding only. No Mac or Windows match: there the Photos library isn't a place Winnow opens.

## 2026-12-22: A "Bursts" filter that empties as you decide
Why: the bursts of a shoot are the work, and they were spread among the single photos. The filter shows only bursts still to be decided (more than one shot not rejected, and one of them unmarked); keeping a shot brings up the next burst, and after the last one the filter turns itself off. It never offers "Delete N": those are photos not looked at yet. Chosen by Claude, as a prototype.

## 2026-12-22: Bursts point out the sharp shots, and only point
Why: choosing between near copies is the slowest part of culling. Winnow compares the shots of one burst with each other and puts a sign on the clearly sharper ones, all of them rather than one winner, because several are often equally sharp. It never marks, sorts or hides a photo by it: a sharp background can hide a missed face. It says nothing when the shots are about the same, or when a burst is longer than 60 (a timelapse).
Measured on 24 stock photos with added blur: a blur of 1 pixel at 12 megapixels scores half or less, moving the frame or half a stop of light changes the score by at most half, so the line is drawn at 1.6 times. Heavy grain still works; at extreme grain it misses some and stays quiet. Not yet tried on real RAW bursts. Chosen by Claude, as a prototype.
Don't retry: naming one sharpest shot against the middle score. It said nothing when most shots were sharp and a few were soft.

## 2026-12-13: Fresh repo with rewritten history
Why: every commit now uses the no-reply identity. The old repo is kept, private, as `winnow-archive`.
Don't retry: pushing branches or commits from before 2026-12-13. They carry the old author details.

## 2026-12-09: Leave Windows memory settings as they are
Why: on 3,152 photos, none of the candidates (GC conserve memory, fewer decode threads, a heap cap) was a clear win. The memory is native, from the cold preview path. Numbers in `windows/HANDOFF.md`.
Don't retry: GC tuning for this, without a new measurement first.
