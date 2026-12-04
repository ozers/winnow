# Contributing

Thanks for looking. Winnow deletes things on other people's Macs, so the bar
for a change is a bit higher than usual.

## The rules that matter

1. **Honest numbers.** Never show a figure that is bigger than what deleting
   something would actually free. Never show something that couldn't be read
   as zero. If the honest number is a floor, say it is a floor.
2. **The catalog is the allowlist.** A new cleanable location goes in
   `Sources/WinnowKit/Catalog/`, with who creates it, what you'd notice once
   it's gone, and the exact way to get it back. Nothing outside the catalog is
   ever removed.
3. **The safety floor only grows.** Paths in `ProtectedPaths` (Documents,
   Photos, Keychains, `.ssh`, …) are never reachable, and a test makes sure of
   that. Don't relax it. The one exception, leftover folders directly inside
   `~/Library/Application Support`, is narrow, re-checked at removal, and tested
   in `LeftoverTests`.
4. **Tools with their own bookkeeping get advice, not deletion.** Docker,
   `simctl`, `go`, `pub`: report the command, don't delete their folders.

## Working on it

```bash
swift build
swift test
Scripts/bundle.sh --open        # build and launch Winnow.app
```

You can't script the menu bar panel open, so the app comes with a snapshot
harness. It renders every screen in light and dark, with real data, to PNGs:

```bash
WINNOW_SNAPSHOT_DIR=/tmp/snaps .build/debug/WinnowApp
```

Look at the pictures before calling a UI change done.

`WINNOW_SNAPSHOT_DEMO=1` draws them with invented figures instead; that is
how the README's screenshots are made.

## Releasing

`Scripts/release.sh` builds a universal app and CLI, signs them with a
Developer ID, notarizes them and writes the zips and their checksums to
`dist/release/`. The notary credentials come from the environment; the top
of the script says which variables. Then tag the commit and attach the zips
to a GitHub release.

## Pull requests

- Keep each one to a single change, with a test when it touches WinnowKit.
- If you add a catalog target, say which tool creates it and how you checked
  that it comes back.
- Run `swift test` before you open it. CI runs it too.
