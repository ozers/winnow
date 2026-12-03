import Foundation
import Testing
@testable import WinnowKit

/// A launch agent is called orphaned only when the program it names is
/// certainly gone.
@Suite struct LaunchItemTests {

    private func withScratch(_ body: (String) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-launch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try body(base.path.hasPrefix("/var/") ? "/private" + base.path : base.resolvingSymlinksInPath().path)
    }

    private func write(_ plist: [String: Any], to path: String) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: path))
    }

    @Test("a program that is gone makes an orphan; anything uncertain does not")
    func orphans() throws {
        try withScratch { folder in
            let gone = folder + "/missing/bin/agent"
            try write(["Label": "com.gone.agent", "Program": gone], to: folder + "/com.gone.agent.plist")
            try write(["Label": "com.gone.args", "ProgramArguments": [gone, "--run"]], to: folder + "/com.gone.args.plist")
            try write(["ProgramArguments": [gone]], to: folder + "/no-label.plist")
            // Still there.
            try write(["Label": "com.here", "ProgramArguments": ["/bin/sh", "-c", "true"]], to: folder + "/com.here.plist")
            // Not a path, on another disk, or resolved by launchd inside an app.
            try write(["Label": "com.relative", "Program": "sh"], to: folder + "/com.relative.plist")
            try write(["Label": "com.volume", "Program": "/Volumes/Gone Disk/tool"], to: folder + "/com.volume.plist")
            try write(["Label": "com.bundle", "BundleProgram": "Contents/MacOS/helper"], to: folder + "/com.bundle.plist")
            // Unreadable, not a plist, or a link.
            try Data("not a plist".utf8).write(to: URL(fileURLWithPath: folder + "/broken.plist"))
            try FileManager.default.createSymbolicLink(atPath: folder + "/linked.plist", withDestinationPath: folder + "/com.gone.agent.plist")

            let found = LaunchItems.orphans(in: folder)
            #expect(found.map(\.label) == ["com.gone.agent", "com.gone.args", "no-label"])
            #expect(found.first?.program == gone)
        }
    }

    @Test("an orphaned agent is a possible leftover, removed by name only")
    func target() throws {
        try withScratch { folder in
            try write(["Label": "com.Gone.Agent", "Program": folder + "/nope"], to: folder + "/a.plist")
            let item = try #require(LaunchItems.orphans(in: folder).first)
            let target = LaunchItems.target(for: item)
            #expect(target.key == "launchagent.com.gone.agent")
            #expect(target.paths == [folder + "/a.plist"])
            #expect(target.tier == .userDecision)
            guard case .leftover(_, .possible, _, .launchAgent) = target.origin else {
                Issue.record("should be a possible leftover matched as a launch agent")
                return
            }
            let finding = TargetSurvey().measure(target, among: [target])
            #expect(CleanupProposal(findings: [finding]).bucket(.leftovers) == nil)
            #expect(DeletionPlan.build(from: [finding], selecting: .includingRebuilds, mode: .permanent).isEmpty)
        }
    }

    @Test("small leftovers are hidden by default, launch agents never")
    func listing() throws {
        try withScratch { folder in
            try write(["Label": "com.gone.agent", "Program": folder + "/nope"], to: folder + "/a.plist")
            let agent = LaunchItems.target(for: try #require(LaunchItems.orphans(in: folder).first))
            let agentFinding = TargetSurvey().measure(agent, among: [agent])
            // A single file is measured, not reported as zero: a zero would
            // drop it from every list.
            #expect(agentFinding.total.reclaimable > 0)
            #expect(agentFinding.total.reclaimable < Leftovers.listingThreshold)
            #expect(Leftovers.isWorthListing(agentFinding))

            let leftover = Leftover(bundleID: "com.gone.app", confidence: .likely, paths: [folder + "/a.plist"], lastModified: .now).target
            let small = TargetSurvey().measure(leftover, among: [leftover])
            #expect(!Leftovers.isWorthListing(small))
            #expect(Leftovers.isWorthListing(small, threshold: 1))
        }
    }

    @Test("system items get a command to run, in the right domain, quoted")
    func remedies() {
        let daemon = LaunchItems.Item(plist: "/Library/LaunchDaemons/org.x.helper.plist", label: "org.x.helper", program: "/gone", modified: .now)
        #expect(daemon.isDaemon)
        let command = LaunchItems.remedies(for: daemon).first?.command
        #expect(command == "sudo launchctl bootout system/org.x.helper; sudo rm '/Library/LaunchDaemons/org.x.helper.plist'")
        #expect(LaunchItems.remedies(for: daemon).allSatisfy { $0.needsAdmin })

        let agent = LaunchItems.Item(plist: "/Library/LaunchAgents/it's.plist", label: "org.y", program: "/gone", modified: .now)
        #expect(!agent.isDaemon)
        #expect(LaunchItems.remedies(for: agent).first?.command == "sudo launchctl bootout gui/$(id -u)/org.y; sudo rm '/Library/LaunchAgents/it'\\''s.plist'")
    }
}
