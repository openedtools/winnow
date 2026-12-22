# Contributing to Winnow

Thanks for helping. Winnow is a small, fast, native photo culler; the bar for a change is that it keeps
culling quick and keeps photographers' files safe.

## Ground rules

1. **Never modify or move originals.** Dragging and exporting always copy. Deleting happens only through
   the confirmed delete flow (`DeleteFlow` / `CardCleaner`) and defaults to the Trash.
2. **Never overwrite files you didn't create.** Existing XMP sidecars are edited in place so Lightroom
   develop settings survive (see `XMPSidecarTests`).
3. **Speed is a feature.** Nothing slow on the main thread; scrolling a 5,000-photo card must stay smooth.
   The grid is custom-drawn on purpose.
4. **Don't read folders speculatively.** macOS shows permission prompts for Documents, Desktop,
   Downloads and removable volumes. Read a folder only when the user opens or expands it.

## Getting set up

Requires macOS 14+ and the Swift 6 toolchain (Xcode 16 or newer).

```bash
swift build               # compile
swift test                # run the unit tests
./scripts/build-app.sh    # build/Winnow.app (ad-hoc signed)
```

## Testing

- Add or update tests for any behavior change. Tests live in `Tests/WinnowTests` and use temporary
  folders only (`TempDirTestCase`, `RealFilesTestCase`); they never touch your real marks database or
  photos.
- **Never test against a camera card or your only copy of a shoot.** Work on copies.
- Anything involving drag and drop, the open panel or window layout needs a manual check in the real app;
  say in the pull request what you tried.

## Pull requests

- Keep them focused; one change per PR.
- Describe what you changed and why, and how you verified it.
- Match the surrounding code style. No new dependencies without discussion.

## Reporting bugs

Open an issue with your macOS version, the camera/RAW format involved, and the steps to reproduce.
Please don't attach photos you don't have the right to share.

## Windows and other platforms

The Windows version lives in [`windows/`](windows/) (C#, .NET 11, WPF). The shared contract between
platforms is the behavior in the README: the keyboard shortcuts, the XMP sidecar format (`xmp:Label`,
`xmp:Rating`), and the copy-never-move rules. When the two apps disagree, the macOS app is the reference.
All logic goes in `windows/src/Winnow.Core` (cross-platform, unit-tested); `Winnow.App` is UI only.
For anything else (Linux, say), open an issue first so we can agree on the approach.

## Making a release

Push a version tag and [`.github/workflows/release.yml`](.github/workflows/release.yml) tests and builds the Windows app
and starts a **draft** GitHub release with it. Then, on a Mac with an Apple Developer ID certificate in its keychain,
`scripts/notarize-release.sh` tests, builds, signs and notarizes the Mac app and adds it to the draft, with SHA-256
checksums for both. Nothing is public until you press *Publish release*, and that waits until both downloads are there.

```bash
git tag -a v0.1.0 -m "Winnow 0.1.0" && git push origin v0.1.0
# when the draft exists, with the tag checked out:
./scripts/notarize-release.sh 0.1.0
```

The Mac part runs on the maintainer's Mac so the signing key never goes to GitHub. To try it without a release, add
`--check`; to try only the packaging, `./scripts/package-mac.sh 0.1.0`. Windows signing needs its own certificate.

## License

By contributing you agree that your work is released under the [MIT License](LICENSE).
