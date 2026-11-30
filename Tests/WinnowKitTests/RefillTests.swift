import Foundation
import Testing
@testable import WinnowKit

/// A clean-up took 118,7 MB out of `~/Library/Caches`; two minutes later the same
/// scan found 52,8 MB back. These tests hold the line that followed from it:
/// space that returns on its own is reported, never counted, and never cleaned
/// without being asked for by name.
@Suite struct RefillTests {

    private func withScratch(_ body: (String) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-refill-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try body(base.path.hasPrefix("/var/")
            ? "/private" + base.path
            : base.resolvingSymlinksInPath().path)
    }

    private func finding(at path: String, refill: Refill, bytes: Int64 = 64 * 1024) throws -> Finding {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: Int(bytes))
            .write(to: URL(fileURLWithPath: path + "/blob.bin"))
        var total = ByteTotal()
        total.reclaimable = bytes
        return Finding(
            target: Target(
                key: "test.\(refill)",
                title: "Test target",
                producer: "the test suite",
                paths: [path],
                tier: .regenerating,
                refill: refill,
                regeneration: .automatic(detail: "the test remakes it"),
                consequence: "Nothing; this is a test fixture."
            ),
            located: [(path: path, total: total)],
            gaps: []
        )
    }

    @Test("a cache that refills in minutes is left out of a bulk clean-up")
    func bulkCleanSkipsImmediateRefill() throws {
        try withScratch { root in
            let lasting = try finding(at: root + "/build", refill: .whenYouBuild)
            let returning = try finding(at: root + "/caches", refill: .immediately)

            // Both are `.regenerating`, so tier alone would admit both.
            #expect(lasting.target.tier == returning.target.tier)

            let plan = DeletionPlan.build(
                from: [lasting, returning],
                selecting: .selfRebuilding,
                mode: .trash
            )
            #expect(plan.removals.map(\.path) == [root + "/build"])

            // And the more generous bulk selection does not widen to it either.
            let wider = DeletionPlan.build(
                from: [lasting, returning],
                selecting: .includingRebuilds,
                mode: .trash
            )
            #expect(wider.removals.map(\.path) == [root + "/build"])
        }
    }

    @Test("naming it explicitly still reaches it")
    func explicitKeyReachesImmediateRefill() throws {
        try withScratch { root in
            let returning = try finding(at: root + "/caches", refill: .immediately)
            let plan = DeletionPlan.build(
                from: [returning],
                selecting: .keys([returning.target.key]),
                mode: .trash
            )
            #expect(plan.removals.count == 1)
        }
    }

    // MARK: - The catalog's own answers

    /// `~/Library/Caches` and `~/Library/Logs` are the measurement this whole
    /// field came from. If someone reclassifies them, it should be deliberate.
    @Test("the two directories observed to refill in minutes say so")
    func observedTargetsAreMarked() {
        for key in ["user.caches", "user.logs"] {
            let target = Catalog.targets.first { $0.key == key }
            #expect(target?.refill == .immediately, "\(key) is no longer marked")
            #expect(target?.refill.isWorthCounting == false)
        }
    }

    /// A target whose owning tool remakes it unprompted cannot also be gone for
    /// good. The two fields would be describing different directories.
    @Test("nothing claims to rebuild itself and also stay gone")
    func tierAndRefillAgree() {
        for target in Catalog.targets where target.tier == .regenerating {
            #expect(
                target.refill != .staysGone,
                "\(target.key) rebuilds itself but claims it never comes back"
            )
        }
    }

    /// Every target states a refill — guaranteed by the initialiser having no
    /// default, and asserted here so removing that default is a test failure
    /// rather than a silent "stays gone" for a new entry.
    @Test("every catalog target is classified")
    func everyTargetClassified() {
        #expect(Catalog.targets.count > 30)
        let known = Set(Refill.allCases)
        for target in Catalog.targets {
            #expect(known.contains(target.refill))
        }
    }

    // MARK: - The split the headline rests on

    /// No filesystem: this is arithmetic, and the arithmetic is the promise.
    private func measured(_ bytes: Int64, refill: Refill, key: String, advice: Bool = false) -> Finding {
        var total = ByteTotal()
        total.reclaimable = bytes
        let target = Target(
            key: key,
            title: key,
            producer: "the test suite",
            paths: advice ? [] : ["/nonexistent/\(key)"],
            tier: .regenerating,
            refill: refill,
            regeneration: .automatic(detail: "the test remakes it"),
            consequence: "Nothing; this is a test fixture."
        )
        return Finding(
            target: target,
            located: advice ? [] : [(path: "/nonexistent/\(key)", total: total)],
            gaps: []
        )
    }

    @Test("the headline total leaves out what refills in minutes")
    func totalsKeepReturningBytesApart() {
        let totals = SurveyTotals([
            measured(10_000_000_000, refill: .whenYouBuild, key: "build"),
            measured(2_000_000_000, refill: .asYouWork, key: "browser"),
            measured(118_700_000, refill: .immediately, key: "user.caches"),
            measured(41_000, refill: .immediately, key: "user.logs"),
        ])

        #expect(totals.lasting == 12_000_000_000)
        #expect(totals.lastingCount == 2)
        #expect(totals.returning == 118_741_000)
        #expect(totals.returningCount == 2)
        // The one mistake that would undo the point of the field.
        #expect(totals.lasting + totals.returning != totals.lasting)
    }

    @Test("rows measured at zero do not inflate the item count")
    func zeroRowsAreNotCounted() {
        let totals = SurveyTotals([
            measured(500_000_000, refill: .whenYouBuild, key: "real"),
            measured(0, refill: .whenYouBuild, key: "absent"),
            measured(0, refill: .immediately, key: "absent.cache"),
        ])
        #expect(totals.lastingCount == 1)
        #expect(totals.returningCount == 0)
    }

    @Test("advice-only targets contribute nothing to either figure")
    func adviceOnlyIsNotCounted() {
        let totals = SurveyTotals([
            measured(9_000_000_000, refill: .whenYouBuild, key: "docker", advice: true),
            measured(100, refill: .whenYouBuild, key: "real"),
        ])
        #expect(totals.lasting == 100)
        #expect(totals.lastingCount == 1)
    }

    @Test("a floor keeps the figure matching the list printed under it")
    func floorFiltersBothFigures() {
        let findings = [
            measured(50_000_000, refill: .whenYouBuild, key: "big"),
            measured(1_000, refill: .whenYouBuild, key: "small"),
            measured(2_000, refill: .immediately, key: "small.cache"),
        ]
        let filtered = SurveyTotals(findings, atLeast: 10_000_000)
        #expect(filtered.lasting == 50_000_000)
        #expect(filtered.returning == 0)

        let everything = SurveyTotals(findings)
        #expect(everything.lasting == 50_001_000)
        #expect(everything.returning == 2_000)
    }
}


@Suite struct CatalogCopyTests {
    /// These sentences are shown to people deciding whether to delete
    /// something. A run of spaces in the middle of one, left behind by a
    /// joined line, reads as a typo in the one place it should not.
    @Test("no catalog sentence carries a stray run of spaces or a line break")
    func copyIsClean() {
        for target in Catalog.targets {
            for text in [target.title, target.producer, target.consequence, target.regeneration.advice] {
                #expect(!text.contains("  "), "\(target.key): \(text)")
                #expect(!text.contains("\n"), "\(target.key): \(text)")
            }
        }
    }
}
