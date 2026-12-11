# Command line

```sh
dist/Receipts.app/Contents/MacOS/Receipts --today
dist/Receipts.app/Contents/MacOS/Receipts --date=2026-09-25 --markdown
dist/Receipts.app/Contents/MacOS/Receipts --from=2026-09-21 --to=2026-09-26
dist/Receipts.app/Contents/MacOS/Receipts --today --pdf=day.pdf
dist/Receipts.app/Contents/MacOS/Receipts --demo --today
```

With no day flags, Receipts opens as a menu bar app. `--markdown` or `--pdf=PATH` with no date writes today instead of opening the app. The CLI skips history files not modified since the first requested day, so recent days export quickly. `--history=PATH` isolates an alternate Claude projects folder for testing. No shell profile or global CLI installation is needed.
