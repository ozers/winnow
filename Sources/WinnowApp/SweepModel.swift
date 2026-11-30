import Foundation
import Observation
import WinnowKit

/// Drives the one destructive thing this app can do.
///
/// Two rules shape it. First, a single click never deletes: the button builds a
/// plan and shows it, and a second, differently-worded button carries it out.
/// Second, the plan the user approves is the plan that runs — ``DeletionPlan``
/// carries a digest of exactly its own removals, and the engine refuses
/// anything else, so a rescan between the review and the click cannot quietly
/// swap one list for another.
///
/// It is owned by the app, not the popover. A `MenuBarExtra` window is torn
/// down every time it closes, so state living in the view would lose a sweep
/// the moment the user clicked somewhere else. Here the sweep survives that,
/// and the report is waiting when they come back.
@Observable
@MainActor
final class SweepModel {

    enum Phase {
        case idle
        /// Measured, and there was nothing to offer. Said out loud rather than
        /// dropping the user back on an unchanged button.
        case nothingToDo
        /// Measured and listed, nothing touched.
        case reviewing(DeletionPlan, offered: [Finding])
        case preparing
        case running
        case finished(DeletionReport)
        case failed(String)
    }

    private(set) var phase: Phase = .idle

    /// The phase is settable only at construction, so a snapshot harness or a
    /// test can stand the panel up in a given state without any production
    /// path gaining a way to fake one.
    init(phase: Phase = .idle) {
        self.phase = phase
    }

    /// Catalog keys the user has unticked. Can only narrow the sweep: the
    /// selection below is still the gate.
    var excluded: Set<String> = []

    /// What the app is willing to offer at all.
    ///
    /// The same set the CLI sweeps by default, and for the same reason: it is
    /// the only one safe to put behind a single button. Anything that costs a
    /// rebuild, and anything only the user can judge — simulator data, Android
    /// virtual devices — is reachable from `winnow sweep --only` and not from
    /// here. A GUI checkbox is one click; `--only` is a sentence you have to
    /// mean.
    private static let selection: DeletionPlan.Selection = .selfRebuilding

    /// Moving to the Trash, never unlinking. The app has no permanent-delete
    /// path at all: the undo is the whole reason this is safe to offer.
    private static let mode: RemovalMode = .trash

    /// Called once a sweep has actually moved something, so the measured list
    /// behind the panel is not left showing sizes that no longer exist.
    var didSweep: (@MainActor () -> Void)?

    var isIdle: Bool {
        if case .idle = phase { return true }
        return false
    }

    var isBusy: Bool {
        switch phase {
        case .preparing, .running: return true
        default: return false
        }
    }

    /// Measures afresh and builds a plan from what is on disk now.
    ///
    /// It does not reuse the popover's survey. That one can be minutes old, and
    /// a review panel listing sizes from before the last build is a review of
    /// something that no longer exists.
    func review() {
        guard !isBusy else { return }
        phase = .preparing
        Task {
            let findings = await Task.detached { TargetSurvey().run() }.value
            // Rows with nothing in them are admitted by the selection but
            // contribute no removal, so they would be ticked boxes that do
            // nothing.
            let offered = Self.selection.offered(from: findings)
                .filter { $0.total.reclaimable > 0 }
            self.excluded = []
            let plan = DeletionPlan.build(
                from: findings,
                selecting: Self.selection,
                mode: Self.mode
            )
            self.phase = plan.isEmpty ? .nothingToDo : .reviewing(plan, offered: offered)
        }
    }

    /// Rebuilds the plan after a tick changes, so the digest always belongs to
    /// the list the user is looking at.
    func toggle(_ key: String) {
        guard case .reviewing(_, let offered) = phase else { return }
        if excluded.contains(key) {
            excluded.remove(key)
        } else {
            excluded.insert(key)
        }
        let findings = offered
        let plan = DeletionPlan.build(
            from: findings,
            selecting: Self.selection,
            mode: Self.mode,
            excluding: excluded
        )
        phase = .reviewing(plan, offered: offered)
    }

    func cancel() {
        guard !isBusy else { return }
        excluded = []
        phase = .idle
    }

    /// Carries out the reviewed plan, and nothing else.
    func apply() {
        guard case .reviewing(let plan, _) = phase, !plan.isEmpty else { return }
        phase = .running
        let digest = plan.digest
        Task {
            let outcome = await Task.detached { () -> Outcome in
                do {
                    let report = try DeletionEngine().execute(
                        plan: plan,
                        approving: digest,
                        dryRun: false
                    )
                    // The baseline for a later refill reading. Losing it
                    // costs that reading, not the sweep, so it is not allowed
                    // to turn a finished sweep into a failed one.
                    try? RefillLedger.recordSweep(report)
                    return .finished(report)
                } catch {
                    return .failed(String(describing: error))
                }
            }.value

            switch outcome {
            case .finished(let report):
                self.phase = .finished(report)
                if !report.removed.isEmpty { self.didSweep?() }
            case .failed(let message):
                self.phase = .failed(message)
            }
        }
    }

    /// `execute` throws an untyped error, and `Error` is not `Sendable`, so the
    /// failure crosses back as text rather than as a value.
    private enum Outcome: Sendable {
        case finished(DeletionReport)
        case failed(String)
    }
}
