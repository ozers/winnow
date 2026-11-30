import ArgumentParser
import Foundation
import WinnowKit

struct Sweep: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Removes what you choose. Shows the plan and stops, unless told to apply it.",
        discussion: """
        By default this is a preview: it measures, prints exactly what it would \
        remove, and touches nothing. Add --apply to carry it out.

        Only things their own tool rebuilds unprompted are included by default. \
        Items that cost a rebuild need --include-rebuilds. Items that need a \
        command, or that only you can judge — simulator data, Android virtual \
        devices — can be reached only by naming them with --only.
        """
    )

    @Flag(name: .long, help: "Actually remove. Without this nothing is touched.")
    var apply = false

    @Flag(name: .long, help: "Unlink instead of moving to the Trash. Frees the space at once; cannot be undone.")
    var permanent = false

    @Flag(name: .long, help: "Also include items that cost a rebuild.")
    var includeRebuilds = false

    @Option(name: .long, help: "Comma-separated catalog keys. The only way to reach items that need a command or your judgement.")
    var only: String?

    @Flag(name: .long, help: "List the catalog keys and exit.")
    var listKeys = false

    func run() throws {
        if listKeys {
            printKeys()
            return
        }

        let mode: RemovalMode = permanent ? .permanent : .trash
        let selection = resolveSelection()

        FileHandle.standardError.write(Data("measuring…\n".utf8))
        let findings = TargetSurvey().run()
        let plan = DeletionPlan.build(from: findings, selecting: selection, mode: mode)

        guard !plan.isEmpty else {
            print("\nNothing to remove under this selection.")
            if case .selfRebuilding = selection {
                print("Try --include-rebuilds, or name items with --only (see --list-keys).")
            }
            return
        }

        printPlan(plan, mode: mode)

        guard apply else {
            print("")
            print(Format.styled("This was a preview. Nothing was touched.", Format.bold))
            print("To carry it out:  winnow sweep --apply\(permanent ? " --permanent" : "")")
            return
        }

        let report = try DeletionEngine().execute(
            plan: plan,
            approving: plan.digest,
            dryRun: false
        )
        printReport(report, mode: mode)
    }

    // MARK: - Selection

    private func resolveSelection() -> DeletionPlan.Selection {
        if let only {
            let keys = Set(
                only.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            )
            return .keys(keys)
        }
        return includeRebuilds ? .includingRebuilds : .selfRebuilding
    }

    private func printKeys() {
        print("")
        for tier in Tier.allCases {
            let targets = Catalog.targets.filter { $0.tier == tier }
            guard !targets.isEmpty else { continue }
            print(Format.styled(tier.label, Format.bold))
            for target in targets {
                let marker = target.paths.isEmpty ? " (advice only)" : ""
                print("  \(Format.pad(target.key, 26))\(target.title)\(marker)")
            }
            print("")
        }
    }

    // MARK: - Output

    private func printPlan(_ plan: DeletionPlan, mode: RemovalMode) {
        print("")
        print(Format.styled(mode == .permanent ? "Would unlink:" : "Would move to the Trash:", Format.bold))
        for removal in plan.removals.sorted(by: { $0.measured.reclaimable > $1.measured.reclaimable }) {
            let size = Format.padLeft(Format.bytes(removal.measured.reclaimable), 9)
            let note = removal.preservesContainer ? " (contents only)" : ""
            print("  \(size)  \((removal.path as NSString).abbreviatingWithTildeInPath)\(note)")
        }
        print("")
        print("\(Format.styled(Format.bytes(plan.totalMeasured), Format.bold)) across \(plan.removals.count) locations.")
    }

    private func printReport(_ report: DeletionReport, mode: RemovalMode) {
        print("")
        if !report.removed.isEmpty {
            print(Format.styled("Removed \(report.removed.count) of \(report.outcomes.count) locations.", Format.bold))
        }

        // Where each thing went. Without this the only way to find a trashed
        // item is to go looking, and on a Mac where the Trash itself needs
        // Full Disk Access to list, that is a bad position to leave someone in.
        for outcome in report.removed {
            guard case .removed(.trash, let url) = outcome.result, let url else { continue }
            print("  \(Format.styled("in the Trash:", Format.dim)) \(url.lastPathComponent)")
        }

        for outcome in report.refused {
            guard case .refused(let reason) = outcome.result else { continue }
            print("  skipped  \((outcome.path as NSString).abbreviatingWithTildeInPath) — \(reason.explanation)")
        }

        // The honest part: what the volume says, versus what we expected.
        if let observed = report.observedFreeChange {
            print("")
            if mode == .trash {
                print("\(Format.bytes(report.trashedBytes)) is now in the Trash.")
                print(Format.styled("Your free space has not changed yet — emptying the Trash is what frees it.", Format.dim))
            } else {
                print("Free space changed by \(Format.styled(Format.bytes(observed), Format.bold)).")
                let expected = report.removed.reduce(0) { $0 + $1.measured.reclaimable }
                let drift = expected - observed
                if drift > 100_000_000 {
                    print(Format.styled("""
                          That is \(Format.bytes(drift)) less than measured. Usually a running
                          process still holds some of those files open; the space returns
                          when it exits.
                        """, Format.dim))
                }
            }
        }

        if !report.leftovers.isEmpty {
            print("")
            print(Format.styled("Needs your attention:", Format.bold))
            for leftover in report.leftovers {
                print("  \(leftover)")
            }
        }
    }
}
