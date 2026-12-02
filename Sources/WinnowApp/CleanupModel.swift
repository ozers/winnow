import Foundation
import Observation
import WinnowKit

/// What a clean-up did: up to two engine runs, read as one outcome.
struct CleanupResult: Sendable {
    /// Caches moved to the Trash.
    var trashed: DeletionReport?
    /// The Trash, emptied.
    var emptied: DeletionReport?

    var reports: [DeletionReport] { [trashed, emptied].compactMap { $0 } }

    var nothingMoved: Bool { reports.allSatisfy { $0.removed.isEmpty } }
    var emptiedTrash: Bool { !(emptied?.removed.isEmpty ?? true) }
    var trashedBytes: Int64 { trashed?.trashedBytes ?? 0 }

    /// What the volume says changed, from before the first run to after the
    /// last. The only figure here that is not an estimate.
    var observedFreed: Int64? {
        guard let before = reports.first?.spaceBefore, let after = reports.last?.spaceAfter else { return nil }
        return after.strictlyFree - before.strictlyFree
    }

    var partial: [RemovalOutcome] { reports.flatMap(\.partial) }
    var refused: [RemovalOutcome] { reports.flatMap(\.refused) }
    var leftovers: [String] { reports.flatMap(\.leftovers) }
    var hasDetails: Bool { !partial.isEmpty || !refused.isEmpty || !leftovers.isEmpty }
}

/// Drives the one destructive thing this app can do.
///
/// Two rules shape it. First, a single click never deletes: the button
/// measures and shows what would go, and a second, differently-worded button
/// carries it out. Second, what the user approved is what runs — each
/// ``DeletionPlan`` carries a digest of exactly its own removals, and the
/// engine refuses anything else.
///
/// The choice is by kind, not by row. ``CleanupProposal`` sorts the measured
/// items into three groups, and the user switches groups, not items.
///
/// It is owned by the app, not a view, so closing the window mid-clean-up
/// loses nothing and the result is waiting when it reopens.
@Observable
@MainActor
final class CleanupModel {

    enum Phase {
        case idle
        /// Measured, and there was nothing to offer. Said out loud rather than
        /// dropping the user back on an unchanged button.
        case nothingToDo
        case preparing
        /// Measured and listed, nothing touched.
        case reviewing(CleanupProposal, CleanupProposal.Plans)
        /// One named item, waiting for a yes.
        case confirming(Finding)
        case running(String)
        case finished(CleanupResult)
        case failed(String)
    }

    private(set) var phase: Phase = .idle

    /// The groups switched on. Reset to the defaults at every review.
    private(set) var enabled: Set<CleanupProposal.Group> = CleanupProposal.defaultGroups

    /// Judgement-call items the user has switched on, by catalog key. Empty at
    /// every review: these are never on unless someone turned them on.
    private(set) var named: Set<String> = []

    /// The phase is settable only at construction, so the snapshot harness
    /// can stand the sheet up in a given state without any production path
    /// gaining a way to fake one.
    init(
        phase: Phase = .idle,
        enabled: Set<CleanupProposal.Group> = CleanupProposal.defaultGroups,
        named: Set<String> = []
    ) {
        self.phase = phase
        self.enabled = enabled
        self.named = named
    }

    /// Called once a clean-up has actually moved something, so the measured
    /// list is not left showing sizes that no longer exist.
    var didClean: (@MainActor () -> Void)?

    var isIdle: Bool {
        if case .idle = phase { return true }
        return false
    }

    /// Something is being moved or deleted right now. Quitting in the middle
    /// would leave entries detached but not removed.
    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    /// Called once when the current run ends, however it ends. The app
    /// delegate uses it to finish a quit it held back.
    var whenRunEnds: (@MainActor () -> Void)?

    var isBusy: Bool {
        switch phase {
        case .preparing, .running: return true
        default: return false
        }
    }

    /// Measures afresh and proposes a clean-up from what is on disk now.
    ///
    /// It does not reuse the last survey. That one can be minutes old, and a
    /// review listing sizes from before the last build is a review of
    /// something that no longer exists.
    func review() {
        guard !isBusy else { return }
        phase = .preparing
        Task {
            let findings = await Task.detached { TargetSurvey().run(targets: Leftovers.fullCatalog()) }.value
            let proposal = CleanupProposal(findings: findings)
            self.enabled = CleanupProposal.defaultGroups
            self.named = []
            // Still worth showing when the groups are empty but there are
            // judgement calls to offer.
            self.phase = proposal.isEmpty && proposal.optional.isEmpty
                ? .nothingToDo
                : .reviewing(proposal, proposal.plans(enabling: self.enabled))
        }
    }

    /// Rebuilds the plans after a switch changes, so the digests always
    /// belong to what the user is looking at.
    func toggle(_ group: CleanupProposal.Group) {
        guard case .reviewing(let proposal, _) = phase else { return }
        if enabled.contains(group) {
            enabled.remove(group)
        } else {
            enabled.insert(group)
        }
        phase = .reviewing(proposal, proposal.plans(enabling: enabled, including: named))
    }

    /// Switches one judgement-call item on or off.
    func toggleItem(_ key: String) {
        guard case .reviewing(let proposal, _) = phase else { return }
        if named.contains(key) {
            named.remove(key)
        } else {
            named.insert(key)
        }
        phase = .reviewing(proposal, proposal.plans(enabling: enabled, including: named))
    }

    func cancel() {
        guard !isBusy else { return }
        phase = .idle
    }

    /// Carries out the reviewed plans, and nothing else.
    func apply() {
        guard case .reviewing(_, let plans) = phase, !plans.isEmpty else { return }
        run(plans, label: plans.emptiesTrash ? "Cleaning up…" : "Moving to the Trash…")
    }

    /// Asks about one item, in the same sheet everything else uses.
    ///
    /// A system alert was the first answer and a poor one: it is a narrow
    /// column, and the consequence — the one paragraph that has to be read
    /// before saying yes — came out wrapped five words to a line.
    func askToRemove(_ finding: Finding) {
        guard isIdle else { return }
        phase = .confirming(finding)
    }

    /// Removes one item the user named and confirmed.
    ///
    /// The route to the things no group contains: simulator data, virtual
    /// devices, anything only its owner can judge. One item, measured afresh,
    /// to the Trash — except the Trash itself, which can only be emptied.
    func remove(_ target: Target) {
        guard !isBusy else { return }
        phase = .preparing
        Task {
            let plans = await Task.detached { () -> CleanupProposal.Plans in
                let findings = [TargetSurvey().measure(target)]
                let isTrash = target.key == Catalog.trashKey
                let plan = DeletionPlan.build(
                    from: findings,
                    selecting: .keys([target.key]),
                    mode: isTrash ? .permanent : .trash
                )
                return isTrash
                    ? CleanupProposal.Plans(toTrash: DeletionPlan(removals: []), emptyTrash: plan)
                    : CleanupProposal.Plans(toTrash: plan, emptyTrash: nil)
            }.value
            guard !plans.isEmpty else {
                self.phase = .nothingToDo
                return
            }
            self.run(plans, label: plans.emptiesTrash ? "Emptying the Trash…" : "Moving to the Trash…")
        }
    }

    private func run(_ plans: CleanupProposal.Plans, label: String) {
        phase = .running(label)
        Task {
            let outcome = await Task.detached { () -> Outcome in
                do {
                    var result = CleanupResult()
                    // Leftovers are found, not written down, so the engine's
                    // allowlist is found again too, from the disk as it is now.
                    let engine = DeletionEngine(catalog: Leftovers.fullCatalog())
                    // Caches first, so that when the Trash is emptied after
                    // them the space they held is freed in the same run.
                    if !plans.toTrash.isEmpty {
                        let report = try engine.execute(
                            plan: plans.toTrash,
                            approving: plans.toTrash.digest,
                            dryRun: false
                        )
                        // The baseline for a later refill reading. Losing it
                        // costs that reading, not the clean-up.
                        try? RefillLedger.recordClean(report)
                        result.trashed = report
                    }
                    if let emptyTrash = plans.emptyTrash, !emptyTrash.isEmpty {
                        result.emptied = try engine.execute(
                            plan: emptyTrash,
                            approving: emptyTrash.digest,
                            dryRun: false
                        )
                    }
                    return .finished(result)
                } catch {
                    return .failed(String(describing: error))
                }
            }.value

            switch outcome {
            case .finished(let result):
                self.phase = .finished(result)
                if !result.nothingMoved { self.didClean?() }
            case .failed(let message):
                self.phase = .failed(message)
            }
            let ended = self.whenRunEnds
            self.whenRunEnds = nil
            ended?()
        }
    }

    /// `execute` throws an untyped error, and `Error` is not `Sendable`, so the
    /// failure crosses back as text rather than as a value.
    private enum Outcome: Sendable {
        case finished(CleanupResult)
        case failed(String)
    }
}
