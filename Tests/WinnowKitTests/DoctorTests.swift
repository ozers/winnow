import Foundation
import Testing
@testable import WinnowKit

/// Answers from a script instead of from this Mac, so a Spotlight that works
/// on the machine running the tests cannot hide a doctor that never notices
/// when it does not.
private struct ScriptedRunner: CommandRunner {
    var answers: [String: CommandOutcome]

    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) -> CommandOutcome {
        let tool = (executable as NSString).lastPathComponent
        return answers[tool] ?? .failedToLaunch("not scripted: \(tool)")
    }
}

/// `mdutil -s -a` as printed on the Mac this was written on, where indexing
/// of the data volume really was off.
private let recordedMdutil = """
/:
\tIndex is read-only.
/System/Volumes/Data:
\tIndexing disabled.
/System/Volumes/Preboot:
\tIndexing enabled.
/Volumes/External:
\tIndexing enabled.
/Volumes/Installer:
\tIndexing disabled.

"""

@Suite struct SpotlightDoctorTests {

    @Test("mdutil's own status lines are read as what they say")
    func parsesRecordedOutput() {
        let statuses = MdutilParser.parse(recordedMdutil)
        #expect(statuses.map(\.path) == [
            "/", "/System/Volumes/Data", "/System/Volumes/Preboot", "/Volumes/External", "/Volumes/Installer",
        ])
        #expect(statuses[0].state == .readOnly)
        #expect(statuses[1].state == .disabled)
        #expect(statuses[3].state == .enabled)
    }

    @Test("an unfamiliar status is kept verbatim, not mapped to a guess")
    func unknownStateIsKept() {
        let statuses = MdutilParser.parse("/Volumes/X:\n\tSomething new.\n")
        #expect(statuses.first?.state == .unrecognised("Something new."))
        let volume = SpotlightDoctor.judge(path: "/Volumes/X", name: "X", holdsHome: false,
                                           state: .unrecognised("Something new."), probe: .notAsked)
        #expect(volume.verdict == .unknown)
        #expect(volume.remedies.isEmpty)
    }

    @Test("when mdutil has no state to give, search is tried and its result is the answer")
    func unknownStateIsTried() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("winnow-doctor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Projects"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        func verdict(mdfind: CommandOutcome) throws -> SpotlightVolume {
            let doctor = SpotlightDoctor(
                runner: ScriptedRunner(answers: [
                    "mdutil": .finished(status: 0, stdout: "/System/Volumes/Data:\n\tError: unknown indexing state.\n"),
                    "mdfind": mdfind,
                ]),
                home: home.path, now: Date().addingTimeInterval(7200)
            )
            return try #require(doctor.diagnose().volumes.first)
        }

        #expect(try verdict(mdfind: .finished(status: 0, stdout: "1\n")).verdict == .working)
        #expect(try verdict(mdfind: .timedOut).verdict == .unknown)

        let broken = try verdict(mdfind: .finished(status: 0, stdout: "0\n"))
        #expect(broken.verdict == .incomplete)
        #expect(broken.explanation.contains("unknown indexing state"))
        // The one that erases nothing comes first.
        #expect(broken.remedies.map(\.command) == [
            "sudo mdutil -i on /System/Volumes/Data", "sudo mdutil -E /System/Volumes/Data",
        ])
    }

    @Test("the never-index opt-out is recognised before the generic 'disabled' line")
    func neverIndexFile() {
        let line = "\tIndexing and searching disabled because of \".metadata_never_index\" file at root of volume."
        #expect(IndexingState(mdutilLine: line) == .neverIndexFile)
    }

    @Test("indexing off on the home volume is a finding, with a command it does not run")
    func homeVolumeOff() throws {
        let doctor = SpotlightDoctor(
            runner: ScriptedRunner(answers: ["mdutil": .finished(status: 0, stdout: recordedMdutil)])
        )
        let report = doctor.diagnose()
        #expect(report.failure == nil)

        // Preboot and the sealed system volume are Apple's plumbing.
        #expect(!report.volumes.contains { $0.path == "/System/Volumes/Preboot" })
        #expect(!report.volumes.contains { $0.path == "/" })

        let data = try #require(report.volumes.first { $0.holdsHome })
        #expect(data.verdict == .off)
        #expect(data.probe == .notAsked)
        #expect(data.remedies == [Remedy(
            command: "sudo mdutil -i on /System/Volumes/Data",
            why: data.remedies[0].why,
            needsAdmin: true
        )])
    }

    @Test("an enabled index that cannot find what is on disk is reported, not passed")
    func enabledButEmpty() {
        let volume = SpotlightDoctor.judge(path: "/Volumes/Ext", name: "Ext", holdsHome: false,
                                           state: .enabled, probe: .missing(["Photos"]))
        #expect(volume.verdict == .incomplete)
        #expect(volume.remedies.map(\.command) == ["sudo mdutil -E /Volumes/Ext"])
        #expect(volume.remedies.allSatisfy { $0.needsAdmin })
        // Search Privacy exclusions look the same from outside; say so.
        #expect(volume.explanation.contains("Search Privacy"))
    }

    @Test("an index that did not answer is unknown, never working")
    func silenceIsNotHealth() {
        for probe in [SpotlightProbe.unanswered, .nothingToAsk] {
            let volume = SpotlightDoctor.judge(path: "/Volumes/Ext", name: "Ext", holdsHome: false,
                                               state: .enabled, probe: probe)
            #expect(volume.verdict == .unknown)
        }
    }

    @Test("an mdutil that hangs is reported as a failure, not as an empty, healthy list")
    func hungMdutil() {
        let report = SpotlightDoctor(runner: ScriptedRunner(answers: ["mdutil": .timedOut])).diagnose()
        #expect(report.volumes.isEmpty)
        #expect(report.failure != nil)
    }

    @Test("probes skip young items, ~/Library and names that are query syntax")
    func probeSelection() {
        let now = Date()
        let old = now.addingTimeInterval(-7200)
        let picked = SpotlightDoctor.pickProbes([
            (name: "Library", created: old),
            (name: "fresh", created: now.addingTimeInterval(-60)),
            (name: "star*", created: old),
            (name: "Documents", created: old),
            (name: "Desktop", created: old),
        ], now: now, settleTime: 3600)
        #expect(picked == ["Desktop", "Documents"])
    }

    @Test("a probe that finds its item proves the index answers")
    func probeFinds() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-doctor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Projects"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let runner = ScriptedRunner(answers: [
            "mdutil": .finished(status: 0, stdout: "/System/Volumes/Data:\n\tIndexing enabled. \n"),
            "mdfind": .finished(status: 0, stdout: "1\n"),
        ])
        // Pretend it is tomorrow, so the folder just made counts as settled.
        let doctor = SpotlightDoctor(runner: runner, home: home.path, now: Date().addingTimeInterval(86_400))
        let data = try #require(doctor.diagnose().volumes.first)
        #expect(data.probe == .found("Projects"))
        #expect(data.verdict == .working)
    }

    @Test("paths with spaces are quoted in the commands handed to the user")
    func quoting() {
        #expect(SpotlightDoctor.shellQuoted("/Volumes/External") == "/Volumes/External")
        #expect(SpotlightDoctor.shellQuoted("/Volumes/My Disk") == "'/Volumes/My Disk'")
        #expect(SpotlightDoctor.shellQuoted("/Volumes/Bob's") == #"'/Volumes/Bob'\''s'"#)
    }

    @Test("no catalog target reaches a Spotlight index, and the floor guards the per-user one")
    func catalogStaysOutOfSpotlight() {
        let coreSpotlight = ProtectedPaths.expand("~/Library/Metadata/CoreSpotlight")
        #expect(ProtectedPaths.isDeletionBlocked(coreSpotlight))
        #expect(ProtectedPaths.isDeletionBlocked(coreSpotlight + "/index.spotlightV3"))

        let indexes = [coreSpotlight, "/System/Volumes/Data/.Spotlight-V100", "/.Spotlight-V100"]
        for target in Catalog.targets {
            for pattern in target.paths {
                let root = ProtectedPaths.expand(pattern)
                // Unresolvable on this Mac (no Flutter SDK): reaches nothing.
                guard !root.isEmpty else { continue }
                for index in indexes {
                    // Neither the index itself nor anything that contains it.
                    let reaches = index == root || index.hasPrefix(root + "/") || root.hasPrefix(index + "/")
                    #expect(!reaches, "\(target.key) reaches the Spotlight index at \(index)")
                }
            }
        }
    }
}

@Suite struct SpaceDoctorTests {

    private func space(free: Int64, finder: Int64? = nil) -> VolumeSpace {
        VolumeSpace(total: 245_000_000_000, strictlyFree: free,
                    availableForImportantUsage: finder ?? free, volumeName: "Test",
                    isAPFS: true, tracksClones: false)
    }

    @Test("levels follow strict free space, not Finder's figure")
    func levelsUseStrictFree() {
        let policy = LowSpacePolicy()
        // Finder would say 20 GB because of purgeable space; that is not room
        // a write can use now.
        #expect(SpaceDoctor.level(of: space(free: 9_000_000_000, finder: 20_000_000_000), policy: policy) == .low)
        #expect(SpaceDoctor.level(of: space(free: 4_000_000_000), policy: policy) == .critical)
        #expect(SpaceDoctor.level(of: space(free: 40_000_000_000), policy: policy) == .fine)
    }

    @Test("fine space carries no warnings and no commands")
    func fineIsQuiet() {
        let report = SpaceDoctor.judge(space: space(free: 40_000_000_000), policy: LowSpacePolicy(),
                                       swap: SwapUsage(total: 1, used: 1), localSnapshots: [],
                                       stagedUpdates: nil)
        #expect(report.risks.isEmpty)
        #expect(report.remedies.isEmpty)
    }

    @Test("low space explains the risk and offers a preview, never a silent action")
    func lowSpaceAdvice() {
        let report = SpaceDoctor.judge(space: space(free: 9_000_000_000), policy: LowSpacePolicy(),
                                       swap: SwapUsage(total: 9_400_000_000, used: 7_000_000_000),
                                       localSnapshots: [], stagedUpdates: MeasuredSize(bytes: 0, isFloor: false))
        #expect(report.level == .low)
        #expect(report.risks.contains { $0.contains("update") })
        #expect(report.risks.contains { $0.contains("Swap already takes") })
        #expect(report.remedies.map(\.command) == ["winnow clean"])
    }

    @Test("snapshot advice appears only when there are snapshots to thin")
    func snapshotAdvice() {
        let names = SpaceDoctor.parseSnapshots("""
            Snapshots for disk /:
            com.apple.TimeMachine.2026-11-30-101500.local
            com.apple.TimeMachine.2026-11-30-111500.local
            """)
        #expect(names.count == 2)
        #expect(SpaceDoctor.parseSnapshots("Snapshots for disk /:\n").isEmpty)

        let with = SpaceDoctor.judge(space: space(free: 40_000_000_000), policy: LowSpacePolicy(),
                                     swap: nil, localSnapshots: names, stagedUpdates: nil)
        #expect(with.remedies.contains { $0.command.hasPrefix("tmutil thinlocalsnapshots") })

        // nil means tmutil did not answer: no snapshot claim either way.
        let unknown = SpaceDoctor.judge(space: space(free: 40_000_000_000), policy: LowSpacePolicy(),
                                        swap: nil, localSnapshots: nil, stagedUpdates: nil)
        #expect(unknown.localSnapshots == nil)
        #expect(unknown.remedies.isEmpty)
    }

    @Test("a critical line above the low line is clamped, not obeyed")
    func policyClamps() {
        let policy = LowSpacePolicy(lowGB: 10, criticalGB: 20)
        #expect(policy.critical == policy.low)
    }
}
