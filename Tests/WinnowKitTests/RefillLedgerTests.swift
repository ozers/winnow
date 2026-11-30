import Foundation
import Testing
@testable import WinnowKit

/// `Refill` is what the catalog claims; the ledger is what this Mac shows.
/// These tests are about the ways a refill reading goes wrong: a baseline
/// assumed rather than measured, a path that could not be read summed as if
/// it were empty, a reading taken before anything had time to happen.
@Suite struct RefillLedgerTests {

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func bytes(_ n: Int64) -> ByteTotal {
        var total = ByteTotal()
        total.reclaimable = n
        return total
    }

    private func target(_ key: String = "test.cache", paths: [String] = ["/x"]) -> Target {
        Target(
            key: key,
            title: "Test cache",
            producer: "the test suite",
            paths: paths,
            tier: .regenerating,
            refill: .immediately,
            regeneration: .automatic(detail: "the test remakes it"),
            consequence: "Nothing; this is a test fixture."
        )
    }

    private func finding(_ key: String = "test.cache", scanned: [String: Int64]) -> Finding {
        Finding(
            target: target(key, paths: Array(scanned.keys)),
            located: [],
            gaps: [],
            asScanned: scanned.mapValues(bytes)
        )
    }

    private func report(_ removals: [(path: String, moved: Int64)], dryRun: Bool = false) -> DeletionReport {
        DeletionReport(
            outcomes: removals.map {
                RemovalOutcome(
                    targetKey: "test.cache",
                    path: $0.path,
                    measured: bytes($0.moved),
                    result: dryRun ? .simulated(mode: .permanent) : .removed(mode: .permanent, trashedAt: nil)
                )
            },
            spaceBefore: nil,
            spaceAfter: nil,
            leftovers: [],
            wasDryRun: dryRun
        )
    }

    // MARK: - Against a real clean-up

    @Test("a real clean-up, a refill, and a survey agree on what came back")
    func endToEnd() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-ledger-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.path.hasPrefix("/var/") ? "/private" + base.path : base.resolvingSymlinksInPath().path
        let cache = root + "/Caches"

        try FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 64 * 1024).write(to: URL(fileURLWithPath: cache + "/old.bin"))

        let catalog = [target(paths: [cache])]
        let findings = TargetSurvey().run(targets: catalog)
        let plan = DeletionPlan.build(from: findings, selecting: .keys(["test.cache"]), mode: .permanent)
        let report = try DeletionEngine(catalog: catalog)
            .execute(plan: plan, approving: plan.digest, dryRun: false)
        #expect(report.removed.count == 1)

        var ledger = RefillLedger()
        ledger.record(report, at: t0)
        let entry = try #require(ledger.entries[cache])
        #expect(entry.residual == 0)
        #expect(entry.moved >= 64 * 1024)

        // Half of it comes back.
        try Data(repeating: 0x43, count: 32 * 1024).write(to: URL(fileURLWithPath: cache + "/new.bin"))
        let later = TargetSurvey().measure(catalog[0])
        let seen = try #require(ledger.observation(for: later, now: t0 + 120))

        #expect(seen.returned >= 32 * 1024)
        #expect(seen.returned < 64 * 1024)
        #expect(seen.elapsed == 120)
    }

    // MARK: - The baseline

    @Test("what a clean-up could not move is the baseline, not refill")
    func residualIsMeasured() throws {
        var ledger = RefillLedger()
        // Ten protected kilobytes stay through the clean-up.
        ledger.record(report([("/x", 100_000)]), at: t0, scan: { _, _ in self.bytes(10_000) })

        let seen = try #require(ledger.observation(for: finding(scanned: ["/x": 15_000]), now: t0 + 600))
        #expect(seen.returned == 5_000)
        #expect(seen.moved == 100_000)
    }

    @Test("an unreadable baseline records nothing rather than assuming zero")
    func unreadableBaseline() {
        var ledger = RefillLedger()
        ledger.record(report([("/x", 100_000)]), at: t0, scan: { _, _ in nil })
        #expect(ledger.entries.isEmpty)
    }

    @Test("a clean-up that moved nothing, or did not run, leaves no reading")
    func nothingToMeasureAgainst() {
        var ledger = RefillLedger()
        ledger.record(report([("/x", 0)]), at: t0, scan: { _, _ in self.bytes(0) })
        ledger.record(report([("/y", 5_000)], dryRun: true), at: t0, scan: { _, _ in self.bytes(0) })
        #expect(ledger.entries.isEmpty)
    }

    @Test("cleaning a path again drops its old baseline even when nothing new is recorded")
    func staleBaselineIsDropped() {
        var ledger = RefillLedger()
        ledger.record(report([("/x", 100_000)]), at: t0, scan: { _, _ in self.bytes(0) })
        ledger.record(report([("/x", 100_000)]), at: t0 + 3_600, scan: { _, _ in nil })
        #expect(ledger.entries.isEmpty)
    }

    // MARK: - The reading

    @Test("no reading in the first minute, and none against a clock moved back")
    func tooSoon() {
        var ledger = RefillLedger()
        ledger.record(report([("/x", 100_000)]), at: t0, scan: { _, _ in self.bytes(0) })
        let found = finding(scanned: ["/x": 50_000])

        #expect(ledger.observation(for: found, now: t0 + 30) == nil)
        #expect(ledger.observation(for: found, now: t0 - 3_600) == nil)
        #expect(ledger.observation(for: found, now: t0 + 60) != nil)
    }

    @Test("a path the survey could not read voids the reading instead of counting as empty")
    func unreadableNow() {
        var ledger = RefillLedger()
        ledger.record(report([("/x", 100_000), ("/y", 100_000)]), at: t0, scan: { _, _ in self.bytes(0) })

        // /y is missing from what the survey could read.
        let partial = Finding(
            target: target(paths: ["/x", "/y"]),
            located: [],
            gaps: [],
            asScanned: ["/x": bytes(80_000)]
        )
        #expect(ledger.observation(for: partial, now: t0 + 600) == nil)
    }

    @Test("a folder emptied by hand cannot cancel out one that refilled")
    func perPathReturn() throws {
        var ledger = RefillLedger()
        ledger.record(report([("/x", 100_000), ("/y", 100_000)]), at: t0, scan: { path, _ in
            self.bytes(path == "/x" ? 40_000 : 0)
        })
        // /x lost its residual, /y refilled 30 KB.
        let seen = try #require(ledger.observation(for: finding(scanned: ["/x": 0, "/y": 30_000]), now: t0 + 600))
        #expect(seen.returned == 30_000)
        #expect(seen.moved == 200_000)
    }

    @Test("only the latest clean-up of a target is read")
    func latestCleanOnly() throws {
        var ledger = RefillLedger()
        ledger.record(report([("/x", 100_000)]), at: t0, scan: { _, _ in self.bytes(0) })
        ledger.record(report([("/y", 20_000)]), at: t0 + 3_600, scan: { _, _ in self.bytes(0) })

        let seen = try #require(ledger.observation(
            for: finding(scanned: ["/x": 90_000, "/y": 5_000]),
            now: t0 + 7_200
        ))
        #expect(seen.moved == 20_000)
        #expect(seen.returned == 5_000)
        #expect(seen.elapsed == 3_600)
    }

    @Test("another target's clean-up is not this target's reading")
    func keyedByTarget() {
        var ledger = RefillLedger()
        ledger.record(report([("/x", 100_000)]), at: t0, scan: { _, _ in self.bytes(0) })
        #expect(ledger.observation(for: finding("other.cache", scanned: ["/x": 50_000]), now: t0 + 600) == nil)
    }

    // MARK: - Wording

    @Test("the sentence says what was seen and when, coarsely")
    func summary() {
        let back = RefillObservation(cleanedAt: t0, elapsed: 130, moved: 118_700_000, returned: 52_800_000)
        #expect(back.summary.hasSuffix("back 2 minutes after the last clean-up (44%)"))

        let none = RefillObservation(cleanedAt: t0, elapsed: 3 * 86_400 + 100, moved: 1_000, returned: 0)
        #expect(none.summary == "nothing back 3 days after the last clean-up")

        // More than was moved is accumulation, not a return of 2240%.
        let more = RefillObservation(cleanedAt: t0, elapsed: 24 * 60, moved: 7_600_000, returned: 169_700_000)
        #expect(more.summary.hasSuffix("built up 24 minutes after the last clean-up, which moved 7,6 MB")
            || more.summary.hasSuffix("built up 24 minutes after the last clean-up, which moved 7.6 MB"))
        #expect(!more.summary.contains("%"))

        #expect(back.shortSummary == "44% back after 2 minutes")
        #expect(none.shortSummary == "Nothing back after 3 days")
        #expect(more.shortSummary.hasSuffix("built up after 24 minutes"))

        #expect(RefillObservation.duration(60) == "1 minute")
        #expect(RefillObservation.duration(3_600) == "1 hour")
        #expect(RefillObservation.duration(47 * 3_600) == "47 hours")
        #expect(RefillObservation.duration(48 * 3_600) == "2 days")
    }

    // MARK: - Storage

    @Test("the ledger survives a round trip, and a damaged file reads as empty")
    func storage() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-ledger-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("nested/refill-ledger.json")

        var ledger = RefillLedger()
        ledger.record(report([("/x", 100_000)]), at: t0, scan: { _, _ in self.bytes(1_000) })
        try ledger.save(to: url)
        #expect(RefillLedger.load(from: url) == ledger)

        // A ledger from before the measure changed: no schema field.
        try Data(#"{"entries":{"/x":{"moved":1,"path":"/x","residual":0,"cleanedAt":"2026-11-30T13:00:37Z","targetKey":"k"}}}"#.utf8)
            .write(to: url)
        #expect(RefillLedger.load(from: url).entries.isEmpty)

        try Data("{ not json".utf8).write(to: url)
        #expect(RefillLedger.load(from: url).entries.isEmpty)
        #expect(RefillLedger.load(from: dir.appendingPathComponent("absent.json")).entries.isEmpty)
    }

    @Test("no catalog entry can clean the ledger away")
    func ledgerIsOnTheFloor() {
        let path = RefillLedger.defaultURL.path
        #expect(ProtectedPaths.isDeletionBlocked(path))
        #expect(!CatalogAccess.isPermittedException(path))
    }
}
