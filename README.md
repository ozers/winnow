<div align="center">

# Winnow

**A disk cleaner for macOS whose numbers you can believe.**

Winnow tells you what deleting something would *actually* free, cleans it up
in one click, and is open about what it couldn't measure.

[![CI](https://github.com/ozers/winnow/actions/workflows/ci.yml/badge.svg)](https://github.com/ozers/winnow/actions/workflows/ci.yml)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)
![Swift 6](https://img.shields.io/badge/Swift-6-orange)
[![MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

Free, no account, no telemetry. Nothing leaves your Mac.

</div>

<p align="center"><img src="docs/images/panel.png" width="340" alt="The menu bar panel: free space, what one click would clean, and the Clean Up button"> <img src="docs/images/window.png" width="560" alt="The window: free space, what can be freed and what it is made of, with every item in the sidebar"></p>
<p align="center"><sub>Drawn with invented figures: <code>WINNOW_SNAPSHOT_DEMO=1 WINNOW_SNAPSHOT_DIR=out dist/Winnow.app/Contents/MacOS/Winnow</code></sub></p>

---

## Why another cleaner?

"Free 40 GB" usually turns out to be 3 GB, because most cleaners add up
`du`-style sizes. On APFS those sizes are wrong, and always in the cleaner's
favour:

- **Clones get counted twice.** A copied file shares its blocks with the
  original, so deleting the copy frees nothing.
- **Sparse files count at their claimed size.** A 64 GB `Docker.raw` may hold 3 GB.
- **Space held by snapshots looks like yours**, but deleting the file doesn't
  free it while a snapshot still points at it.

Winnow reads `ATTR_CMNEXT_PRIVATESIZE` instead. `getattrlist(2)` documents it
as the bytes "which would be freed immediately if the file were deleted".
When the honest number and the flattering one disagree, Winnow shows the
honest one.

## What it does

- 🧮 **Measures what deleting actually frees**, not what files claim to take up.
- 🧹 **Cleans up in one click.** Caches go to the Trash, then the Trash is
  emptied, and you see both steps before anything happens.
- 🔁 **Knows what comes back.** Every item says which tool made it, how it
  comes back, and whether it fills up again within minutes. After a clean-up,
  Winnow checks that on your own Mac.
- 🛡️ **Is careful about deleting.** It removes only what you approved, checks
  each path's identity before acting on it, and never touches a set of
  protected folders.
- 🏗️ **Clears build output out of your projects.** `build`, `node_modules`,
  `.next`, `target`, `Pods`: often tens of gigabytes, in projects you haven't
  opened for months. Winnow finds what is idle, on any disk, and keeps the
  archives and debug symbols of what you shipped.
- 🧩 **Finds app caches nobody lists.** Slack, Notion, Linear, Discord, VS
  Code and every other app built on Chromium keep hundreds of megabytes of
  cache next to your sign-in and settings. Winnow tells the two apart.
- 🧳 **Finds what removed apps left behind.** Dragging an app to the Trash
  leaves its data in `~/Library`, and often a launch agent that keeps trying
  to start it. Winnow finds them by bundle identifier (or, for Electron apps,
  by name and layout) and checks that nothing still uses them before
  offering them.
- 🔍 **Checks what a cleaner can't fix.** `winnow doctor` finds a broken
  Spotlight index, a disk too full for macOS to work, system background items
  whose program is gone and project files left in your home folder, and tells
  you how to fix them.
- ⌨️ **Comes as an app and a CLI.** Both run on the same engine, so they report
  the same numbers.

## Install

Requires **macOS 14** or later, on Apple silicon or Intel.

**Download:** the [latest release](https://github.com/ozers/winnow/releases/latest)
has `Winnow-<version>.zip` (the menu bar app) and `winnow-cli-<version>.zip`
(the command-line tool), both signed with a Developer ID and notarized by
Apple. Unzip the app into `/Applications`; put `winnow` somewhere on your
`PATH`.

**From source** needs Swift 6 (Xcode 16 or later); the app needs the macOS 26
SDK, which comes with Xcode 26.

The menu bar app:

```bash
git clone https://github.com/ozers/winnow
cd winnow
Scripts/bundle.sh --open
```

The CLI:

```bash
swift build -c release
cp .build/release/winnow /usr/local/bin/
```

To clean the Trash and the protected parts of `~/Library`, Winnow needs
**Full Disk Access** (System Settings → Privacy & Security → Full Disk
Access). Without it, Winnow says what it couldn't read instead of counting it
as zero.

## The app

**The menu bar** shows your free space, using the strict figure rather than
Finder's, which also counts space macOS only *hopes* it can purge. Click it to
see:

- how full the disk is
- how much **Clean Up** would free, split by kind
- one button that opens a review. Nothing is deleted from the panel.

**The window** shows the detail. Open it from the panel or by launching
Winnow again. Every measured item is in the sidebar. Each item's page shows
its size, how it comes back and where it lives, with a button to show each
location in Finder. What you'd notice once it's gone, and how to get it back,
is under *More…*. **Large Folders** maps what Winnow can't explain, and
**Checkup** runs the same read-only checks as `winnow doctor`, with each fix
as a command to copy.

**Projects** lists what builds left in your projects and ticks the ones not
used for two weeks. See [Build output in projects](#build-output-in-projects).

**Clean Up** measures again, then asks about kinds of things, not every row:

| Switch | What it is | What you lose |
|---|---|---|
| **Caches** | refilled by their own tool, unprompted | nothing |
| **Build caches** | downloaded again at your next build | a slower next build |
| **Old versions** | a newer one has replaced them and nothing runs them | nothing |
| **Empty the Trash** | what actually frees the space | what was already in the Trash |

All four start on. Things only you can judge, such as simulator data,
virtual devices and Chrome's on-device AI model, appear under *Only if you say so*. They're never switched on
for you. The button says **Clean Up & Empty Trash** whenever emptying the
Trash is part of the click, because that part can't be undone.

## The CLI

```bash
winnow space      # free space, in the three senses macOS means it
winnow targets    # measure known developer caches and build products
winnow projects   # build output in your projects; --apply deletes the idle ones
winnow leftovers  # what removed apps left in ~/Library
winnow map        # big folders Winnow can't explain; removes nothing
winnow scan PATH  # total any directory tree
winnow clean      # preview a clean-up; --apply carries it out
winnow doctor     # check Spotlight, free space, background items, home folder; changes nothing
```

```
 13,65 GB  [yours]   Android virtual devices
  2,78 GB  [rebuild] Flutter SDK engine artifacts
  1,59 GB  [rebuild] Dart package cache
  1,08 GB  [safe]    Application caches
    557 MB [rebuild] Puppeteer browser builds

21,59 GB can be freed across 11 items.

Only their own tools can clear these safely:
  Unused Docker images, containers and build cache  docker system prune

13 locations could not be read, so the total is a floor. Full Disk Access lets Winnow see them.
```

`winnow targets --explain` adds, for each item, the tool that made it, what
you'd notice once it's gone, and the command that brings it back.

`winnow clean` only previews until you pass `--apply`, and it moves things to
the Trash unless you pass `--permanent`:

```bash
winnow clean                     # preview: things that rebuild themselves
winnow clean --include-rebuilds  # also things that cost a rebuild
winnow clean --only KEY,KEY      # exactly these (see --list-keys)
winnow clean --apply             # carry it out, to the Trash
winnow clean --apply --permanent # carry it out, deleted outright
```

No flag cleans everything. Anything only you can judge has to be named with
`--only`.

## Build output in projects

<p align="center"><img src="docs/images/projects.png" width="560" alt="The Projects page: how much build output is selected, and each project's share with a tick"></p>

```bash
winnow projects                        # list it; ● marks what is idle
winnow projects --add /Volumes/Work    # also look here from now on
winnow projects --apply                # delete the idle ones
winnow projects --only PATH --apply    # delete this one, idle or not
```

Winnow looks in the usual places in your home folder (`~/Developer`,
`~/Projects`, `~/repos` and so on), in checkouts directly in it, and in the
folders you add. Those can be on another disk; its total is kept apart from
your Mac's.

- **A name proves nothing.** `build` counts only next to a `pubspec.yaml` or a
  Gradle file, `node_modules` next to a `package.json`, `target` only with
  Cargo's or Maven's own marks inside. A folder with files committed to git is
  left out, and so is one git can't answer for.
- **Releases stay.** `flutter build` leaves the App Store archive in the same
  folder as gigabytes of object files. `.xcarchive`, `.ipa`, `.aab`, release
  `.apk`, dSYMs, `mapping.txt` and Dart symbol files are kept, because without
  them a shipped version's crash reports can't be read. Everything around them
  goes.
- **Idle** means no build, commit or checkout for 14 days, no program at work
  in the project, and, for packages, a lockfile to bring back the same ones.
  Only those are ticked for you.
- **It is deleted at once, not moved to the Trash.** A command makes it again,
  and on an external disk the Trash would keep the space. The question says
  so. Every folder is checked again right before it goes: one that a build has
  started in, or where a release has appeared, is left alone.

## Leftovers from removed apps

Dragging an app to the Trash removes the app, not what it saved: its sandbox
container, its Application Support folder, its web storage. These can be the
largest things in `~/Library` that nothing will ever read again.

```bash
winnow leftovers --explain
```

```
 443,5 MB  [possible] leftover.superhuman  (folder "Superhuman", matched by name only)  last changed 7 months ago
 136,8 MB  [possible] leftover.com.operasoftware.OperaAir  last changed 3 months ago
 109,8 MB  [possible] leftover.kiro  (folder "Kiro", matched by name only)  last changed 7 months ago
     and 9 under 10 MB, 14,4 MB together. Show them:  winnow leftovers --all
```

Leftovers under 10 MB are counted but not listed unless you pass `--all`,
and the app folds them into one row; launch agents are always listed.

A folder counts as a leftover only when every one of these is true:

- **Its name is a bundle identifier** (`com.vendor.app`), so there is
  something exact to look up. A folder just called `Slack` could belong to
  anything; see below for the one case where a plain name is enough.
- **No app with that identifier is installed**, and none it belongs to
  (`com.vendor.app.helper`). Winnow checks the app folders and asks Launch
  Services, which also knows about apps on other disks.
- **It isn't a command-line tool that's still on your `PATH`.** CLIs name
  their folders like apps do; `com.vercel.cli` holds the Vercel CLI's login.
- **It isn't Apple's.**
- **Nothing has written to it in two weeks.**

It's **likely** a leftover when nothing by the same maker is installed, and
only **possible** when something is, because makers share folders between
their apps. A shared `Group Containers` folder is never more than possible:
its name is chosen freely and needn't match any app (Shortcuts keeps its
library in `group.is.workflow.*`). In the app, the likely ones form a *Removed apps' leftovers*
switch in Clean Up, off by default. Possible ones appear one by one under
*Only if you say so*. Everything goes to the Trash.

### Folders named after the app

Electron apps (Slack, Notion, Superhuman, Kiro) name their folder in
`Application Support` after themselves, not their identifier. Winnow counts
one of those only when:

- it holds a **Chromium profile** at its top (Chromium's `Preferences`
  file), which is how Electron apps lay out their folder and nothing else
  does. A plain folder with an app-like name is left alone;
- **no installed app goes by that name**: not its file name, `CFBundleName`,
  display name or executable, nor any word of its identifier
  (`com.electron.realtimeboard` is Miro), nor a command on your `PATH`. Case,
  spaces and punctuation are ignored, and a prefix either way counts as a
  match (`Docker Desktop` is Docker's), so a near miss keeps the folder off
  the list rather than putting it on;
- it's not Apple's, not a link, and quiet for two weeks, as above.

A name is a weaker tie than an identifier, so these are only ever
**possible**: shown one by one, never switched on in bulk.

### Launch agents whose program is gone

An app that starts something at login leaves a property list in
`~/Library/LaunchAgents`, and launchd keeps trying to start it after the app
is gone. When the program it names is an absolute path with nothing there
(and not on a disk under `/Volumes`, which may just be unplugged), the agent
is listed with the leftovers, as possible. It frees almost no space; it stops
something that runs. Items in `/Library` need an administrator, so
`winnow doctor` lists them with the command to run instead.

### Where Winnow looks

`Application Support`, `Containers`, `Group Containers`,
`HTTPStorages` and `WebKit` under `~/Library`. Caches, logs and saved window
state are already covered by their own catalog targets. Preferences are left
alone, because a plist frees almost nothing. Containers can only be read with
Full Disk Access; without it Winnow skips them and says so.

`~/Library/Application Support` is otherwise one of the never-deleted
folders. The exception is a single level deep: a folder directly inside it,
named after an identifier, or holding a Chromium profile under an app's name,
that passes all the checks above. The engine checks
again at the moment of removal, so reinstalling the app in between blocks the
removal.

## App caches

Electron apps (and anything else built on Chromium) keep their web cache,
compiled scripts and GPU cache in `~/Library/Application Support/<App>`. That
folder also holds the app's sign-in, settings and offline data, so it is one of
the never-deleted folders. Winnow lets a cache in it through only when all of
these hold:

- **It is one of Chromium's cache folders:** `Cache`, `Code Cache` or
  `GPUCache`, directly in the app's folder or in one of its `Partitions`.
- **It looks like Chromium made it.** The profile around it holds Chromium's
  `Preferences` file, and the cache has Chromium's layout inside (`Cache_Data`,
  `js`, `data_0`). A folder that is only *called* `Cache` isn't enough.
- **No link anywhere on the way**, and nothing that belongs to Apple.

What Chromium keeps *for* the app (`IndexedDB`, `Local Storage`, a service
worker's `CacheStorage`) is never included. That's what the app saved, not
what it can download again. Shader caches are left out too: each is a fixed
561 KB that Chromium writes back at launch.

Each app gets its own row, such as *Slack caches*. They're cleaned with the
other caches. An app that is open keeps its open files until it quits, so
part of its space comes back only then. The engine checks the rule again at
the moment of removal.

With Full Disk Access, Winnow also measures the `Library/Caches` folder inside
each sandboxed app's container. Without it, macOS would ask about every
container, so Winnow doesn't look.

The catalog also names the Adobe media cache, Unity's package cache, npx's
package cache (`~/.npm/_npx`) and Xcode's device install deltas.

### Old editor extension versions

VS Code and the editors built from it (Cursor, Windsurf, Kiro, VSCodium,
Antigravity) install an extension update next to the version it replaces.
They mark the old folder in `extensions/.obsolete` and drop it from
`extensions/extensions.json`, then often never delete it. An AI extension that
updates weekly leaves about a gigabyte a month behind. Winnow lists a folder
only when both of those files agree it was replaced. While the editor is open
they are offered under *Only if you say so*, because a window opened before
the update may still be running the old version until it reloads; once it's
closed they are part of *Old versions*.

### Old versions of command-line tools

Claude Code keeps every version it updates from, about 350 MB each. Winnow
lists the ones older than the version your `claude` command runs, except any
that is running. A Codex runtime install that was cut short is listed once a
finished, newer one is next to it and a week has passed.

## iPhone and iPad backups

Finder keeps one backup per device in
`~/Library/Application Support/MobileSync/Backup` and never removes it. It's
often the largest thing in `~/Library`. A backup can also be the only copy of
what was on a phone, so Winnow treats it differently from a cache:

- **One item per device**, named from the backup's own `Info.plist`, with the
  date it was made and, for an encrypted backup, the fact that it holds saved
  passwords and Health data.
- **Never in a bulk clean-up.** It's listed under *Only if you say so* and
  removed only when you name it, and then it goes to the Trash.
- **Only a folder laid out like a backup** (`Info.plist` plus a manifest),
  one level deep, with no link on the way. If you moved your backups to an
  external disk with a link, Winnow doesn't follow it.
- **Full Disk Access is required to see them.** Without it, the folder can't
  be read and nothing is listed.

## Large folders Winnow can't explain

`winnow map`, or *Large Folders* in the window, walks your home folder and
subtracts everything Winnow already lists: caches, build products, app
caches, leftovers and backups. Then it works down from the top and lists the
most specific folders that still hold more than 1 GB:

```
  12,69 GB  ~/Library/Application Support/Claude/vm_bundles/claudevm.bundle  Kept by Claude
   5,97 GB  ~/Pictures/Photos Library.photoslibrary  A Photos library
   4,32 GB  ~/Library/Application Support/Cursor/User/globalStorage  Kept by Cursor
   3,33 GB  ~  (the rest of this folder)
```

- **Nothing here is offered for removal.** Winnow doesn't know what these
  folders are. They're shown so you can see where the space went, with a
  button to open each in Finder.
- **A package is one thing.** A Photos library or an app bundle is listed
  whole and never opened.
- **Space spread thin is still shown.** When a folder's big subfolders are
  listed and what's left in it is still over the threshold, that's listed
  too, as the rest of the folder.
- **The hint comes from the path, not the contents.** "Kept by Cursor" means
  the folder sits in Cursor's support folder.
- **Cloud folders aren't walked.** Walking `~/Library/CloudStorage` (Google
  Drive, Dropbox, OneDrive) can make the provider fetch from the network.
  Folders macOS keeps Winnow out of are counted and named, never shown as zero.
- **The app needs Full Disk Access for this.** Without it, macOS would ask
  about Desktop, Documents, Downloads and each app's container one by one.
  The CLI runs under your terminal's permissions, and can map any folder:
  `winnow map ~/code --min-gb 0.5`.

## How the numbers work

Winnow measures and keeps three sizes for every file:

| | What it is | When it misleads |
|---|---|---|
| logical | the size the file claims | sparse files |
| allocated | what it occupies on disk | clones, since every copy reports the full size |
| **reclaimable** | what deleting it frees | never too high: at worst, too low |

Reclaimable is deliberately a **floor**. Two clones of the same file each
report zero, because deleting either one alone really frees nothing. Winnow
would rather understate than promise space that never appears.

It also avoids common counting mistakes:

- **Nested targets count once.** Chrome's cache sits inside `~/Library/Caches`,
  which is also a target. It's measured once, and a clean-up of the container
  leaves it in place.
- **Hard links count once per inode.**
- **Scans never follow symlinks or cross volumes**, the usual reason a home-made
  analyzer reports a disk at twice its size.
- **Unreadable places are listed as gaps, not dropped.** A total is either
  exact or labelled a floor.

## How removal stays safe

Winnow assumes the disk changes between measuring and deleting, because it
does: builds finish, caches come back, a folder becomes a symlink.

- **You approve an exact plan.** The engine runs only when it's given the
  digest of the plan you were shown. A UI can't show one list and remove
  another.
- **Each path's identity is checked right before removal.** Every path's
  inode is recorded when the plan is built and checked again through an
  `O_NOFOLLOW` handle. A mismatch cancels that removal.
- **It renames each item aside first, then deletes it.** The item is first
  moved to a private name with `renameat`, so swapping something in at the
  original path can't redirect the deletion.
- **The catalog is the allowlist.** The engine checks every path against the
  catalog itself, so a hand-built plan can't sneak a path in.
- **Some folders are protected.** Documents, Desktop, Photos, Mail, Keychains,
  iCloud Drive, the Spotlight index, `.ssh`, `.gnupg` and `.aws` can't be
  reached by any rule, and a test checks that.
- **Only the disk your home folder is on.** A cache on an external drive is
  named but not counted or cleaned: removing it frees nothing on this Mac, and
  it would go to that drive's own Trash, which Winnow doesn't empty. Build
  output in projects is the exception, with its own page and its own question.
- **An app that is using something is quit first.** Claude's virtual machine,
  for one, is neither offered nor removed while Claude is open.
- **Tools that keep their own records get their command, not deletion.** For
  Docker, `simctl`, `go` and `pub`, Winnow prints the command instead of
  deleting their folders.

Afterwards Winnow reports what the volume actually did, not what it planned.
If the volume disagrees with the estimate, it says so, and usually why: a
running app is still holding files open.

## What comes back

Some caches are back before you finish reading the report. The catalog marks
the ones expected to refill within minutes and leaves them out of the headline
figure.

After a clean-up, Winnow also records what's left in each cleaned path. Later
scans compare against that record, in
`~/Library/Application Support/Winnow/refill-ledger.json`:

```
Since your last clean-up, measured on this Mac:
  Dart package cache            91% back after 4 days
  Swift Package Manager cache   7,3 MB built up after 44 hours
```

Places where nothing came back are left out; `--explain` lists them too, with
the full reading.

It reports what it saw and when, never a rate. A Mac that slept through the
interval refilled nothing while it was asleep.

## Spotlight and a full disk

```bash
winnow doctor
```

Checks four things, without root, and changes nothing. Each finding gets one
line and each fix a `fix:` line with the command to run; `--explain` adds why
it matters and what each command does. The app's
**Checkup** pane runs the same checks when you open it, with a copy button
beside each command:

- **Spotlight.** `mdutil -s` only says whether a volume *should* be indexed, so
  for enabled volumes the doctor also asks `mdfind` for files it can see on
  disk. An index that is switched on but empty or stale shows up as *missing
  things*. Repairs need an administrator, so the doctor prints them instead of
  running them.
- **Low space.** It says what's at risk below the threshold (updates, swap),
  and what's taking room that isn't yours to clean: swap, local Time Machine
  snapshots, staged updates.
- **Background items whose program is gone.** Launch agents and daemons in
  `/Library` that start a program no longer on the Mac, with the `rm` to run
  (as an administrator) if you want them gone, after a `launchctl bootout`
  only when launchd has the item loaded. Yours in `~/Library/LaunchAgents` are listed with the leftovers.
- **Project files in your home folder.** A `package.json`, `node_modules`,
  lockfile, Python virtual environment or `Podfile` directly in `~` is
  usually a command run before `cd`-ing into the project. It matters beyond
  its size: npm takes the nearest folder above with a `package.json` or
  `node_modules` as the project, so `npm install` in any folder under `~`
  that lacks its own `package.json` quietly installs into `~/node_modules`.
  The doctor shows what `package.json` depends on, so you can tell whether
  it's yours, and prints the `mv … ~/.Trash/` to run if it isn't.

## Why it isn't on the Mac App Store

It can't be. The App Sandbox doesn't allow reading `~/Library`, `~/.gradle` or
`~/.pub-cache`, or running `xcrun`, `docker` or `flutter`. Granting Full Disk
Access to a sandboxed app doesn't change that. It ships as a signed,
notarized download instead.

## Project layout

```
Sources/
  WinnowKit/        the engine: no UI, usable from scripts and CI
    Scan/           getattrlistbulk walk, parallel
    Model/          byte totals that carry their own uncertainty
    Catalog/        what's cleanable, what it costs, how it comes back
    Delete/         plans, digests, detach-then-delete
    AppCaches/      Chromium and sandboxed app caches, replaced versions
    Projects/       build output in projects, and the releases that stay
    Backups/        iPhone and iPad backups
    Map/            the large-folder map
    Leftovers/      what removed apps left behind, launch agents included
    Safety/         the never-deleted folders
    Doctor/         read-only checks: Spotlight, free space, home folder
  WinnowCLI/        the `winnow` command
  WinnowApp/        the menu bar app (SwiftUI)
Tests/WinnowKitTests
Scripts/bundle.sh   builds and signs Winnow.app
```

The app and the CLI both use WinnowKit, so the app can't drift from what the
CLI reports.

## Development

```bash
swift build && swift test
Scripts/bundle.sh --open
```

You can't script the menu bar panel open, so the app comes with a snapshot
harness. It renders the panel, every state of the clean-up sheet and the
window, in light and dark, with real data, and runs one real deletion on a
project it makes for the purpose:

```bash
WINNOW_SNAPSHOT_DIR=/tmp/snaps .build/debug/WinnowApp
```

Glass shows what is behind it, so look at it over a picture too:
`WINNOW_SNAPSHOT_DESKTOP=/path/to/wallpaper.jpg`.

`Scripts/bundle.sh` signs with your Developer ID or Apple Development identity
if it finds one. That matters locally too, because macOS ties a Full Disk
Access grant to the app's signature, and an ad hoc signature changes on every
build.

See [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request, and
[SECURITY.md](SECURITY.md) if Winnow ever removed something it shouldn't have.

## License

[MIT](LICENSE) © 2026 Özer Subaşı
