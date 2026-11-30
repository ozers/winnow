import Foundation
import Testing
@testable import WinnowKit

/// The deletion engine is the only part of Winnow that can ruin someone's day,
/// so these tests are mostly about what it *refuses* to do. Each one describes
/// a way a careless cleaner deletes the wrong thing.
@Suite struct DeletionTests {

    // MARK: - Scaffolding

    private func withScratch(_ body: (String) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-delete-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        // Resolve /var -> /private/var so paths match what the engine reads back.
        try body(base.path.hasPrefix("/var/")
            ? "/private" + base.path
            : base.resolvingSymlinksInPath().path)
    }

    private func makeCache(at path: String, bytes: Int = 64 * 1024) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: bytes)
            .write(to: URL(fileURLWithPath: path + "/blob.bin"))
    }

    /// A catalog containing exactly one target, pointed at the scratch path.
    private func catalog(for path: String, tier: Tier = .regenerating, preservesContainer: Bool = true) -> [Target] {
        [Target(
            key: "test.cache",
            title: "Test cache",
            producer: "the test suite",
            paths: [path],
            tier: tier,
            regeneration: .automatic(detail: "the test remakes it"),
            consequence: "Nothing; this is a test fixture.",
            preservesContainer: preservesContainer
        )]
    }

    private func plan(for path: String, mode: RemovalMode, preservesContainer: Bool = true) throws -> DeletionPlan {
        let identity = try #require(Removal.identity(of: path))
        var measured = ByteTotal()
        measured.reclaimable = 64 * 1024
        return DeletionPlan(removals: [PlannedRemoval(
            targetKey: "test.cache",
            path: path,
            identity: identity,
            measured: measured,
            mode: mode,
            preservesContainer: preservesContainer
        )])
    }

    // MARK: - It does the job

    @Test("permanent removal empties the directory and puts it back")
    func permanentRemovalKeepsContainer() throws {
        try withScratch { root in
            let cache = root + "/Caches"
            try makeCache(at: cache)

            let plan = try plan(for: cache, mode: .permanent)
            let engine = DeletionEngine(catalog: catalog(for: cache))
            let report = try engine.execute(plan: plan, approving: plan.digest, dryRun: false)

            #expect(report.removed.count == 1)
            #expect(report.leftovers.isEmpty)
            // The directory survives; its contents do not.
            #expect(FileManager.default.fileExists(atPath: cache))
            let remaining = try FileManager.default.contentsOfDirectory(atPath: cache)
            #expect(remaining.isEmpty, "left behind: \(remaining)")
        }
    }

    @Test("the container is not recreated when the target does not want it")
    func permanentRemovalCanRemoveContainer() throws {
        try withScratch { root in
            let cache = root + "/Caches"
            try makeCache(at: cache)

            let plan = try plan(for: cache, mode: .permanent, preservesContainer: false)
            let engine = DeletionEngine(catalog: catalog(for: cache, preservesContainer: false))
            _ = try engine.execute(plan: plan, approving: plan.digest, dryRun: false)

            #expect(!FileManager.default.fileExists(atPath: cache))
        }
    }

    @Test("trash removal is recoverable and says the space is not free yet")
    func trashRemovalIsRecoverable() throws {
        try withScratch { root in
            let cache = root + "/Caches"
            try makeCache(at: cache)

            let plan = try plan(for: cache, mode: .trash)
            let engine = DeletionEngine(catalog: catalog(for: cache))
            let report = try engine.execute(plan: plan, approving: plan.digest, dryRun: false)

            let outcome = try #require(report.removed.first)
            guard case .removed(.trash, let trashedAt) = outcome.result else {
                Issue.record("expected a trash removal, got \(outcome.result)")
                return
            }
            let url = try #require(trashedAt, "the Trash location should be reported back")
            // It keeps its own name there, not the internal staging name.
            #expect(url.lastPathComponent.hasPrefix("Caches"))
            #expect(report.trashedBytes == 64 * 1024)

            // Don't leave test rubbish in the user's Trash.
            try? FileManager.default.removeItem(at: url)
        }
    }

    @Test("a dry run reports what would happen and changes nothing")
    func dryRunTouchesNothing() throws {
        try withScratch { root in
            let cache = root + "/Caches"
            try makeCache(at: cache)

            let plan = try plan(for: cache, mode: .permanent)
            let engine = DeletionEngine(catalog: catalog(for: cache))
            let report = try engine.execute(plan: plan, approving: plan.digest)

            #expect(report.wasDryRun)
            #expect(report.removed.isEmpty)
            #expect(FileManager.default.fileExists(atPath: cache + "/blob.bin"))
        }
    }

    // MARK: - It refuses

    @Test("a plan that changed since it was approved is rejected outright")
    func approvalIsBoundToTheExactPlan() throws {
        try withScratch { root in
            let cache = root + "/Caches"
            try makeCache(at: cache)

            let shown = try plan(for: cache, mode: .permanent)
            // The user approved the plan above; this is a different one.
            let swapped = DeletionPlan(removals: [])

            let engine = DeletionEngine(catalog: catalog(for: cache))
            #expect(throws: DeletionEngine.Rejection.self) {
                _ = try engine.execute(plan: swapped, approving: shown.digest, dryRun: false)
            }
            #expect(FileManager.default.fileExists(atPath: cache + "/blob.bin"))
        }
    }

    @Test("a path swapped out after planning is refused, not deleted")
    func identityChangeIsRefused() throws {
        try withScratch { root in
            let cache = root + "/Caches"
            try makeCache(at: cache)
            let plan = try plan(for: cache, mode: .permanent)

            // Something replaces the directory between the scan and the sweep:
            // a build finishes, a tool recreates its cache. The new directory
            // has a different inode and was never measured.
            try FileManager.default.removeItem(atPath: cache)
            try makeCache(at: cache)
            try Data("fresh".utf8).write(to: URL(fileURLWithPath: cache + "/new.bin"))

            let engine = DeletionEngine(catalog: catalog(for: cache))
            let report = try engine.execute(plan: plan, approving: plan.digest, dryRun: false)

            let outcome = try #require(report.refused.first)
            guard case .refused(.changedSincePlanned) = outcome.result else {
                Issue.record("expected an identity refusal, got \(outcome.result)")
                return
            }
            #expect(FileManager.default.fileExists(atPath: cache + "/new.bin"))
        }
    }

    @Test("a symlink standing where the directory was is refused")
    func symlinkIsRefused() throws {
        try withScratch { root in
            let cache = root + "/Caches"
            let precious = root + "/precious"
            try makeCache(at: cache)
            try makeCache(at: precious)

            let plan = try plan(for: cache, mode: .permanent)

            // The classic way a cleaner deletes the wrong tree: the path it
            // measured is replaced by a link to somewhere that matters.
            try FileManager.default.removeItem(atPath: cache)
            try FileManager.default.createSymbolicLink(atPath: cache, withDestinationPath: precious)

            let engine = DeletionEngine(catalog: catalog(for: cache))
            let report = try engine.execute(plan: plan, approving: plan.digest, dryRun: false)

            #expect(report.removed.isEmpty)
            let outcome = try #require(report.refused.first)
            // lstat sees the link itself, so this is caught as a symlink
            // rather than as an identity change — the earlier, clearer refusal.
            guard case .refused(.isSymlink) = outcome.result else {
                Issue.record("expected isSymlink, got \(outcome.result)")
                return
            }
            // The thing the link pointed at is untouched.
            #expect(FileManager.default.fileExists(atPath: precious + "/blob.bin"))
        }
    }

    @Test("a path no catalog entry covers is refused even inside a valid plan")
    func pathOutsideCatalogIsRefused() throws {
        try withScratch { root in
            let cache = root + "/Caches"
            let elsewhere = root + "/SomewhereElse"
            try makeCache(at: cache)
            try makeCache(at: elsewhere)

            // A caller hands the engine a removal it did not build.
            let plan = try plan(for: elsewhere, mode: .permanent)
            let engine = DeletionEngine(catalog: catalog(for: cache))
            let report = try engine.execute(plan: plan, approving: plan.digest, dryRun: false)

            let outcome = try #require(report.refused.first)
            guard case .refused(.notInCatalog) = outcome.result else {
                Issue.record("expected notInCatalog, got \(outcome.result)")
                return
            }
            #expect(FileManager.default.fileExists(atPath: elsewhere + "/blob.bin"))
        }
    }

    @Test("the never-delete floor outranks the catalog")
    func protectedPathIsRefusedEvenIfCatalogued() throws {
        let documents = ProtectedPaths.expand("~/Documents")
        let identity = Removal.identity(of: documents)
        try #require(identity != nil, "no Documents folder to test against")

        var measured = ByteTotal()
        measured.reclaimable = 1_000
        let plan = DeletionPlan(removals: [PlannedRemoval(
            targetKey: "test.cache",
            path: documents,
            identity: identity!,
            measured: measured,
            mode: .permanent,
            preservesContainer: true
        )])

        // Even with a catalog that deliberately points at it.
        let engine = DeletionEngine(catalog: [Target(
            key: "test.cache",
            title: "Hostile entry",
            producer: "the test suite",
            paths: [documents],
            tier: .regenerating,
            regeneration: .none,
            consequence: "This entry should never be honoured."
        )])
        let report = try engine.execute(plan: plan, approving: plan.digest, dryRun: false)

        let outcome = try #require(report.outcomes.first)
        guard case .refused(.protectedPath) = outcome.result else {
            Issue.record("expected protectedPath, got \(outcome.result)")
            return
        }
    }

    // MARK: - Selection policy

    @Test("a bulk sweep never reaches the tiers that need a human")
    func bulkSelectionExcludesRiskyTiers() {
        let risky = Catalog.targets.filter { $0.tier == .userDecision || $0.tier == .explicit }
        #expect(!risky.isEmpty, "the catalog should contain items a sweep must not touch")

        for target in risky {
            let finding = Finding(target: target, located: [], gaps: [])
            #expect(!DeletionPlan.Selection.selfRebuilding.admits(finding))
            #expect(!DeletionPlan.Selection.includingRebuilds.admits(finding))
            // Only naming it explicitly gets you there.
            #expect(DeletionPlan.Selection.keys([target.key]).admits(finding))
        }
    }

    @Test("advice-only targets are never planned for deletion")
    func adviceOnlyTargetsAreNeverPlanned() {
        let findings = Catalog.commandOnly.map { Finding(target: $0, located: [], gaps: []) }
        let plan = DeletionPlan.build(
            from: findings,
            selecting: .keys(Set(findings.map(\.target.key))),
            mode: .permanent
        )
        #expect(plan.isEmpty)
    }
}

@Suite struct DeletionOrderTests {

    @Test("a nested entry is removed before the directory that contains it")
    func deepestPathsGoFirst() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-order-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.resolvingSymlinksInPath().path

        // The shape the real catalog produces: a broad cache directory with a
        // specifically-catalogued cache inside it.
        let caches = root + "/Caches"
        let inner = caches + "/Chrome"
        try FileManager.default.createDirectory(atPath: inner, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 2048).write(to: URL(fileURLWithPath: inner + "/blob.bin"))
        try Data(repeating: 1, count: 1024).write(to: URL(fileURLWithPath: caches + "/other.bin"))

        func removal(_ path: String) throws -> PlannedRemoval {
            var measured = ByteTotal()
            measured.reclaimable = 1024
            return PlannedRemoval(
                targetKey: path,
                path: path,
                identity: try #require(Removal.identity(of: path)),
                measured: measured,
                mode: .permanent,
                preservesContainer: true
            )
        }

        // Deliberately listed parent-first, which is the order that would
        // produce a misleading report if the engine did not reorder.
        let plan = DeletionPlan(removals: [try removal(caches), try removal(inner)])

        let catalog = [caches, inner].map { path in
            Target(
                key: path,
                title: path,
                producer: "the test suite",
                paths: [path],
                tier: .regenerating,
                regeneration: .automatic(detail: "test"),
                consequence: "test fixture"
            )
        }

        let report = try DeletionEngine(catalog: catalog)
            .execute(plan: plan, approving: plan.digest, dryRun: false)

        #expect(report.removed.count == 2, "both entries should report a real removal")
        #expect(report.refused.isEmpty, "nothing should be reported as already gone")
        #expect(FileManager.default.fileExists(atPath: caches))
        #expect(try FileManager.default.contentsOfDirectory(atPath: caches).isEmpty)
    }
}
