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

        Only `winnow clean` removes anything, and it previews by default.
        """,
        version: "0.1.0",
        subcommands: [Space.self, Targets.self, Leftovers.self, Map.self, Scan.self, Clean.self, Doctor.self],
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
            print("  \(Format.bytes(space.purgeable)) of that is purgeable — snapshots and evictable")
            print("  iCloud files that macOS will release when it needs to. Deleting")
            print("  your own files does not reduce it.")
        }
        if space.isAPFS && !space.tracksClones {
            print("")
            print("  This volume does not have clone tracking active, so Winnow")
            print("  cannot tell which files are clones of each other. Per-file")
            print("  reclaim figures are still exact; directory totals are a")
            print("  floor, because two clones inside one folder each report")
            print("  zero even though deleting both would free the shared data.")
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
        let findings = survey.run()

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
            print("\(Format.styled(Format.bytes(totals.lasting), Format.bold)) would be freed, and stay freed, across \(totals.lastingCount) items.")
            if totals.returning > 0 {
                let one = totals.returningCount == 1
                let subject = one ? "1 item that refills" : "\(totals.returningCount) items that refill"
                print(Format.styled("\(Format.bytes(totals.returning)) more sits in \(subject) within minutes. Listed,", Format.dim))
                print(Format.styled("not counted, and left out of a bulk clean-up: clearing them is not a gain.", Format.dim))
            }
        }

        printRefillReadings(findings)

        if !advisory.isEmpty {
            print("")
            print(Format.styled("Only their own tools can clear these safely:", Format.bold))
            for finding in advisory {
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
            print("\(permissionGaps.count) location(s) could not be read, so the total above is a floor.")
            print("Grant Full Disk Access in System Settings → Privacy & Security to see them.")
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
        guard !readings.isEmpty else { return }

        print("")
        print(Format.styled("Since your last clean-up, measured on this Mac:", Format.bold))
        for (finding, reading) in readings.sorted(by: { $0.1.fraction > $1.1.fraction }) {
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
