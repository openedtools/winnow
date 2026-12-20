# Shared test fixtures

Cases that the Mac tests (`swift test`) and the Windows tests (`dotnet test windows/Winnow.slnx`) both run, so the two apps can't drift apart on the rules that touch a photographer's files. A new case goes here once and is checked on both platforms.

- `xmp/read/`: sidecars as other apps write them. `cases.json` gives the label and rating each must read as (`null` = none).
- `xmp/write/`: label changes applied to a starting sidecar (or to none). `cases.json` gives the label and rating it must read back as, whether the file should exist after, and text that must survive the edit (another app's develop settings). A `start` of `"@winnow-made-red"` means a sidecar Winnow itself wrote with a red label.
- `labels.json`: every XMP label name Winnow accepts (Winnow's own and Adobe Bridge's defaults), and what it maps to.
- `tips.json`: the first-run tips' rules. `next` gives the step each event leads to (`labeled:N` = a label changed and N photos now have one); `visible` gives which tip shows for a step, whether photos are open and how many are labeled (`null` = none).
