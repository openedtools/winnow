# Decisions

Choices made in this project, newest first. Read the entries that touch what you are changing. Lessons that would help other projects go in the shared lessons note instead.

Add an entry when a choice is made or an approach fails:

```

## 2026-12-23: The iPhone's own photo library gets its own screen, not a folder
Why: asked for by the owner, to cull the RAW photos already on the phone. Apple gives out photos as library items, not files, so making them look like a folder would mean copying each one out first. The screen reuses the mark bar and the mark rules. Deleting always goes through iOS's own question and lands in Recently Deleted, so unlike a card it can be taken back. Full access is asked for only when this screen is opened; Save to Photos still asks for adding only. No Mac or Windows match: there the Photos library isn't a place Winnow opens.

## 2026-12-13: Fresh repo with rewritten history
Why: every commit now uses the no-reply identity. The old repo is kept, private, as `winnow-archive`.
Don't retry: pushing branches or commits from before 2026-12-13. They carry the old author details.

## 2026-12-09: Leave Windows memory settings as they are
Why: on 3,152 photos, none of the candidates (GC conserve memory, fewer decode threads, a heap cap) was a clear win. The memory is native, from the cold preview path. Numbers in `windows/HANDOFF.md`.
Don't retry: GC tuning for this, without a new measurement first.
