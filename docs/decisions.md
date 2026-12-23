# Decisions

Choices made in this project, newest first. Read the entries that touch what you are changing. Lessons that would help other projects go in the shared lessons note instead.

Add an entry when a choice is made or an approach fails:

```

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
