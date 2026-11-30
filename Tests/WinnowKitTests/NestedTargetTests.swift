import Foundation
import Testing
@testable import WinnowKit

/// `~/Library/Caches` is a target, and fourteen other targets live inside it.
/// Cleaning the container by name once took all of them — rebuild-cost ones
/// included — while the plan showed a figure that left their bytes out: 7,6 MB
/// approved, 280 MB moved. These tests hold each target to its own bytes.
@Suite struct NestedTargetTests {

    private func withScratch(_ body: (String) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-nested-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try body(base.path.hasPrefix("/var/") ? "/private" + base.path : base.resolvingSymlinksInPath().path)
    }

    private func write(_ path: String, kb: Int) throws {
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        try Data(repeating: 0x42, count: kb * 1024).write(to: URL(fileURLWithPath: path))
    }

    private func target(_ key: String, _ path: String, tier: Tier = .regenerating, keep: Bool = true) -> Target {
        Target(
            key: key,
            title: key,
            producer: "the test suite",
            paths: [path],
            tier: tier,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "the test remakes it"),
            consequence: "Nothing; this is a test fixture.",
            preservesContainer: keep
        )
    }

    /// Caches/loose.bin            — the container's own
    /// Caches/Tool/data.bin        — the container's own
    /// Caches/Google/Chrome/c.bin  — the nested target's
    /// Caches/Google/Other/o.bin   — inside a held entry: nobody's
    private func layout(_ root: String) throws -> (catalog: [Target], caches: String) {
        let caches = root + "/Caches"
        try write(caches + "/loose.bin", kb: 16)
        try write(caches + "/Tool/data.bin", kb: 32)
        try write(caches + "/Google/Chrome/c.bin", kb: 256)
        try write(caches + "/Google/Other/o.bin", kb: 8)
        let catalog = [
            target("all", caches),
            target("chrome", caches + "/Google/Chrome", tier: .rebuildCost),
        ]
        return (catalog, caches)
    }

    @Test("a container is measured without the entries other targets own")
    func surveyCountsOwnBytes() throws {
        try withScratch { root in
            let (catalog, _) = try layout(root)
            let byKey = Dictionary(uniqueKeysWithValues: TargetSurvey().run(targets: catalog)
                .map { ($0.target.key, $0.total.reclaimable) })

            let all = try #require(byKey["all"])
            let chrome = try #require(byKey["chrome"])
            #expect(chrome >= 256 * 1024)
            // loose + Tool, and nothing from Google: not Chrome, not Other.
            #expect(all >= 48 * 1024)
            #expect(all < 48 * 1024 + 8 * 1024)
        }
    }

    @Test("cleaning the container by name leaves another target's folder alone")
    func cleanLeavesNestedTarget() throws {
        try withScratch { root in
            let (catalog, caches) = try layout(root)
            let findings = TargetSurvey().run(targets: catalog)
            let plan = DeletionPlan.build(from: findings, selecting: .keys(["all"]), mode: .permanent)
            let report = try DeletionEngine(catalog: catalog)
                .execute(plan: plan, approving: plan.digest, dryRun: false)

            let fm = FileManager.default
            #expect(fm.fileExists(atPath: caches + "/Google/Chrome/c.bin"), "an unnamed rebuild-cost target was cleaned")
            #expect(fm.fileExists(atPath: caches + "/Google/Other/o.bin"))
            #expect(!fm.fileExists(atPath: caches + "/loose.bin"))
            #expect(!fm.fileExists(atPath: caches + "/Tool"))

            // Held back is not "skipped": nothing failed, so nothing reads as
            // partly done.
            let outcome = try #require(report.removed.first)
            #expect(outcome.skipped.isEmpty)
            #expect(report.partial.isEmpty)
        }
    }

    @Test("what the plan shows is what moves")
    func planFigureMatchesWhatMoved() throws {
        try withScratch { root in
            let (catalog, caches) = try layout(root)
            let findings = TargetSurvey().run(targets: catalog)
            let plan = DeletionPlan.build(from: findings, selecting: .keys(["all"]), mode: .permanent)
            let shown = plan.totalMeasured

            let before = try #require(TargetSurvey.scanAsSurveyed(caches, for: "all", in: catalog))
            _ = try DeletionEngine(catalog: catalog).execute(plan: plan, approving: plan.digest, dryRun: false)
            let after = try #require(TargetSurvey.scanAsSurveyed(caches, for: "all", in: catalog))

            #expect(before.reclaimable == shown)
            #expect(before.reclaimable - after.reclaimable == shown)
        }
    }

    @Test("a directory that would take another target with it is not removed whole")
    func wholeRemovalRefused() throws {
        try withScratch { root in
            let (_, caches) = try layout(root)
            let catalog = [
                target("all", caches, keep: false),
                target("chrome", caches + "/Google/Chrome"),
            ]
            let findings = TargetSurvey().run(targets: catalog)
            let plan = DeletionPlan.build(from: findings, selecting: .keys(["all"]), mode: .permanent)
            let report = try DeletionEngine(catalog: catalog)
                .execute(plan: plan, approving: plan.digest, dryRun: false)

            #expect(report.removed.isEmpty)
            guard case .refused(.holdsOtherTargets(let names)) = report.outcomes.first?.result else {
                Issue.record("expected a refusal, got \(String(describing: report.outcomes.first?.result))")
                return
            }
            #expect(names == ["Google"])
            #expect(FileManager.default.fileExists(atPath: caches + "/loose.bin"))
        }
    }

    @Test("held-back names are the top-level entry, only for nested paths that exist")
    func heldBackNames() throws {
        try withScratch { root in
            let caches = root + "/Caches"
            try write(caches + "/Google/Chrome/c.bin", kb: 1)
            try write(caches + "/Homebrew/h.bin", kb: 1)
            let catalog = [
                target("all", caches),
                target("chrome", caches + "/Google/Chrome"),
                target("brew", caches + "/Homebrew"),
                target("firefox", caches + "/Firefox"),
                target("sibling", root + "/Caches-old/thing"),
            ]
            #expect(CatalogAccess.heldBack(under: caches, in: catalog, excluding: "all") == ["Google", "Homebrew"])
            #expect(CatalogAccess.heldBack(under: caches + "/Homebrew", in: catalog, excluding: "brew").isEmpty)
        }
    }

    @Test("no catalog target that removes a directory whole contains another target")
    func catalogHasNoWholeRemovalOverNested() {
        for target in Catalog.targets where !target.preservesContainer {
            for pattern in target.paths {
                for path in TargetSurvey.expand(pattern) {
                    let held = CatalogAccess.heldBack(under: path, in: Catalog.targets, excluding: target.key)
                    #expect(held.isEmpty, "\(target.key) at \(path) would take \(held) with it")
                }
            }
        }
    }
}
