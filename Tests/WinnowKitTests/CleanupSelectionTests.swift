import Foundation
import Testing
@testable import WinnowKit

/// The menu bar app offers tick boxes. These hold the two things that must be
/// true for that to be safe: unticking can only narrow the clean-up, and a plan
/// the user changed is not the plan they already approved.
@Suite struct CleanupSelectionTests {

    private func withScratch(_ body: (String) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-clean-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try body(base.path.hasPrefix("/var/")
            ? "/private" + base.path
            : base.resolvingSymlinksInPath().path)
    }

    private func finding(
        at path: String,
        key: String,
        tier: Tier,
        advice: Bool = false
    ) throws -> Finding {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 64 * 1024)
            .write(to: URL(fileURLWithPath: path + "/blob.bin"))
        var total = ByteTotal()
        total.reclaimable = 64 * 1024
        return Finding(
            target: Target(
                key: key,
                title: key,
                producer: "the test suite",
                paths: advice ? [] : [path],
                tier: tier,
                refill: .whenYouBuild,
                regeneration: .automatic(detail: "the test remakes it"),
                consequence: "Nothing; this is a test fixture."
            ),
            located: [(path: path, total: total)],
            gaps: []
        )
    }

    @Test("unticking a row takes it out of the plan")
    func excludingNarrowsThePlan() throws {
        try withScratch { root in
            let keep = try finding(at: root + "/keep", key: "a", tier: .regenerating)
            let drop = try finding(at: root + "/drop", key: "b", tier: .regenerating)

            let full = DeletionPlan.build(from: [keep, drop], selecting: .selfRebuilding, mode: .trash)
            #expect(full.removals.count == 2)

            let narrowed = DeletionPlan.build(
                from: [keep, drop],
                selecting: .selfRebuilding,
                mode: .trash,
                excluding: ["b"]
            )
            #expect(narrowed.removals.map(\.targetKey) == ["a"])
        }
    }

    /// The reason the app builds its tick boxes from `offered(from:)` and not
    /// from the survey: a riskier target must stay unreachable from a click,
    /// whatever is passed as excluded.
    @Test("exclusion cannot widen a clean-up past what the selection admits")
    func exclusionCannotWiden() throws {
        try withScratch { root in
            let safe = try finding(at: root + "/safe", key: "safe", tier: .regenerating)
            let yours = try finding(at: root + "/avd", key: "yours", tier: .userDecision)

            let offered = DeletionPlan.Selection.selfRebuilding.offered(from: [safe, yours])
            #expect(offered.map(\.target.key) == ["safe"])

            // Even with an empty exclusion set, and even asking for the risky
            // key to be "not excluded", the selection is still the gate.
            let plan = DeletionPlan.build(
                from: [safe, yours],
                selecting: .selfRebuilding,
                mode: .trash,
                excluding: []
            )
            #expect(plan.removals.map(\.targetKey) == ["safe"])
        }
    }

    @Test("advice-only rows are never offered as tick boxes")
    func adviceOnlyIsNotOffered() throws {
        try withScratch { root in
            let advisory = try finding(
                at: root + "/docker",
                key: "docker",
                tier: .regenerating,
                advice: true
            )
            #expect(DeletionPlan.Selection.selfRebuilding.offered(from: [advisory]).isEmpty)
        }
    }

    /// The approval digest is the whole mechanism behind a GUI clean: the user
    /// looks at a list, and only that list can run. Changing a tick has to
    /// change the digest, or an approval would survive the edit.
    @Test("changing a tick changes the digest the engine will accept")
    func tickingChangesTheDigest() throws {
        try withScratch { root in
            let a = try finding(at: root + "/a", key: "a", tier: .regenerating)
            let b = try finding(at: root + "/b", key: "b", tier: .regenerating)

            let reviewed = DeletionPlan.build(from: [a, b], selecting: .selfRebuilding, mode: .trash)
            let edited = DeletionPlan.build(
                from: [a, b],
                selecting: .selfRebuilding,
                mode: .trash,
                excluding: ["b"]
            )
            #expect(reviewed.digest != edited.digest)

            // And the engine refuses the edited plan under the old approval.
            let engine = DeletionEngine(catalog: [a.target, b.target])
            #expect(throws: DeletionEngine.Rejection.self) {
                _ = try engine.execute(plan: edited, approving: reviewed.digest, dryRun: false)
            }
            // Nothing was touched by the refusal.
            #expect(FileManager.default.fileExists(atPath: root + "/a/blob.bin"))
            #expect(FileManager.default.fileExists(atPath: root + "/b/blob.bin"))
        }
    }
}
