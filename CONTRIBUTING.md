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

Releases are built by [`.github/workflows/release.yml`](.github/workflows/release.yml) from a version tag. It runs both
test suites, builds a universal macOS app and a self-contained Windows app, and attaches both (plus SHA-256 checksums)
to a **draft** GitHub release, so nothing is public until you press *Publish release*.

```bash
# bump <CFBundleShortVersionString> in Resources/Info.plist and <Version> in windows/src/Winnow.App/Winnow.App.csproj
git tag v0.1.0 && git push origin v0.1.0
```

To try the macOS packaging locally: `./scripts/package-mac.sh 0.1.0` (writes `dist/Winnow-0.1.0-macOS.zip`).
The builds GitHub makes are not notarized or code-signed. With an Apple Developer ID certificate in the keychain,
`scripts/notarize-release.sh <version>` swaps the draft's Mac download for a notarized one before it is published. It runs
on the maintainer's Mac so the signing key never goes to GitHub. Windows signing needs its own certificate.

## License

By contributing you agree that your work is released under the [MIT License](LICENSE).
