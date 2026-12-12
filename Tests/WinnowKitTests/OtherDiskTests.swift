import Foundation
import Testing
@testable import WinnowKit

/// A Flutter SDK on an external disk was counted as space this Mac would get
/// back, and cleaning it moved it to that disk's own Trash, which nothing here
/// empties: 1,79 GB promised, none of it freed anywhere.
@Suite struct OtherDiskTests {

    private func withFixture(_ body: (_ path: String, _ target: Target) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-disk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.path.hasPrefix("/var/") ? "/private" + base.path : base.path
        try Data(repeating: 0x42, count: 64 * 1024).write(to: URL(fileURLWithPath: root + "/blob.bin"))
        try body(root, Target(
            key: "sdk",
            title: "SDK",
            producer: "the test suite",
            paths: [root],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "the test remakes it"),
            consequence: "Nothing; this is a test fixture."
        ))
    }

    private func device(of path: String) -> Int32 {
        var info = stat()
        lstat(path, &info)
        return info.st_dev
    }

    @Test("a path on another disk is named, not counted")
    func setAside() throws {
        try withFixture { path, target in
            let survey = TargetSurvey(homeDevice: device(of: path) + 1)
            let finding = try #require(survey.run(targets: [target]).first)

            #expect(finding.located.isEmpty)
            #expect(finding.total.reclaimable == 0)
            #expect(finding.asScanned.isEmpty)
            #expect(finding.elsewhere.map(\.path) == [path])
            #expect(try #require(finding.elsewhere.first).total.reclaimable >= 64 * 1024)
            #expect(SurveyTotals([finding]).lasting == 0)
            #expect([finding].elsewhereSummary() != nil)
        }
    }

    @Test("nothing on another disk reaches a plan, even by name")
    func neverPlanned() throws {
        try withFixture { path, target in
            let findings = TargetSurvey(homeDevice: device(of: path) + 1).run(targets: [target])

            #expect(DeletionPlan.build(from: findings, selecting: .keys(["sdk"]), mode: .trash).isEmpty)
            #expect(DeletionPlan.build(from: findings, selecting: .keys(["sdk"]), mode: .permanent).isEmpty)
            let proposal = CleanupProposal(findings: findings)
            #expect(proposal.isEmpty)
            #expect(proposal.optional.isEmpty)
        }
    }

    @Test("a path on the home disk is counted as before")
    func sameDisk() throws {
        try withFixture { path, target in
            let finding = try #require(TargetSurvey(homeDevice: device(of: path)).run(targets: [target]).first)

            #expect(finding.elsewhere.isEmpty)
            #expect(finding.located.map(\.path) == [path])
            #expect(finding.total.reclaimable >= 64 * 1024)
            #expect([finding].elsewhereSummary() == nil)
        }
    }

    @Test("one path named twice on another disk is summed once")
    func noDoubleCount() throws {
        try withFixture { path, target in
            var twin = target
            twin.key = "twin"
            let survey = TargetSurvey(homeDevice: device(of: path) + 1)
            let bytes = { (findings: [Finding]) in
                findings.flatMap(\.elsewhere).reduce(0) { $0 + $1.total.reclaimable }
            }
            #expect(bytes(survey.run(targets: [target, twin])) == bytes(survey.run(targets: [target])))
        }
    }
}
