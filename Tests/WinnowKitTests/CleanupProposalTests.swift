import Foundation
import Testing
@testable import WinnowKit

/// A one-click clean-up decides by kind. These tests hold the two things that
/// makes dangerous: a switch reaching something a bulk clean-up may not touch,
/// and the Trash being emptied without having been asked for.
@Suite struct CleanupProposalTests {

    private func withScratch(_ body: (String) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-cleanup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try body(base.path.hasPrefix("/var/") ? "/private" + base.path : base.resolvingSymlinksInPath().path)
    }

    private func finding(
        _ key: String,
        at path: String,
        tier: Tier,
        refill: Refill = .whenYouBuild,
        kb: Int = 64
    ) throws -> Finding {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: kb * 1024).write(to: URL(fileURLWithPath: path + "/blob.bin"))
        var total = ByteTotal()
        total.reclaimable = Int64(kb) * 1024
        return Finding(
            target: Target(
                key: key,
                title: key,
                producer: "the test suite",
                paths: [path],
                tier: tier,
                refill: refill,
                regeneration: .automatic(detail: "the test remakes it"),
                consequence: "Nothing; this is a test fixture."
            ),
            located: [(path: path, total: total)],
            gaps: []
        )
    }

    private func fixture(_ root: String) throws -> [Finding] {
        [
            try finding("cache", at: root + "/cache", tier: .regenerating, kb: 10),
            try finding("build", at: root + "/build", tier: .rebuildCost, kb: 20),
            try finding("devices", at: root + "/devices", tier: .userDecision, refill: .staysGone, kb: 40),
            try finding("noisy", at: root + "/noisy", tier: .regenerating, refill: .immediately, kb: 80),
            try finding(Catalog.trashKey, at: root + "/Trash", tier: .userDecision, refill: .staysGone, kb: 160),
        ]
    }

    @Test("findings fall into the three groups, and judgement calls into none")
    func grouping() throws {
        try withScratch { root in
            let proposal = CleanupProposal(findings: try fixture(root))

            #expect(proposal.bucket(.caches)?.findings.map(\.target.key) == ["cache"])
            #expect(proposal.bucket(.rebuilds)?.findings.map(\.target.key) == ["build"])
            #expect(proposal.bucket(.trash)?.findings.map(\.target.key) == [Catalog.trashKey])
            // The user-decision item is counted as undecided; the cache that
            // refills in minutes is not counted anywhere.
            #expect(proposal.undecidedBytes == 40 * 1024)
        }
    }

    @Test("the defaults clean everything that comes back, and the Trash")
    func defaults() throws {
        try withScratch { root in
            let proposal = CleanupProposal(findings: try fixture(root))
            #expect(CleanupProposal.defaultGroups == [.caches, .trash, .rebuilds, .superseded])
            #expect(proposal.bytes(enabling: CleanupProposal.defaultGroups) == (10 + 20 + 160) * 1024)

            let plans = proposal.plans(enabling: CleanupProposal.defaultGroups)
            #expect(Set(plans.toTrash.removals.map(\.targetKey)) == ["cache", "build"])
            #expect(plans.emptyTrash?.removals.map(\.targetKey) == [Catalog.trashKey])
        }
    }

    @Test("no combination of switches reaches a judgement call or a cache that refills in minutes")
    func gateHolds() throws {
        try withScratch { root in
            let proposal = CleanupProposal(findings: try fixture(root))
            let plans = proposal.plans(enabling: Set(CleanupProposal.Group.allCases))
            let touched = Set(plans.toTrash.removals.map(\.targetKey))
                .union(plans.emptyTrash?.removals.map(\.targetKey) ?? [])
            #expect(touched == ["cache", "build", Catalog.trashKey])
        }
    }

    @Test("caches go to the Trash; only the Trash itself is removed for good")
    func modes() throws {
        try withScratch { root in
            let proposal = CleanupProposal(findings: try fixture(root))
            let plans = proposal.plans(enabling: Set(CleanupProposal.Group.allCases))
            #expect(plans.toTrash.removals.allSatisfy { $0.mode == .trash })
            #expect(plans.emptyTrash?.removals.allSatisfy { $0.mode == .permanent && $0.targetKey == Catalog.trashKey } == true)
        }
    }

    @Test("judgement calls are offered by name, and stay out unless named")
    func optionalItems() throws {
        try withScratch { root in
            let proposal = CleanupProposal(findings: try fixture(root))
            #expect(proposal.optional.map(\.target.key) == ["devices"])

            // Every group on, nothing named: the item is untouched.
            let all = Set(CleanupProposal.Group.allCases)
            #expect(!proposal.plans(enabling: all).toTrash.removals.contains { $0.targetKey == "devices" })

            // Named: it goes to the Trash, like everything but the Trash.
            let named = proposal.plans(enabling: [], including: ["devices"])
            #expect(named.toTrash.removals.map(\.targetKey) == ["devices"])
            #expect(named.toTrash.removals.allSatisfy { $0.mode == .trash })
            #expect(proposal.bytes(enabling: [], including: ["devices"]) == 40 * 1024)
        }
    }

    @Test("naming something that is not an optional item does nothing")
    func namingCannotWiden() throws {
        try withScratch { root in
            let proposal = CleanupProposal(findings: try fixture(root))
            // A cache that refills in minutes, the Trash, a grouped cache and
            // a key that does not exist.
            let plans = proposal.plans(enabling: [], including: ["noisy", Catalog.trashKey, "cache", "nonsense"])
            #expect(plans.isEmpty)
            #expect(proposal.bytes(enabling: [], including: ["noisy", Catalog.trashKey, "cache"]) == 0)
        }
    }

    @Test("switching the Trash off leaves it alone")
    func trashOff() throws {
        try withScratch { root in
            let proposal = CleanupProposal(findings: try fixture(root))
            let plans = proposal.plans(enabling: [.caches, .rebuilds])
            #expect(plans.emptyTrash == nil)
            #expect(!plans.emptiesTrash)
            #expect(!plans.toTrash.removals.contains { $0.targetKey == Catalog.trashKey })
        }
    }

    @Test("rebuilds alone does not drag the self-rebuilding caches in")
    func rebuildsOnly() throws {
        try withScratch { root in
            let proposal = CleanupProposal(findings: try fixture(root))
            let plans = proposal.plans(enabling: [.rebuilds])
            #expect(plans.toTrash.removals.map(\.targetKey) == ["build"])
        }
    }

    @Test("nothing switched on plans nothing")
    func nothingEnabled() throws {
        try withScratch { root in
            let plans = CleanupProposal(findings: try fixture(root)).plans(enabling: [])
            #expect(plans.isEmpty)
        }
    }

    @Test("the Trash cannot be planned into the Trash")
    func trashIntoTrash() throws {
        try withScratch { root in
            let plan = DeletionPlan.build(
                from: try fixture(root),
                selecting: .keys([Catalog.trashKey]),
                mode: .trash
            )
            #expect(plan.isEmpty)
        }
    }

    @Test("an empty Trash is still offered, so cleaned caches can be freed in the same run")
    func emptyTrashStillOffered() throws {
        try withScratch { root in
            var findings = try fixture(root)
            // Empty the fixture's Trash and say so in the measurement.
            try FileManager.default.removeItem(atPath: root + "/Trash/blob.bin")
            let index = try #require(findings.firstIndex { $0.target.key == Catalog.trashKey })
            findings[index].located[0].total = ByteTotal()

            let proposal = CleanupProposal(findings: findings)
            #expect(proposal.bucket(.trash) != nil)

            // With caches going in, the Trash is planned for emptying…
            #expect(proposal.plans(enabling: [.caches, .trash]).emptiesTrash)
            // …and with nothing going in, an empty Trash is left alone.
            #expect(!proposal.plans(enabling: [.trash]).emptiesTrash)
        }
    }

    @Test("a Trash that cannot be read is not offered")
    func unreadableTrash() throws {
        try withScratch { root in
            var findings = try fixture(root)
            let index = try #require(findings.firstIndex { $0.target.key == Catalog.trashKey })
            findings[index].located[0].total = ByteTotal()
            findings[index].gaps = [Gap(path: root + "/Trash", reason: .permissionDenied)]

            let proposal = CleanupProposal(findings: findings)
            #expect(proposal.bucket(.trash) == nil)
            #expect(proposal.trashIsUnreadable)
            #expect(proposal.plans(enabling: CleanupProposal.defaultGroups).emptyTrash == nil)
        }
    }

    // Asking for access is the answer to one of these and not the other.
    @Test("a Trash that is not there is not reported as unreadable")
    func missingTrash() throws {
        try withScratch { root in
            var findings = try fixture(root)
            let index = try #require(findings.firstIndex { $0.target.key == Catalog.trashKey })
            findings[index].located = []
            findings[index].gaps = []

            let proposal = CleanupProposal(findings: findings)
            #expect(proposal.bucket(.trash) == nil)
            #expect(!proposal.trashIsUnreadable)
        }
    }

    @Test("a readable Trash is not reported as unreadable")
    func readableTrashIsKnown() throws {
        try withScratch { root in
            let proposal = CleanupProposal(findings: try fixture(root))
            #expect(proposal.bucket(.trash) != nil)
            #expect(!proposal.trashIsUnreadable)
        }
    }

    @Test("emptying really empties, and keeps the folder")
    func emptying() throws {
        try withScratch { root in
            let findings = try fixture(root)
            let trash = root + "/Trash"
            let catalog = findings.map(\.target)
            let plans = CleanupProposal(findings: findings).plans(enabling: [.trash])
            let plan = try #require(plans.emptyTrash)
            let report = try DeletionEngine(catalog: catalog)
                .execute(plan: plan, approving: plan.digest, dryRun: false)

            #expect(report.removed.count == 1)
            #expect(FileManager.default.fileExists(atPath: trash))
            #expect(try FileManager.default.contentsOfDirectory(atPath: trash).isEmpty)
            // And nothing else was touched.
            #expect(FileManager.default.fileExists(atPath: root + "/cache/blob.bin"))
        }
    }
}
