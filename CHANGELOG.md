# Changelog

## Unreleased: 0.1.0

First public version.

- Scan engine that measures reclaimable bytes (`ATTR_CMNEXT_PRIVATESIZE`), not `du`-style sizes
- Catalog of developer caches and build products, each with how it comes back
- `winnow` CLI: `space`, `targets`, `scan`, `clean`, `doctor`
- Menu bar app: free space at a glance, plus Clean Up (caches go to the Trash, then the Trash is emptied)
- Detail window, with every measured item and what removing it means
- Refill ledger: measures what comes back after a clean-up, on your own Mac
- `winnow doctor`: read-only checks of Spotlight indexing and low free space
- App caches: Chromium caches of Electron apps (verified by layout, never by name alone) and, with Full Disk Access, sandboxed apps' caches; Adobe media cache and Unity package cache in the catalog
- npx package cache, Xcode device install deltas, and old editor extension versions (VS Code, Cursor and kin; only folders the editor itself marked as replaced)
- iPhone and iPad backups: one item per device, named from the backup, never in bulk, removed only by name
- Large-folder map: `winnow map` and a Large Folders pane list the big folders Winnow can't explain, never offering them for removal
- Leftovers from removed apps: found by bundle identifier, checked against installed apps, Launch Services and `PATH`; `winnow leftovers` and a Clean Up switch that is off by default
