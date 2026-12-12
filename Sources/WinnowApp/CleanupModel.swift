import Foundation
import Observation
import WinnowKit

/// What a clean-up did: up to two engine runs, read as one outcome.
struct CleanupResult: Sendable {
    /// Caches moved to the Trash.
    var trashed: DeletionReport?
    /// The Trash, emptied.
    var emptied: DeletionReport?
    /// What to call each item, by catalog key. Taken from the review, since
    /// half of these are found rather than written down.
    var titles: [String: String] = [:]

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

    var spaceBefore: VolumeSpace? { reports.first?.spaceBefore }
    var spaceAfter: VolumeSpace? { reports.last?.spaceAfter }

    struct Item: Identifiable {
        let id: String
        let title: String
        let bytes: Int64
    }

    /// What was removed, one line per item, largest first. Measured sizes, so
    /// they add up to the plan rather than to ``observedFreed``.
    var items: [Item] {
        let bytes = Dictionary(
            reports.flatMap(\.removed).map { ($0.targetKey, $0.movedBytes) },
            uniquingKeysWith: +
        )
        return bytes
            .filter { $0.value > 0 }
            .map { key, bytes in
                let title = key == Catalog.trashKey ? "Already in the Trash" : titles[key] ?? key
                return Item(id: key, title: title, bytes: bytes)
            }
            .sorted { ($0.bytes, $1.title) > ($1.bytes, $0.title) }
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

    /// How far the measuring before a review has got. `nil` until the list of
    /// things to measure is known.
    struct Measuring: Equatable {
        var title: String
        var done: Int
        var total: Int

        var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }
    }

    private(set) var measuring: Measuring?

    /// How far a run that empties the Trash has got, read from the volume:
    /// what is free now against what was free when it began.
    struct Freeing: Equatable {
        var freed: Int64
        var expected: Int64

        /// Never quite full: other things use the disk meanwhile, so reaching
        /// the planned figure does not mean the run is over.
        var fraction: Double {
            expected > 0 ? min(0.98, max(0, Double(freed) / Double(expected))) : 0
        }
    }

    private(set) var freeing: Freeing?

    /// The phase is settable only at construction, so the snapshot harness
    /// can stand the sheet up in a given state without any production path
    /// gaining a way to fake one.
    init(
        phase: Phase = .idle,
        enabled: Set<CleanupProposal.Group> = CleanupProposal.defaultGroups,
        named: Set<String> = [],
        measuring: Measuring? = nil,
        freeing: Freeing? = nil
    ) {
        self.phase = phase
        self.measuring = measuring
        self.freeing = freeing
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
            let findings = await self.measureEverything()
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
        guard case .reviewing(let proposal, let plans) = phase, !plans.isEmpty else { return }
        let findings = proposal.buckets.flatMap(\.findings) + proposal.optional
        let titles = Dictionary(findings.map { ($0.target.key, $0.target.title) }, uniquingKeysWith: { first, _ in first })
        run(plans, titles: titles, label: plans.emptiesTrash ? "Cleaning up…" : "Moving to the Trash…")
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
            self.run(plans, titles: [target.key: target.title], label: plans.emptiesTrash ? "Emptying the Trash…" : "Moving to the Trash…")
        }
    }

    /// Measures the whole catalog, saying what it is on.
    private func measureEverything() async -> [Finding] {
        measuring = nil
        defer { measuring = nil }
        let targets = await Task.detached { Catalog.onThisMac() }.value
        let (progress, continuation) = AsyncStream<String>.makeStream(of: String.self)
        let work = Task.detached(priority: .userInitiated) {
            defer { continuation.finish() }
            return TargetSurvey().run(targets: targets) { continuation.yield($0.title) }
        }
        var started = 0
        for await title in progress {
            measuring = Measuring(title: title, done: started, total: targets.count)
            started += 1
        }
        return await work.value
    }

    /// Reads the volume twice a second while a run lasts, so the sheet can
    /// show space coming back instead of a spinner.
    ///
    /// Not private, so the snapshot harness can run it: nothing it draws does.
    func watchSpace(expecting expected: Int64) async {
        let read = { @Sendable in (try? VolumeSpace.of(path: "/"))?.strictlyFree }
        guard let before = await Task.detached(operation: read).value else { return }
        freeing = Freeing(freed: 0, expected: expected)
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            // Cancelled is checked after the reading, so one still under way
            // when the run ends cannot bring the figure back.
            guard let now = await Task.detached(operation: read).value, !Task.isCancelled else { continue }
            // Only ever forwards: a download elsewhere is not this going back.
            // Read first, then written whole. Reading `freeing` inside an
            // assignment to `freeing?.freed` is an overlapping access, which
            // Swift stops the app for.
            let furthest = max(freeing?.freed ?? 0, now - before)
            freeing = Freeing(freed: furthest, expected: expected)
        }
    }

    private func run(_ plans: CleanupProposal.Plans, titles: [String: String], label: String) {
        phase = .running(label)
        freeing = nil
        // Moving things to the Trash frees nothing, so there is nothing to watch.
        let watch = plans.emptiesTrash
            ? Task { await watchSpace(expecting: plans.toTrash.totalMeasured + (plans.emptyTrash?.totalMeasured ?? 0)) }
            : nil
        Task {
            let outcome = await Task.detached { () -> Outcome in
                do {
                    var result = CleanupResult(titles: titles)
                    // Leftovers are found, not written down, so the engine's
                    // allowlist is found again too, from the disk as it is now.
                    let engine = DeletionEngine(catalog: Catalog.onThisMac())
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

            watch?.cancel()
            self.freeing = nil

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
