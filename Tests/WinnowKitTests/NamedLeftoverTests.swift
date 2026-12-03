import Foundation
import Testing
@testable import WinnowKit

/// A folder named `Superhuman` is a weaker clue than one named
/// `com.superhuman.mail`. These hold the extra conditions that make a name
/// enough: a Chromium profile inside, no installed app of that name, and
/// never more than possible.
@Suite struct NamedLeftoverTests {

    private let old = Date(timeIntervalSinceNow: -90 * 24 * 60 * 60)

    private func withScratch(_ body: (String) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-named-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try body(base.path.hasPrefix("/var/") ? "/private" + base.path : base.resolvingSymlinksInPath().path)
    }

    /// An Electron app's folder: `Preferences` at the top, last written
    /// `modified`.
    private func makeApp(_ path: String, modified: Date? = nil, preferences: Bool = true) throws {
        try FileManager.default.createDirectory(atPath: path + "/Local Storage", withIntermediateDirectories: true)
        var files = [path + "/Local Storage/leveldb.log"]
        if preferences { files.append(path + "/Preferences") }
        for file in files {
            try Data("{}".utf8).write(to: URL(fileURLWithPath: file))
        }
        let date = modified ?? old
        for item in files + [path + "/Local Storage", path] {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: item)
        }
    }

    private func scan(_ root: String, registry: FixedAppRegistry = FixedAppRegistry([]), excluding: Set<String> = []) -> [Leftover] {
        LeftoverScanner(registry: registry, roots: [], hasFullDiskAccess: true, excludingPaths: excluding, namedRoot: root)
            .scan().leftovers
    }

    // MARK: - Names

    @Test("names are compared without case, spaces or punctuation")
    func normalizing() {
        #expect(Leftovers.normalizedName("Docker Desktop") == "dockerdesktop")
        #expect(Leftovers.normalizedName("obs-studio") == "obsstudio")
        #expect(Leftovers.normalizedName("t3code-v2") == "t3codev2")
    }

    @Test("a prefix either way counts as the same app, which errs toward keeping")
    func matching() {
        let installed: Set<String> = ["docker", "obs", "redisinsight", "t3code", "kirokit", "ab"]
        #expect(Leftovers.nameMatches("Docker Desktop", anyOf: installed))
        #expect(Leftovers.nameMatches("obs-studio", anyOf: installed))
        #expect(Leftovers.nameMatches("RedisInsight", anyOf: installed))
        #expect(Leftovers.nameMatches("t3code-v2", anyOf: installed))
        #expect(Leftovers.nameMatches("Kiro", anyOf: installed))
        #expect(!Leftovers.nameMatches("Superhuman", anyOf: installed))
        // A two-letter name is too short to vouch for anything.
        #expect(!Leftovers.nameMatches("Abacus", anyOf: installed))
    }

    @Test("an app's name, its executable and the words of its identifier all count")
    func registryNames() {
        let registry = FixedAppRegistry(["com.electron.realtimeboard"], commands: ["kiro"], names: ["Redis Insight"])
        #expect(registry.hasApp(named: "RealtimeBoard"))
        #expect(registry.hasApp(named: "Kiro"))
        #expect(registry.hasApp(named: "RedisInsight"))
        #expect(!registry.hasApp(named: "Superhuman"))
    }

    // MARK: - What counts

    @Test("a quiet Chromium profile no app is named after is a possible leftover")
    func found() throws {
        try withScratch { root in
            try makeApp(root + "/Superhuman")
            let found = scan(root)
            #expect(found.count == 1)
            let leftover = try #require(found.first)
            #expect(leftover.match == .folderName)
            #expect(leftover.confidence == .possible)
            #expect(leftover.paths == [root + "/Superhuman"])
            #expect(leftover.key == "leftover.superhuman")
            #expect(leftover.target.title == "Superhuman")
            guard case .leftover(_, .possible, _, .folderName) = leftover.target.origin else {
                Issue.record("origin should say how it was matched")
                return
            }
        }
    }

    @Test("without a profile, a name says nothing")
    func needsProfile() throws {
        try withScratch { root in
            try makeApp(root + "/SomeLibrary", preferences: false)
            // A folder called Preferences is not Chromium's file.
            try makeApp(root + "/Other", preferences: false)
            try FileManager.default.createDirectory(atPath: root + "/Other/Preferences", withIntermediateDirectories: true)
            #expect(scan(root).isEmpty)
        }
    }

    @Test("an installed app of that name, a recent write, or a link keeps it off the list")
    func notCounted() throws {
        try withScratch { root in
            try makeApp(root + "/Slack")
            try makeApp(root + "/Notion", modified: .now)
            try makeApp(root + "/elsewhere/Real")
            try FileManager.default.createSymbolicLink(atPath: root + "/Linked", withDestinationPath: root + "/elsewhere/Real")
            try makeApp(root + "/.Hidden")
            try makeApp(root + "/com.apple.thing")
            // Named like an identifier: the exact pass handles those.
            try makeApp(root + "/com.gone.app")
            let found = scan(root, registry: FixedAppRegistry([], names: ["Slack"]))
            // Only the link's target folder itself, which is named
            // `elsewhere` and holds no profile at its top, is left: nothing.
            #expect(found.isEmpty)
        }
    }

    @Test("a folder the catalog owns a part of is the catalog's")
    func catalogOwns() throws {
        try withScratch { root in
            try makeApp(root + "/Code")
            #expect(scan(root, excluding: [root + "/Code/CachedData"]).isEmpty)
        }
    }

    @Test("a name-matched leftover is never in the bulk group")
    func notBulk() throws {
        try withScratch { root in
            try makeApp(root + "/Superhuman")
            let target = try #require(scan(root).first).target
            let finding = TargetSurvey().measure(target, among: [target])
            let proposal = CleanupProposal(findings: [finding])
            #expect(proposal.bucket(.leftovers) == nil)
            #expect(proposal.optional.map(\.target.key) == ["leftover.superhuman"])
        }
    }

    @Test("the folder's own name is the title, unless it is an old name")
    func titles() {
        let miro = Leftover(bundleID: "RealtimeBoard", confidence: .possible, paths: [], lastModified: old, match: .folderName)
        #expect(miro.target.title == "Miro")
        #expect(miro.key == "leftover.realtimeboard")
    }
}
