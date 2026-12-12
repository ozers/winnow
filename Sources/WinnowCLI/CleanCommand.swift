import ArgumentParser
import Foundation
import WinnowKit

struct Clean: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Removes what you choose. Shows the plan and stops, unless told to apply it.",
        discussion: """
        By default this is a preview: it measures, prints exactly what it would \
        remove, and touches nothing. Add --apply to carry it out.

        Caches that refill within minutes are left out of any bulk selection, \
        because emptying them is not a gain; reach them with --only. \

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
        // Leftovers are part of the catalog here so `--only leftover.…`
        // reaches them. No bulk selection admits them.
        let catalog = Catalog.onThisMac()
        let findings = TargetSurvey().run(targets: catalog)
        let plan = DeletionPlan.build(from: findings, selecting: selection, mode: mode)

        let leftAlone = selection.offered(from: findings).elsewhereSummary().map {
            "Left alone: \($0). Winnow only cleans the disk your home folder is on."
        }

        guard !plan.isEmpty else {
            print("\nNothing to remove under this selection.")
            if let leftAlone { print(leftAlone) }
            if case .selfRebuilding = selection {
                print("Try --include-rebuilds, or name items with --only (see --list-keys).")
            }
            if case .keys(let keys) = selection, keys.contains(Catalog.trashKey), !permanent {
                print("The Trash cannot be moved to the Trash. Add --permanent to empty it.")
            }
            return
        }

        printPlan(plan, mode: mode, applying: apply)
        if let leftAlone { print(Format.styled(leftAlone, Format.dim)) }

        guard apply else {
            print("")
            print(Format.styled("This was a preview. Nothing was touched.", Format.bold))
            // The same selection, or the hint would carry out something else.
            var command = "winnow clean"
            if let only { command += " --only \(only)" }
            if includeRebuilds { command += " --include-rebuilds" }
            command += " --apply"
            if permanent { command += " --permanent" }
            print("To carry it out:  \(command)")
            return
        }

        let report = try DeletionEngine(catalog: Catalog.onThisMac()).execute(
            plan: plan,
            approving: plan.digest,
            dryRun: false
        )
        printReport(report, mode: mode)

        // So a later `winnow targets` can say how much of this came back. A
        // failure here costs those readings and nothing else, so it is
        // mentioned rather than turned into a failed clean-up.
        do {
            try RefillLedger.recordClean(report)
        } catch {
            print(Format.styled("Could not note this clean-up for refill readings: \(error.localizedDescription)", Format.dim))
        }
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
            let targets = Catalog.onThisMac().filter { $0.tier == tier && !$0.isLeftover }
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

    private func printPlan(_ plan: DeletionPlan, mode: RemovalMode, applying: Bool) {
        let header: String
        switch (mode, applying) {
        case (.permanent, true): header = "Unlinking:"
        case (.permanent, false): header = "Would unlink:"
        case (.trash, true): header = "Moving to the Trash:"
        case (.trash, false): header = "Would move to the Trash:"
        }
        print("")
        print(Format.styled(header, Format.bold))
        for removal in plan.removals.sorted(by: { $0.measured.reclaimable > $1.measured.reclaimable }) {
            let size = Format.padLeft(Format.bytes(removal.measured.reclaimable), 9)
            let note = removal.preservesContainer ? " (contents only)" : ""
            print("  \(size)  \((removal.path as NSString).abbreviatingWithTildeInPath)\(note)")
            // Said next to the figure, because "Application caches" reads as
            // all of ~/Library/Caches and it is not.
            let held = removal.heldBack().sorted()
            if !held.isEmpty {
                let shown = held.prefix(4).joined(separator: ", ")
                let more = held.count > 4 ? " and \(held.count - 4) more" : ""
                print(Format.styled("             leaves \(shown)\(more) in place: those are other items", Format.dim))
            }
        }
        print("")
        print("\(Format.styled(Format.bytes(plan.totalMeasured), Format.bold)) across \(plan.removals.count) location\(plan.removals.count == 1 ? "" : "s").")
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

        // A directory that gave up most of its contents is neither a success
        // nor a failure, and reporting it as either would be a lie. Name what
        // stayed and what it weighs.
        for outcome in report.partial {
            print("")
            let path = (outcome.path as NSString).abbreviatingWithTildeInPath
            print("  \(Format.styled("partly done:", Format.bold)) \(path)")
            let noun = outcome.skipped.count == 1 ? "entry" : "entries"
            var line = "    moved \(Format.bytes(outcome.movedBytes)); \(outcome.skipped.count) \(noun) stayed"
            if outcome.skippedBytes > 0 {
                line += ", holding \(Format.bytes(outcome.skippedBytes))"
            }
            print(line)
            for entry in outcome.skipped.prefix(8) {
                // "size unknown" rather than a zero. A reader cannot tell a
                // measured zero from a refusal, so the word has to do it.
                let size = entry.measured.map { Format.bytes($0.reclaimable) } ?? "size unknown"
                print("      \(Format.pad(entry.name, 40))\(Format.styled(size, Format.dim))")
            }
            if outcome.skipped.count > 8 {
                print("      … and \(outcome.skipped.count - 8) more")
            }
            let unknown = outcome.unmeasuredSkipped.count
            if unknown > 0 {
                print(Format.styled("    macOS would not let Winnow open \(unknown) of these, so their size is", Format.dim))
                print(Format.styled("    unknown rather than zero. They cannot be moved either way.", Format.dim))
            }
        }

        // Said in words. "Zero KB is now in the Trash" is technically true and
        // reads like a figure, when what happened is that nothing moved.
        if report.removed.isEmpty {
            print("")
            print(Format.styled("Nothing was moved.", Format.bold))
        } else if let observed = report.observedFreeChange {
            // The honest part: what the volume says, versus what we expected.
            print("")
            if mode == .trash {
                print("\(Format.bytes(report.trashedBytes)) is now in the Trash.")
                print(Format.styled("Your free space has not changed yet — emptying the Trash is what frees it.", Format.dim))
            } else {
                print("Free space changed by \(Format.styled(Format.bytes(observed), Format.bold)).")
                let expected = report.removed.reduce(0) { $0 + $1.movedBytes }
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
