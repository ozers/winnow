import ArgumentParser
import Foundation
import WinnowKit

@main
struct Winnow: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "winnow",
        abstract: "Shows what your disk is really holding, and what deleting it would actually free.",
        discussion: """
        Winnow reports the clone-aware figure from ATTR_CMNEXT_PRIVATESIZE: the \
        bytes that are not shared with a clone or trapped in a snapshot, and so \
        would be freed immediately. Tools that report du-style sizes overstate \
        APFS disks, sometimes by a lot.

        Only `winnow clean` and `winnow projects` remove anything, and both only
        preview until you pass --apply.
        """,
        version: "0.2.0",
        subcommands: [Space.self, Targets.self, Leftovers.self, Map.self, Projects.self, Scan.self, Clean.self, Doctor.self],
        defaultSubcommand: Targets.self
    )
}

// MARK: - space

struct Space: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Free space, in the three senses macOS means it."
    )

    @Argument(help: "Volume or any path on it.")
    var path: String = "/"

    func run() throws {
        let space = try VolumeSpace.of(path: path)
        print(Format.styled(space.volumeName, Format.bold))
        print("  total               \(Format.padLeft(Format.bytes(space.total), 10))")
        print("  used                \(Format.padLeft(Format.bytes(space.used), 10))")
        print("  free right now      \(Format.padLeft(Format.bytes(space.strictlyFree), 10))")
        print("  free per Finder     \(Format.padLeft(Format.bytes(space.availableForImportantUsage), 10))")

        if space.purgeable > 0 {
            print("")
            print("  \(Format.bytes(space.purgeable)) of that is purgeable: snapshots and iCloud files")
            print("  macOS releases when it needs room, not when you delete things.")
        }
        if space.isAPFS && !space.tracksClones {
            // Why: two clones in one folder each report zero, though
            // deleting both frees their shared data.
            print("")
            print("  Clone tracking is off on this volume, so folder totals are a floor.")
        }
    }
}

// MARK: - targets

struct Targets: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Measures known developer caches and build products."
    )

    @Option(name: .long, help: "Hide anything smaller than this many megabytes.")
    var minMB: Int = 10

    @Flag(name: .long, help: "Include targets that are empty or absent.")
    var all = false

    @Flag(name: .long, help: "Show the consequence and recovery path for each item.")
    var explain = false

    func run() throws {
        let survey = TargetSurvey()
        let threshold = Int64(minMB) * 1_000_000

        FileHandle.standardError.write(Data("scanning…\n".utf8))
        // What is found on this Mac as well as what the catalog names: app
        // caches, old versions, backups. Leftovers have their own command.
        let findings = survey.run(targets: Catalog.onThisMac().filter { !$0.isLeftover })

        // One place computes the split; the app reads the same type.
        let totals = SurveyTotals(findings, atLeast: all ? 0 : threshold)
        var advisory: [Finding] = []
        var shown = 0

        print("")
        for finding in findings {
            if finding.isAdviceOnly {
                advisory.append(finding)
                continue
            }
            // Only on another disk: said below, not listed here as a zero.
            if finding.located.isEmpty && !finding.elsewhere.isEmpty { continue }
            let reclaimable = finding.total.reclaimable
            if !all && reclaimable < threshold { continue }

            shown += 1

            let size = Format.padLeft(Format.bytes(reclaimable), 9)
            let tier = Format.pad("[\(Format.tierMark(finding.target.tier))]", 10)
            let mark = finding.target.refill.mark.map { " \(Format.styled("— " + $0, Format.dim))" } ?? ""
            print("\(Format.styled(size, Format.bold))  \(Format.styled(tier, Format.dim))\(finding.target.title)\(mark)")

            if let note = Format.discrepancy(finding.total) {
                print("           \(Format.styled(note, Format.dim))")
            }
            if explain {
                print("           \(Format.styled("from " + finding.target.producer, Format.dim))")
                print("           \(finding.target.consequence)")
                print("           \(Format.styled(finding.target.regeneration.advice, Format.dim))")
                print("           \(Format.styled(finding.target.refill.detail, Format.dim))")
                for located in finding.located {
                    print("           \(Format.styled(located.path, Format.dim))")
                }
                print("")
            }
        }

        if shown == 0 {
            print("Nothing above \(minMB) MB. Try --min-mb 0 --all.")
        } else {
            print("")
            print("\(Format.styled(Format.bytes(totals.lasting), Format.bold)) can be freed across \(totals.lastingCount) items.")
            if totals.returning > 0 {
                let one = totals.returningCount == 1
                let subject = one ? "1 item that refills" : "\(totals.returningCount) items that refill"
                print(Format.styled("\(Format.bytes(totals.returning)) more sits in \(subject) within minutes; listed, not counted.", Format.dim))
            }
        }

        if let summary = findings.elsewhereSummary(atLeast: all ? 0 : threshold) {
            print(Format.styled("\(summary); another disk, so not counted.", Format.dim))
            if explain {
                for location in findings.flatMap(\.elsewhere) where location.total.reclaimable > 0 {
                    print(Format.styled("  \(Format.padLeft(Format.bytes(location.total.reclaimable), 9))  \(location.path)", Format.dim))
                }
            }
        }

        printRefillReadings(findings)

        if !advisory.isEmpty {
            print("")
            print(Format.styled("Only their own tools can clear these safely:", Format.bold))
            let width = min(34, advisory.map(\.target.title.count).max() ?? 0)
            for finding in advisory {
                guard explain else {
                    // The command, or when there is none the advice, which
                    // names the tool's own way.
                    let how = finding.target.cleanupCommand ?? finding.target.regeneration.advice
                    print("  \(Format.pad(finding.target.title, width))  \(Format.styled(how, Format.dim))")
                    continue
                }
                print("  \(finding.target.title)")
                if let command = finding.target.cleanupCommand {
                    print("    \(command)")
                }
                print("    \(Format.styled(finding.target.regeneration.advice, Format.dim))")
            }
        }

        let permissionGaps = Set(findings.flatMap { $0.gaps }
            .filter { $0.reason == .permissionDenied }
            .map(\.path))
        if !permissionGaps.isEmpty {
            print("")
            let count = permissionGaps.count
            print("\(count) location\(count == 1 ? "" : "s") could not be read, so the total is a floor. Full Disk Access lets Winnow see \(count == 1 ? "it" : "them").")
        }
    }
}

extension Targets {
    /// What came back since each target was last cleaned, measured here.
    ///
    /// A section of its own rather than a line under each row: a cache cleaned
    /// an hour ago is usually under the size threshold, so its row is hidden
    /// exactly when its reading is most worth seeing. Listing it here leaves
    /// the rows and the totals above describing the same set.
    func printRefillReadings(_ findings: [Finding]) {
        let ledger = RefillLedger.load()
        let readings = findings.compactMap { finding in
            ledger.observation(for: finding).map { (finding, $0) }
        }
        // Without --explain, only what came back: a row of "nothing back"
        // says nothing worth a line.
        let shown = readings
            .filter { explain || $0.1.returned > 0 }
            .sorted(by: { $0.1.fraction > $1.1.fraction })
        guard !shown.isEmpty else { return }

        print("")
        print(Format.styled("Since your last clean-up, measured on this Mac:", Format.bold))
        let width = min(36, shown.map(\.0.target.title.count).max() ?? 0)
        for (finding, reading) in shown {
            guard explain else {
                print("  \(Format.pad(finding.target.title, width))  \(Format.styled(reading.shortSummary, Format.dim))")
                continue
            }
            print("  \(finding.target.title)")
            print("    \(Format.styled(reading.summary, Format.dim))")
        }
    }
}

// MARK: - scan

struct Scan: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Totals an arbitrary directory tree."
    )

    @Argument(help: "Directory to scan.")
    var path: String

    @Option(name: .long, help: "How many of the biggest children to list.")
    var top: Int = 15

    func run() throws {
        let scanner = DiskScanner()
        let started = Date()
        let result = scanner.scan(root: path, options: .init(retainDepth: 1))

        print("")
        print(Format.styled(result.root.path, Format.bold))

        if result.rootWasUnreadable {
            print("  \(Format.styled("Could not be read.", Format.bold)) macOS protects this location.")
            print("  This is not an empty folder — Winnow was not allowed to look inside.")
            print("  Grant Full Disk Access in System Settings → Privacy & Security.")
            print("")
            return
        }

        print("  \(Format.bytes(result.total.reclaimable)) would be freed immediately")
        print("  \(Format.bytes(result.total.allocated)) occupied on disk")
        print("  \(Format.bytes(result.total.logical)) claimed by the files")
        print("  \(result.total.fileCount) files in \(result.total.directoryCount) directories")
        if let note = Format.discrepancy(result.total) {
            print("  \(Format.styled(note, Format.dim))")
        }

        let children = result.root.children.prefix(top)
        if !children.isEmpty {
            print("")
            for child in children where child.total.reclaimable > 0 {
                print("  \(Format.padLeft(Format.bytes(child.total.reclaimable), 9))  \(child.name)")
            }
        }

        if !result.actionableGaps.isEmpty {
            print("")
            print("  \(result.actionableGaps.count) location(s) unreadable; total is a floor.")
        }
        print("")
        print(Format.styled(String(format: "scanned in %.2fs", Date().timeIntervalSince(started)), Format.dim))
    }
}
