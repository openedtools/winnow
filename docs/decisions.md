# Decisions

Choices made in this project, newest first. Read the entries that touch what you are changing. Lessons that would help other projects go in the shared lessons note instead.

Add an entry when a choice is made or an approach fails:

```

## 2026-12-26: The site says "coming soon to the App Store", not "with Apple for review"
Why: the iPhone and iPad app has not been submitted yet, and the site only says what is true. No App Store badge until there is a page to link to. The places to change on launch day are named in a comment at the top of `site/index.html`.

## 2026-12-23: A new JPG never shares a name with another photo's files
Why: `DSC00001.jpg` made beside another shoot's `DSC00001.ARW` wrote its marks into that photo's `DSC00001.xmp`, and the next scan took the two for a pair. The JPG is now called `DSC00001-1.jpg`. This also happens beside your own copied RAW of the same photo, on purpose: telling them apart isn't worth the risk.
Don't retry: leaving the name and skipping the marks. The JPG would still pair with the other RAW, and deleting one would delete both.

## 2026-12-23: A color takes a reject back, and rejects get their own filter
Why: asked for by the owner. Stars already did it; a color means keeping just as much. The same color pressed on a rejected photo takes the reject back and leaves the color. *Rejected* shows only the rejects, and on iPhone and iPad the button to delete them all sits under them. Same rule and filter on the Mac, Windows, iPhone and iPad.

## 2026-12-23: ` rejects too, and X stays
Why: the owner wanted reject beside the number keys. It is left of 1 on US keyboards; many others have § there, which works as well (not on Windows). On iPhone and iPad the key comes with the hardware keyboard work.

## 2026-12-13: Fresh repo with rewritten history
Why: every commit now uses the no-reply identity. The old repo is kept, private, as `winnow-archive`.
Don't retry: pushing branches or commits from before 2026-12-13. They carry the old author details.

## 2026-12-09: Leave Windows memory settings as they are
Why: on 3,152 photos, none of the candidates (GC conserve memory, fewer decode threads, a heap cap) was a clear win. The memory is native, from the cold preview path. Numbers in `windows/HANDOFF.md`.
Don't retry: GC tuning for this, without a new measurement first.
