# Changelog

## Unreleased

- Checkup and `winnow doctor`: when macOS gives no indexing state for a disk ("unknown indexing state"), Winnow tries a search and reports what that shows, with what to do, instead of "couldn't tell"

## 0.2.0 — 2026-12-14

- Projects: a page and `winnow projects` for the build output in your projects (Flutter, Gradle, Maven, Node, Swift, Rust, CocoaPods, Python, Xcode), on any disk. Each folder is recognised by its tool's project file, one with files committed to git is left out, and release archives, dSYMs, mapping and symbol files stay. What nobody has used for two weeks is ticked; it is deleted at once, after a question that says so
- Old versions are part of Clean Up: replaced Claude Code versions, unfinished Codex installs, and old editor extensions while the editor is closed
- New look: plain surfaces and one accent instead of coloured gradients and a colour per category. On macOS 26, Liquid Glass on what floats over the content: the menu bar panel, the toolbar and sidebar, and a bar at the bottom of a page with its one action. Earlier systems get the standard materials. Orange is left for low space and for what would be lost
- New in the catalog: Chrome's on-device AI model and update downloads, Claude's virtual machine (only while Claude is closed), the Dart analysis cache, Cursor, Windsurf and Kiro caches, Gradle versions, Kotlin/Native, Cypress, Deno, Corepack, Prisma, node-gyp, Poetry, pre-commit, Coursier, Composer, golangci-lint and Bazelisk
- The uv cache is measured where uv keeps it, `~/.cache/uv`; it used to be missed
- `winnow targets` lists what was found on this Mac too: app caches, old versions and backups, not only the fixed catalog
- The total no longer says it "stays freed": part of it is made or downloaded again as you work. The Overview says what freeing all of it takes, and how much Clean Up takes by itself
- Checkup and `winnow doctor` ask launchd whether a system item is loaded, and leave `launchctl bootout` out of the command when it isn't: it failed with "Boot-out failed: 3: No such process" although the removal had worked. They also no longer say launchd keeps retrying an item it doesn't hold
- Return no longer confirms a clean-up; only a click on the button does, as in the single-item question
- Clean Up says how far it has got: the item being measured with a progress bar, then the space the disk has given back so far
- The clean-up's result shows the disk before and after, with what came back, and the largest items that went
- Clean Up sheet: what removing an *Only if you say so* item means is behind an info button instead of unfolding under the row, so switching items on no longer pushes the buttons off the screen
- Caches on another disk (a Flutter SDK on an external drive, say) are no longer counted or cleaned: they went to that disk's own Trash, which Winnow doesn't empty, so the promised space never appeared. They are named instead, under the total in `winnow targets` and in the Overview's More…
- `winnow doctor` is short by default: one line per finding, one `fix:` line per command; `--explain` brings back the reasons and what each command does
- `winnow targets` puts each refill reading and each tool-only item on one line, leaves out places where nothing came back unless `--explain` is given, and says the rest in fewer words; so does `winnow space`

## 0.1.0 — 2026-12-04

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
- Leftovers also found by folder name for Electron apps: only a folder holding a Chromium profile, only when no installed app's name, executable or identifier matches, and only ever as possible
- Launch agents in `~/Library/LaunchAgents` whose program is gone are listed with the leftovers; system ones in `/Library` appear in `winnow doctor` with the command to remove them
- Leftovers under 10 MB are folded away: one counted row in the window, a count and `--all` in `winnow leftovers`; launch agents always show
- Window panes read faster: an item's details put each answer's first sentence beside its label with the reasons smaller beneath, and Large Folders says in one line what it does, with the longer notes as tooltips
- The menu bar panel is quieter: free space and its bar, the clean-up figure with one line naming its parts; used/total and each part's size are tooltips
- The Clean Up sheet is a compact list: one line per group with a coloured dot and a short note, the items behind *Only if you say so* as plain rows, and it fits the window without scrolling
- An item's details no longer repeat themselves: how it comes back and whether it refills are the tiles, with the full sentence on hover; More… keeps what deleting it means and, for leftovers, how sure Winnow is
- The overview is shorter: the breakdown names the three largest items and counts the rest, "Since your last clean-up" is one line per place, and the notes under More… are a sentence each
- Large Folders is a plain sorted list: no bar under each folder or under the total, no repeated "over 1 GB" heading
- After a clean-up, what stayed behind is listed six lines at most, the rest counted with the full list on hover
- README screenshots, drawn by the snapshot harness's new demo mode (`WINNOW_SNAPSHOT_DEMO`) from invented figures, so nothing from the Mac that drew them is shown
- The doctor reports each volume once (`mdutil` lists the data volume twice on macOS 26)
- A target that is a single file (a launch agent, a `.binarycookies` file) is measured instead of read as zero
- Checkup pane in the window: `winnow doctor`'s checks (free space, Spotlight, background items, home-folder project files) as one line each, problems first; reasons and the commands to copy fold out, none are run
- `winnow doctor` flags project files in the home folder (`package.json`, `node_modules`, lockfiles, virtual environments, `Podfile`) and explains npm's walk-up
