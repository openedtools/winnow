# Winnow

A RAW photo culler. The native macOS app is a Swift package in `Sources/Winnow`, and it is the reference for behavior. The Windows app is C# and .NET 11 WPF in `windows/`: logic in `windows/src/Winnow.Core` (unit-tested), UI only in `windows/src/Winnow.App`.

The ground rules, build and test commands live in `CONTRIBUTING.md`; read it before your first change. Where things stand, what is not yet verified, and how to work on the Windows app on a Windows PC: `HANDOFF.md`.

## Shipping
- One focused branch per change, and a PR against `main`. History only grows: new commits and ordinary pushes.
- A change done means `swift test` passes, and for anything under `windows/`, `dotnet test windows/Winnow.slnx` passes too. CI runs both on every PR.
- A behavior change on one platform names the matching change on the other in the PR, or says why there is none.
- Merging, tagging, publishing a release, and changing the repo's visibility or license happen only on the maintainer's explicit word.

## Testing safely
- Work on copies of RAW files in a scratch folder. A test that needs a memory card uses a throwaway copy, never a real card.
- Unit tests keep marks out of the user's real data: Swift tests set `MarkStore.directoryOverride`, and .NET tests pass a directory to `MarkStore`.
- After a manual run, delete the `marks.json` it wrote: `~/Library/Application Support/Winnow/` on a Mac, `%APPDATA%\Winnow\` on Windows.

## .NET on a Mac
Homebrew's .NET needs this before any `dotnet` command:
`export DOTNET_ROOT="/opt/homebrew/opt/dotnet/libexec" DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1`

## Agent skills

### Issue tracker

Issues and specs live in this repo's GitHub Issues, used through the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five default labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repo root, created when terms or decisions get settled. See `docs/agents/domain.md`.

## Decisions

Read the entries in `docs/decisions.md` that touch what you are changing. Before you finish, add any choice made or approach that failed: dated, why, and what not to retry.
