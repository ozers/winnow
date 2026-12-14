import Foundation
import Testing
@testable import WinnowKit

@Suite struct SupersededToolTests {

    private func withScratch(_ body: (String) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("winnow-old-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try body(base.path)
    }

    private func write(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 8192).write(to: URL(fileURLWithPath: path))
    }

    private let idle = RunningPrograms(programs: [])

    @Test("only versions older than the linked one, and not running, are old")
    func claude() throws {
        try withScratch { home in
            let versions = home + "/.local/share/claude/versions/"
            // 2.1.9 sorts after 2.1.10 as text.
            for name in ["2.1.9", "2.1.10", "2.1.11", "2.1.12", "2.2.0", "notes.txt"] { try write(versions + name) }
            try FileManager.default.createDirectory(atPath: home + "/.local/bin", withIntermediateDirectories: true)
            // No link, no telling which one is used.
            #expect(SupersededTools.currentTargets(home: home, running: idle).isEmpty)

            try FileManager.default.createSymbolicLink(atPath: home + "/.local/bin/claude", withDestinationPath: versions + "2.1.11")
            let found = try #require(SupersededTools.currentTargets(home: home, running: idle).first)
            #expect(Set(found.paths) == [versions + "2.1.9", versions + "2.1.10"])
            #expect(found.isSuperseded)

            let busy = RunningPrograms(programs: [.init(path: versions + "2.1.9", folder: "/")])
            #expect(SupersededTools.currentTargets(home: home, running: busy).first?.paths == [versions + "2.1.10"])
        }
    }

    @Test("an unfinished install is old only beside a finished, newer one, after a week")
    func codex() throws {
        try withScratch { home in
            let folder = home + "/.cache/codex-runtimes/"
            try write(folder + "codex-runtime-install-abc/node.tar.xz")
            let now = Date()
            func touch(_ path: String, _ days: Double) throws {
                try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-days * 86_400)], ofItemAtPath: path)
            }
            func found() -> [Target] { SupersededTools.currentTargets(home: home, running: idle, now: now) }
            try touch(folder + "codex-runtime-install-abc", 30)
            #expect(found().isEmpty)

            try write(folder + "codex-primary-runtime/runtime.json")
            #expect(found().first?.paths == [folder + "codex-runtime-install-abc"])

            // Finished before this install began: this one may be its update.
            try touch(folder + "codex-primary-runtime/runtime.json", 40)
            #expect(found().isEmpty)

            try touch(folder + "codex-primary-runtime/runtime.json", 1)
            try touch(folder + "codex-runtime-install-abc", 2)
            #expect(found().isEmpty)
        }
    }

    @Test("a clean-up takes replaced versions by default, and nothing whose app is open")
    func proposal() throws {
        try withScratch { home in
            try write(home + "/old")
            try write(home + "/machine")
            func target(_ key: String, _ path: String, superseded: Bool) -> Target {
                Target(key: key, title: key, producer: "x", paths: [path], tier: .userDecision, refill: .staysGone,
                       regeneration: .none, consequence: "x", preservesContainer: false, isSuperseded: superseded, quitFirst: ["Some App"])
            }
            var old = target("old", home + "/old", superseded: true)
            let machine = target("machine", home + "/machine", superseded: false)
            let survey = TargetSurvey(homeDevice: nil)

            let closed = CleanupProposal(findings: [survey.measure(old), survey.measure(machine)])
            #expect(closed.bucket(.superseded)?.findings.map(\.target.key) == ["old"])
            #expect(closed.optional.map(\.target.key) == ["machine"])
            let plans = closed.plans(enabling: CleanupProposal.defaultGroups)
            #expect(plans.toTrash.removals.map(\.targetKey) == ["old"])

            // Open when it was measured: not offered at all.
            old.openApp = "Some App"
            var openMachine = machine
            openMachine.openApp = "Some App"
            let open = CleanupProposal(findings: [survey.measure(old), survey.measure(openMachine)])
            #expect(open.bucket(.superseded) == nil && open.optional.isEmpty)
            #expect(DeletionPlan.build(from: [survey.measure(openMachine)], selecting: .keys(["machine"]), mode: .permanent).isEmpty)

            // Opened between the plan and the click: refused.
            let report = try DeletionEngine(catalog: [old]).execute(plan: plans.toTrash, approving: plans.toTrash.digest, dryRun: false)
            #expect(report.removed.isEmpty)
            #expect(FileManager.default.fileExists(atPath: home + "/old"))
        }
    }

    @Test("an open editor's old extensions are offered one by one, not with the rest")
    func openEditor() throws {
        let cursor = RunningPrograms(programs: [.init(path: "/Applications/Cursor.app/Contents/MacOS/Cursor", folder: "/")])
        #expect(cursor.isOpen(app: "Cursor"))
        #expect(!cursor.isOpen(app: "Curs"))
        #expect(!idle.isOpen(app: "Cursor"))
    }

    @Test("this process's parent is seen running")
    func live() {
        #expect(!RunningPrograms.now().programs.isEmpty)
    }
}
