# Winnow

A macOS disk tool that tells you what deleting something would **actually** free.

Most disk cleaners report `du`-style sizes. On APFS those sizes are wrong, and
wrong in the direction that makes the tool look good: clones get counted twice,
sparse files are reported at their claimed size instead of their real one, and
space trapped in a snapshot is reported as yours. That is why "free 40 GB" so
often returns 3 GB.

Winnow reads `ATTR_CMNEXT_PRIVATESIZE`, documented by `getattrlist(2)` as *"the
number of bytes that are not trapped inside a clone or snapshot, and which would
be freed immediately if the file were deleted."* When the honest number and the
flattering number disagree, Winnow shows the honest one and explains the gap.

Free, MIT licensed, no account, no telemetry, nothing leaves your Mac.

## Status

Early. The scan engine, the CLI, the menu-bar app and the removal engine work
and are tested. Both the CLI and the app can clean. The app empties the Trash and
removes single items you confirm; only the CLI unlinks anything else directly.

## Install

The menu-bar app:

```
git clone https://github.com/ozers/winnow
cd winnow
Scripts/bundle.sh --open
```

The CLI:

```
swift build -c release
./.build/release/winnow
```

Requires macOS 14 or later.

## The app

Two surfaces, for two different questions.

**The menu bar item** answers "how am I doing". It shows free space — the
strict figure, not Finder's optimistic one, which counts space macOS merely
hopes it can purge — and one click opens a small panel: how full the disk is,
how much one click would clean and what that is made of, and the button that
starts it. The figure and the button describe the same thing. Nothing scrolls,
and the button opens a review rather than deleting. It surveys the catalog
once at launch, so opening it shows an answer rather than a button.

**The window** answers "what is all this". Open Winnow from the panel, click
one of the three items, or launch the app again from Spotlight. It is the
standard macOS shape: every measured item in a sidebar, and on the right what
you need to decide, drawn rather than written — its size and share of the
total, how it comes back, whether it refills, how it is removed, and where it
lives, with a button to show each location in Finder. The thing other cleaners
leave out — what you will notice once it is gone, and the exact way back — is
one click further, under *More…*, so the explanation is there when you want
it and out of the way when you do not. Items only a tool can
safely remove — Docker's disk image, orphaned simulator runtimes — are listed
with their command and a copy button, and Winnow does not touch them itself.

While the window is open Winnow is an ordinary app, with a Dock icon and
⌘-Tab; close it and it is a menu bar item again.

**Clean Up…** — in the panel and in the window's toolbar — measures afresh,
then shows a sheet with one figure and three switches. You decide by kind, not
by row:

- **Caches** their own tool refills unprompted.
- **Build caches** that are downloaded again the next time you build.
- **Empty the Trash**, which is what actually frees the space: caches are
  moved to the Trash, and stay recoverable until it is emptied.

All three are on by default, because nothing in them is lost — caches come
back, and the Trash holds only what was already thrown away. The figure says
which outcome you are looking at: *will be freed* with the Trash switch on,
*will move to the Trash* with it off. The button says *Clean Up & Empty Trash*
whenever emptying is part of the click, since that is the half that cannot be
undone.

What no switch reaches is anything only you can judge: simulator data, virtual
devices. Those are removed one at a time, from the item's own page, with
*Move to Trash…* and a confirmation that states the consequence.

Changing a switch rebuilds the plans, which changes their digests, and the
engine only runs a plan whose digest it was handed. So what you approved is
what runs, even if the disk changed while you were reading it.

A menu bar panel cannot be opened by a script, which would make "it compiles"
the last word on these screens. It is not:

```
WINNOW_SNAPSHOT_DIR=/tmp/snaps .build/debug/WinnowApp
```

renders the panel, every state of the clean-up sheet, and the real window — in
light and dark, with real measured data — to PNGs and exits, without
installing a menu bar item.

## Use

```
winnow space      # free space, in the three different senses macOS means it
winnow targets    # measure known developer caches and build products
winnow scan PATH  # total any directory tree
winnow clean      # preview a removal; --apply carries it out
winnow doctor     # check Spotlight and low free space; changes nothing
```

`winnow targets --explain` adds, for every item: which tool created it, what you
will notice once it is gone, and the command that brings it back.

`winnow clean` previews by default and touches nothing until `--apply`. It
moves things to the Trash unless you ask for `--permanent`. Items that only a
tool's own command can safely remove — Docker's disk image, orphaned simulator
runtimes — stay advice; Winnow will not go behind a tool's bookkeeping.

### What it looks like

```
 13,65 GB  [yours]   Android virtual devices
  2,78 GB  [rebuild] Flutter SDK engine artifacts
  1,59 GB  [rebuild] Dart package cache
  1,08 GB  [safe]    Application caches
    557 MB [rebuild] Puppeteer browser builds

21,59 GB would be freed immediately across 11 items.

Only their own tools can clear these safely:
  Unused Docker images, containers and build cache
    restore with: docker system prune

13 location(s) could not be read, so the total above is a floor.
```

## Why the numbers can be trusted

Three things are measured per file, and all three are kept:

| | what it is | when it lies |
|---|---|---|
| logical | what the file claims to be | sparse files — a 64 GB `Docker.raw` holding 3 GB |
| allocated | what it occupies on disk | clones — every copy reports the full size |
| **reclaimable** | what deleting it frees | it is a floor, never an overstatement |

`reclaimable` is deliberately a floor. `PRIVATESIZE` answers "what frees if *this
one file* goes", so two clones of the same 8 MB each report zero — deleting
either alone really does free nothing. Deleting both frees the 8 MB, and the sum
still reads zero. Resolving that needs `ATTR_CMNEXT_CLONEID`, and clone tracking
is not active on a stock boot volume. Given the choice, Winnow understates.

Targets that sit inside one another are counted once. `~/Library/Caches` is a
target, and so are Chrome's cache and Homebrew's downloads inside it; summed
naively that reports about a gigabyte that only exists once. So the enclosing
target is measured without the entries its nested siblings own — the whole
top-level entry, `Google` for `Google/Chrome` — which is also exactly what a
clean-up of it leaves alone.

Hard links are counted once per inode, because deleting one of several links
frees nothing. Places the scan could not read are reported as gaps, not silently
dropped, so a total is either exact or openly labelled a floor.

## Removing things

```
winnow clean                     # preview; only things that rebuild themselves
winnow clean --include-rebuilds  # also things that cost a rebuild
winnow clean --only KEY,KEY      # exactly these (see --list-keys)
winnow clean --apply             # carry it out, to the Trash
winnow clean --apply --permanent # carry it out, unlinked
```

A bulk clean-up reaches only things their own tool rebuilds unprompted. Anything
that needs a command, or that only you can judge — simulator device data,
Android virtual devices — has to be named with `--only`. There is no flag that
cleans everything.

The removal itself is written around one assumption: the disk changes between
measuring it and acting on it. Scans take seconds, and in that window a build
finishes, a tool recreates a cache, or a path becomes a symlink pointing
somewhere that matters.

- **Approval is bound to an exact plan.** The engine will not run unless the
  caller hands back the digest of the plan it showed. A UI cannot display one
  list, rescan, and execute a different one against the same click.
- **Identity is rechecked, then frozen.** Every path's inode is captured when
  the plan is built and verified through a `O_NOFOLLOW` handle on its parent
  immediately before anything happens. A mismatch cancels that one removal.
- **Detach, then delete.** The object is first renamed aside with `renameat`
  against that same verified descriptor. After that it is reachable only under
  a private name, so a swap at the original path cannot redirect the deletion.
- **The catalog is the allowlist**, recomputed by the engine rather than taken
  from the plan, so a hand-built removal cannot smuggle in a path.
- **Each target cleans its own bytes.** `~/Library/Caches` is a target, and so
  are Chrome's cache, Homebrew's downloads and SwiftPM's cache inside it.
  Emptying the container leaves every entry another target owns in place,
  whether or not that target is in the plan, and the plan says which. Before
  this, `--only user.caches` showed 7,6 MB and moved 280 MB, rebuild-cost
  caches included. The survey measures a container by the same rule, so the
  figure you approve is the figure that moves.
- **Deepest paths first**, because the catalog overlaps and the specific entry
  should be the one that accounts for its own bytes.
- Directories that tools assume exist are **put back empty**, with their
  original permissions, before the slow deletion of their contents begins.

Afterwards Winnow reports what the volume actually did, not what it intended.
If you trashed things it says plainly that nothing is free yet. If you unlinked
them and the volume disagrees with the estimate, it says so and explains that a
running process is probably still holding files open.

## What comes back

Some caches are back before you finish reading the report. The catalog says
which ones it expects to refill within minutes, and leaves them out of the
headline figure and out of any bulk clean-up. That is a judgement written by hand,
so Winnow also checks it against your Mac.

After a clean-up it scans each cleaned path again and notes what is still there —
entries macOS would not release, whatever refilled while the clean-up ran. That
baseline goes in `~/Library/Application Support/Winnow/refill-ledger.json`,
one entry per path, replaced by the next clean-up. A later `winnow targets`, or
the app's next survey, compares the same paths against it:

```
Since your last clean-up, measured on this Mac:
  Application logs
    nothing back 3 minutes after the last clean-up
```

That is a real reading from the Mac this was written on, and it already
disagrees with the catalog a little: logs are marked as refilling within
minutes, and in those three minutes none came back. One reading is not enough
to reclassify anything, which is exactly why the reading is shown rather than
acted on.

Both readings come from the same scan, so what it cannot see — the protected
entries in `~/Library/Caches` — it fails to see both times, and they cancel
rather than showing up as refill. A reading is not given at all when it cannot
be honest: in the first minute after a clean-up, when the clock has gone
backwards, or when any path the clean-up touched could not be read this time. It
reports what it saw and when, never a rate, because a Mac that slept through
the interval refilled nothing while asleep.

The ledger only reports. Which targets a bulk clean-up reaches is still decided by
the catalog, so the same command cleans the same things on every Mac.

## Spotlight and a full disk

Two things go wrong on a Mac that is short of space or has just been cleaned:
search stops finding your files, and the disk gets too full for macOS to do its
own work. `winnow doctor` checks both, without root, and changes nothing.

```
Free space: low
     8,77 GB  free right now on Macintosh HD
     1,05 GB  more is purgeable — macOS releases it when it decides to, not on request
  Low below 15 GB, critical below 5 GB. Those lines are Winnow's, not Apple's.

      9,4 GB  swap files on this disk (7,68 GB in use)
        none  local Time Machine snapshots
     2,14 GB  macOS update downloads in /Library/Updates
              Software Update manages these. Winnow leaves them alone.
  ...

Spotlight
  Macintosh HD (your files)          not indexed
    Spotlight is not indexing the volume your files are on, so searching for
    your own documents finds nothing. Winnow cannot tell whether this was
    turned off on purpose.

    Winnow does not run these. To do it yourself:
      sudo mdutil -i on /System/Volumes/Data
  KIOXIA                             working — found "DEVELOPMENT"
```

That is a real run, on the Mac this was written on, and the finding was real:
indexing of the data volume was off.

**Spotlight.** `mdutil -s` says what each volume is *configured* to do. An index
can be switched on and still be empty or stale, which is what people mean by
"Spotlight is broken", so for an enabled volume the doctor also asks `mdfind`
for a few items it can see on disk — by exact name, in their own folder, and
only items over an hour old so the indexer has had time to reach them. A
volume that answers is *working*. One that does not is *missing things*, with
the honest list of reasons: a damaged or stale index, a rebuild in progress, or
a folder excluded under Search Privacy. A `mdutil` or `mdfind` that hangs is
killed after a deadline and reported as *could not tell*, never as working.
Repairs — `mdutil -i on`, `mdutil -E` — need an administrator, so they are
printed, with what they do, not run.

Winnow's own cleans do not reach the index. `~/Library/Caches/com.apple.Spotlight`
looks like it should matter, and `user.caches` does clean it, but it holds about
a megabyte of compiled CoreML models; on the Mac above it was back, unprompted,
within about half an hour. The indexes live in `.Spotlight-V100` on each volume
(root-only) and in `~/Library/Metadata/CoreSpotlight`, which is now part of the
never-deleted floor, with a test that no catalog target reaches either.

**Low space.** Levels use the strict free figure, because purgeable space is
released when macOS decides to, not when a write needs it. Below the line the
doctor says what is at risk — updates that need room to download and install,
swap that lives on the same disk and has to grow into it — and shows what is
taking the room that is not yours to clean: swap, local Time Machine snapshots,
staged update downloads. It suggests `winnow clean` as a preview, and, when
there are local snapshots, the `tmutil` command that thins them now instead of
when macOS gets around to it. Thresholds move with `--low-gb` and
`--critical-gb`; the low default is the same one the menu-bar app warns at.

## Safety

- A floor of never-deleted paths — Documents, Desktop, Photos, Mail, Keychains,
  iCloud Drive, the per-user Spotlight index, `.ssh`, `.gnupg`, `.aws` — that no catalog rule can reach past.
  A test asserts the catalog stays inside it.
- Glob patterns accept at most one `*`. Anything cleverer is refused rather than
  interpreted, so a rule cannot quietly widen its own reach.
- Scanning never follows symlinks and never crosses into another volume, which
  is the usual reason a home-grown analyzer reports a disk at twice its size.
- Tools that keep their own bookkeeping — Docker, `simctl`, `go`, `pub` — get
  their command reported instead of having their folders deleted underneath them.

## Not in the Mac App Store

It cannot be. The App Sandbox forbids reading `~/Library`, `~/.gradle` or
`~/.pub-cache`, and forbids running `xcrun`, `docker` or `flutter` on your
behalf. Full Disk Access does not change that — granting it to a sandboxed app
does not bypass sandbox checks. Winnow will ship as a Developer ID signed,
notarized download.

## Design

```
WinnowKit
  Scan/      getattrlistbulk enumeration, parallel tree walk
  Model/     byte totals that carry their own uncertainty
  Catalog/   what is cleanable, what it costs, how it comes back
  Safety/    the floor
  Doctor/    read-only checks of Spotlight and free space
WinnowCLI    the command-line front end
WinnowApp    the menu-bar app
```

The engine is a library on purpose. The CLI and the menu-bar app are two views
over one scanner, so the app cannot drift from what the CLI reports, and the
engine stays usable from a Makefile or CI.

## Licence

MIT.
