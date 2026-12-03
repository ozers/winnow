import Foundation
import Observation
import WinnowKit

/// Owns the catalog survey and the state the popover draws from.
@Observable
@MainActor
final class SurveyModel {
    private(set) var findings: [Finding] = []
    private(set) var isScanning = false
    private(set) var finishedAt: Date?
    /// Name of the target currently being measured, for the progress line.
    private(set) var measuring: String?

    /// What came back since each target was last cleaned, measured on this Mac.
    private(set) var refillReadings: [RefillReading] = []

    private var scan: Task<Void, Never>?

    init() {}

    /// Stands the model up already measured, for the snapshot harness. No
    /// production path uses it, so nothing gains a way to fake a survey.
    init(findings: [Finding], refillReadings: [RefillReading], finishedAt: Date?) {
        self.findings = findings
        self.refillReadings = refillReadings
        self.finishedAt = finishedAt
    }

    // MARK: - For the window, which lists everything

    /// Every measured item that stays freed, largest first, small ones
    /// included. The popover shows three of these; the window shows them all.
    var lasting: [Finding] {
        findings.filter {
            !$0.isAdviceOnly && !$0.target.isLeftover && $0.target.refill.isWorthCounting && $0.total.reclaimable > 0
        }
    }

    /// What apps that are no longer installed left behind, largest first.
    /// Kept out of the catalog's lists and totals: these are found, not
    /// written down, and nothing in them is ever cleaned by default.
    ///
    /// Only the ones worth a row: a container a removed app left with 16 KB
    /// in it is real, and not worth the read. The rest are in
    /// ``smallLeftovers``, counted and one click away, never dropped.
    var leftovers: [Finding] {
        allLeftovers.filter(Self.isWorthARow)
    }

    /// Leftovers too small to list by default.
    var smallLeftovers: [Finding] {
        allLeftovers.filter { !Self.isWorthARow($0) }
    }

    private var allLeftovers: [Finding] {
        findings.filter { $0.target.isLeftover && $0.total.reclaimable > 0 }
    }

    /// Big enough, or not about space at all: a launch agent is a kilobyte
    /// and is listed for what it keeps trying to run.
    private static func isWorthARow(_ finding: Finding) -> Bool {
        if case .leftover(_, _, _, .launchAgent) = finding.target.origin { return true }
        return finding.total.reclaimable >= noiseThreshold
    }

    /// Measured items that refill within minutes. Listed, never counted.
    var returning: [Finding] {
        findings.filter { !$0.isAdviceOnly && !$0.target.refill.isWorthCounting && $0.total.reclaimable > 0 }
    }

    /// What Clean Up would offer, from the last survey. The sheet measures
    /// afresh before anything is touched; this is for showing the figure.
    var proposal: CleanupProposal { CleanupProposal(findings: findings) }

    func finding(_ key: String) -> Finding? {
        findings.first { $0.target.key == key }
    }

    func reading(for key: String) -> RefillReading? {
        refillReadings.first { $0.key == key }
    }

    /// Below this an item is noise: it costs a row and saves nothing worth the
    /// read. Hidden rather than dropped, and the count is shown, because a tool
    /// that silently omits things teaches people not to trust its totals.
    static let noiseThreshold: Int64 = 10_000_000

    /// Items Winnow could delete, largest first.
    var cleanable: [Finding] {
        findings.filter { !$0.isAdviceOnly && !$0.target.isLeftover && $0.total.reclaimable >= Self.noiseThreshold }
    }

    /// Measured, real, and too small to be worth a row.
    var hiddenSmallItems: (count: Int, bytes: Int64) {
        let small = findings.filter {
            !$0.isAdviceOnly
                && !$0.target.isLeftover
                && $0.target.refill.isWorthCounting
                && $0.total.reclaimable > 0
                && $0.total.reclaimable < Self.noiseThreshold
        }
        return (small.count, small.reduce(0) { $0 + $1.total.reclaimable })
    }

    /// The lasting/returning split, computed by WinnowKit so the popover and
    /// the terminal can never disagree about the same disk.
    var totals: SurveyTotals { SurveyTotals(findings.filter { !$0.target.isLeftover }) }

    /// Items whose own tool has to do the removing.
    var advisory: [Finding] {
        findings.filter(\.isAdviceOnly)
    }

    /// Everything measurable that stays freed, including the rows too small to
    /// show, so the headline figure matches what a clean-up would actually leave
    /// freed. Caches that refill within minutes are in ``totals``.
    var reclaimableTotal: Int64 { totals.lasting }

    /// Locations the scan could not read. Each one makes the total a floor, so
    /// it is worth telling the user about rather than quietly absorbing.
    var unreadableLocations: [String] {
        let paths = findings
            .flatMap(\.gaps)
            .filter { $0.reason == .permissionDenied }
            .map(\.path)
        return Array(Set(paths)).sorted()
    }

    func refresh() {
        guard scan == nil else { return }
        scan = Task { [weak self] in
            await self?.performScan()
            self?.scan = nil
        }
    }

    func cancel() {
        scan?.cancel()
        scan = nil
        isScanning = false
        measuring = nil
    }

    private func performScan() async {
        isScanning = true
        measuring = nil
        defer {
            isScanning = false
            measuring = nil
        }

        // The survey is synchronous and syscall-bound, so it runs off the main
        // actor and reports progress back through a stream rather than by
        // reaching into @MainActor state from a background thread.
        let (progress, continuation) = AsyncStream<String>.makeStream(of: String.self)
        let survey = TargetSurvey()
        // User-initiated, not utility: someone is watching the window fill
        // in, and macOS throttles a utility task's disk reads hard enough on a
        // busy disk that a 15-second scan took over a minute.
        let work = Task.detached(priority: .userInitiated) { () -> ([Finding], [RefillReading]) in
            defer { continuation.finish() }
            let findings = survey.run(targets: Catalog.onThisMac()) { target in continuation.yield(target.title) }
            // Read alongside the survey, not from the popover: the comparison
            // has to use the scan that just ran, and reading a file is not
            // something a view body should do.
            return (findings, RefillReading.all(in: findings, ledger: RefillLedger.load()))
        }

        for await title in progress {
            measuring = title
        }

        let (result, readings) = await work.value
        guard !Task.isCancelled else { return }
        findings = result
        refillReadings = readings
        finishedAt = .now
    }
}

/// One target's refill reading, flattened for a list row.
struct RefillReading: Identifiable, Sendable {
    var id: String { key }
    let key: String
    let title: String
    let observation: RefillObservation

    /// Every target with a reading, the most refilled first. One function, so
    /// the popover and the snapshot harness cannot word or order it apart.
    nonisolated static func all(in findings: [Finding], ledger: RefillLedger, now: Date = .now) -> [RefillReading] {
        findings
            .compactMap { finding in
                ledger.observation(for: finding, now: now).map {
                    RefillReading(key: finding.target.key, title: finding.target.title, observation: $0)
                }
            }
            .sorted { $0.observation.fraction > $1.observation.fraction }
    }
}
