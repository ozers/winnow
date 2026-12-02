import Foundation
import Testing
@testable import WinnowKit

/// Calling a folder a leftover is a claim that nothing uses it. These hold
/// the rules that keep that claim true, and the floor that stays in place
/// when it is wrong.
@Suite struct LeftoverTests {

    private let old = Date(timeIntervalSinceNow: -90 * 24 * 60 * 60)

    private func withScratch(_ body: (String) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-leftovers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try body(base.path.hasPrefix("/var/") ? "/private" + base.path : base.resolvingSymlinksInPath().path)
    }

    /// A folder with a file in it, last written `modified`.
    private func makeEntry(_ path: String, modified: Date? = nil, kb: Int = 16) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let file = path + "/data.bin"
        try Data(repeating: 0x41, count: kb * 1024).write(to: URL(fileURLWithPath: file))
        let date = modified ?? old
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
    }

    private func scanner(
        _ root: String,
        installed: [String] = [],
        commands: [String] = [],
        naming: Leftovers.Naming = .bundleID,
        needsAccess: Bool = false,
        hasAccess: Bool = true,
        excluding: Set<String> = []
    ) -> LeftoverScanner {
        LeftoverScanner(
            registry: FixedAppRegistry(installed, commands: commands),
            roots: [Leftovers.Root(path: root, naming: naming, needsFullDiskAccess: needsAccess)],
            hasFullDiskAccess: hasAccess,
            excludingPaths: excluding
        )
    }

    // MARK: - Names

    @Test("only names that are bundle identifiers are read as one")
    func names() {
        #expect(Leftovers.bundleID(fromEntry: "com.vendor.app", naming: .bundleID) == "com.vendor.app")
        #expect(Leftovers.bundleID(fromEntry: "com.vendor.app.binarycookies", naming: .bundleID) == "com.vendor.app")
        #expect(Leftovers.bundleID(fromEntry: "io.some-vendor.App_2", naming: .bundleID) == "io.some-vendor.App_2")
        // Too short, not a domain, or a plain name: not guessed at.
        #expect(Leftovers.bundleID(fromEntry: "com.vendor", naming: .bundleID) == nil)
        #expect(Leftovers.bundleID(fromEntry: "node.js", naming: .bundleID) == nil)
        #expect(Leftovers.bundleID(fromEntry: "Google", naming: .bundleID) == nil)
        #expect(Leftovers.bundleID(fromEntry: "Code - Insiders", naming: .bundleID) == nil)
        #expect(Leftovers.bundleID(fromEntry: "COM.vendor.app", naming: .bundleID) == nil)
        #expect(Leftovers.bundleID(fromEntry: "com..app", naming: .bundleID) == nil)
        // App groups lose their group or team prefix.
        #expect(Leftovers.bundleID(fromEntry: "group.com.vendor.shared", naming: .appGroup) == "com.vendor.shared")
        #expect(Leftovers.bundleID(fromEntry: "ABCDE12345.com.vendor.shared", naming: .appGroup) == "com.vendor.shared")
        #expect(Leftovers.bundleID(fromEntry: "com.vendor.shared", naming: .appGroup) == nil)
        // Team and group prefixes together, as macOS writes them.
        #expect(Leftovers.bundleID(fromEntry: "243LU875E5.groups.com.apple.podcasts", naming: .appGroup) == "com.apple.podcasts")
        #expect(Leftovers.bundleID(fromEntry: "EQHXZ8M8AV.group.com.google.drivefs", naming: .appGroup) == "com.google.drivefs")
        #expect(Leftovers.bundleID(fromEntry: "com.apple.Home.group", naming: .appGroup) == nil)
        #expect(Leftovers.isApple("group.com.apple.CoreSpeech"))
    }

    @Test("a title is made from the identifier")
    func titles() {
        #expect(Leftovers.displayName(for: "com.figma.Desktop") == "Figma Desktop")
    }

    // MARK: - What counts

    @Test("an uninstalled app's quiet folder is a likely leftover")
    func likely() throws {
        try withScratch { root in
            try makeEntry(root + "/com.gone.app")
            let found = scanner(root, installed: ["com.other.thing"]).scan().leftovers
            #expect(found.map(\.bundleID) == ["com.gone.app"])
            #expect(found.first?.confidence == .likely)
        }
    }

    @Test("an installed app, its helpers and its stem are not leftovers")
    func installed() throws {
        try withScratch { root in
            try makeEntry(root + "/com.vendor.app")
            try makeEntry(root + "/com.vendor.app.ShareExtension")
            try makeEntry(root + "/com.vendor.app2.helper")
            let found = scanner(root, installed: ["com.vendor.app", "com.vendor.app2"]).scan().leftovers
            #expect(found.isEmpty, "found \(found.map(\.bundleID))")
        }
    }

    @Test("the installed check ignores case")
    func caseInsensitive() throws {
        try withScratch { root in
            try makeEntry(root + "/com.Vendor.App")
            #expect(scanner(root, installed: ["com.vendor.app"]).scan().leftovers.isEmpty)
        }
    }

    @Test("Apple's folders are never leftovers")
    func apple() throws {
        try withScratch { root in
            try makeEntry(root + "/com.apple.gone")
            #expect(scanner(root).scan().leftovers.isEmpty)
        }
    }

    @Test("something written in the last two weeks is still in use")
    func recent() throws {
        try withScratch { root in
            try makeEntry(root + "/com.gone.app", modified: Date(timeIntervalSinceNow: -3600))
            #expect(scanner(root).scan().leftovers.isEmpty)
        }
    }

    @Test("a recent file inside an old folder counts as recent")
    func recentChild() throws {
        try withScratch { root in
            try makeEntry(root + "/com.gone.app")
            let fresh = root + "/com.gone.app/new.bin"
            try Data([1]).write(to: URL(fileURLWithPath: fresh))
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: root + "/com.gone.app")
            #expect(scanner(root).scan().leftovers.isEmpty)
        }
    }

    @Test("another app by the same maker makes it only possible")
    func sameVendor() throws {
        try withScratch { root in
            try makeEntry(root + "/com.vendor.oldapp")
            let found = scanner(root, installed: ["com.vendor.newapp"]).scan().leftovers
            #expect(found.first?.confidence == .possible)
        }
    }

    @Test("an app group is skipped while anything by its maker is installed")
    func groups() throws {
        try withScratch { root in
            try makeEntry(root + "/ABCDE12345.com.vendor.shared")
            try makeEntry(root + "/group.com.gone.shared")
            let found = scanner(root, installed: ["com.vendor.app"], naming: .appGroup).scan().leftovers
            #expect(found.map(\.bundleID) == ["com.gone.shared"])
            // A group's name proves nothing about which app made it.
            #expect(found.first?.confidence == .possible)
        }
    }

    @Test("Apple's and installed apps' groups are skipped, prefixes and all")
    func realGroupNames() throws {
        try withScratch { root in
            try makeEntry(root + "/243LU875E5.groups.com.apple.podcasts")
            try makeEntry(root + "/EQHXZ8M8AV.group.com.google.drivefs")
            try makeEntry(root + "/group.com.apple.CoreSpeech")
            // Shortcuts' library, under the name of the app Apple bought.
            try makeEntry(root + "/group.is.workflow.my.app")
            let found = scanner(root, installed: ["com.google.drivefs"], naming: .appGroup).scan().leftovers
            #expect(found.isEmpty, "found \(found.map(\.bundleID))")
        }
    }

    @Test("a command-line tool on PATH vouches for its folder")
    func commands() throws {
        try withScratch { root in
            try makeEntry(root + "/com.vercel.cli")
            #expect(scanner(root, commands: ["vercel"]).scan().leftovers.isEmpty)
        }
    }

    @Test("a command-line tool's folder is never more than possible")
    func commandsWithoutBinary() throws {
        try withScratch { root in
            try makeEntry(root + "/com.vercel.cli")
            #expect(scanner(root).scan().leftovers.first?.confidence == .possible)
        }
    }

    @Test("symlinks are not followed or offered")
    func symlinks() throws {
        try withScratch { root in
            try makeEntry(root + "/real")
            try FileManager.default.createSymbolicLink(atPath: root + "/com.gone.app", withDestinationPath: root + "/real")
            #expect(scanner(root).scan().leftovers.isEmpty)
        }
    }

    @Test("anything a catalog target owns is the target's")
    func catalogOverlap() throws {
        try withScratch { root in
            try makeEntry(root + "/com.gone.app/Cache")
            try makeEntry(root + "/com.gone.app")
            let found = scanner(root, excluding: [root + "/com.gone.app/Cache"]).scan().leftovers
            #expect(found.isEmpty)
        }
    }

    @Test("containers are not opened without Full Disk Access, and say so")
    func needsAccess() throws {
        try withScratch { root in
            try makeEntry(root + "/com.gone.app")
            let scan = scanner(root, needsAccess: true, hasAccess: false).scan()
            #expect(scan.leftovers.isEmpty)
            #expect(scan.skippedRoots == [root])
        }
    }

    @Test("one app's folders in several places are one leftover")
    func grouping() throws {
        try withScratch { root in
            try makeEntry(root + "/a/com.gone.app")
            try makeEntry(root + "/b/com.gone.app")
            let scan = LeftoverScanner(
                registry: FixedAppRegistry([]),
                roots: [
                    Leftovers.Root(path: root + "/a", naming: .bundleID, needsFullDiskAccess: false),
                    Leftovers.Root(path: root + "/b", naming: .bundleID, needsFullDiskAccess: false),
                ],
                hasFullDiskAccess: true
            ).scan()
            #expect(scan.leftovers.count == 1)
            #expect(scan.leftovers.first?.paths.count == 2)
        }
    }

    // MARK: - The floor

    @Test("the Application Support exception is one level deep and nothing more")
    func floorException() {
        let support = ProtectedPaths.expand("~/Library/Application Support")
        let none = FixedAppRegistry([])
        #expect(!Leftovers.isRemovableInProtectedFolder(support, registry: none))
        #expect(!Leftovers.isRemovableInProtectedFolder(support + "/com.gone.app/inner", registry: none))
        #expect(!Leftovers.isRemovableInProtectedFolder(support + "/com.apple.gone", registry: none))
        #expect(!Leftovers.isRemovableInProtectedFolder(support + "/Google", registry: none))
        #expect(!Leftovers.isRemovableInProtectedFolder(support + "/com.vendor.app", registry: FixedAppRegistry(["com.vendor.app"])))
        #expect(!Leftovers.isRemovableInProtectedFolder(support + "/com.vercel.cli", registry: none))
        // Not there, so nothing proves it quiet.
        #expect(!Leftovers.isRemovableInProtectedFolder(support + "/com.winnow-test.absent-\(UUID().uuidString.prefix(8).lowercased())", registry: none))
        // Elsewhere under the floor, no exception at all.
        #expect(!Leftovers.isRemovableInProtectedFolder(ProtectedPaths.expand("~/Documents/com.gone.app"), registry: none))
        #expect(!Leftovers.isRemovableInProtectedFolder(ProtectedPaths.expand("~/Library/Preferences/com.gone.app"), registry: none))
    }

    // MARK: - Clean-up

    private func leftoverFinding(_ path: String, id: String, confidence: Leftovers.Confidence) -> Finding {
        let target = Leftover(bundleID: id, confidence: confidence, paths: [path], lastModified: old).target
        return TargetSurvey().measure(target, among: [target])
    }

    @Test("leftovers are a group of their own, off by default, likely ones only")
    func proposal() throws {
        try withScratch { root in
            try makeEntry(root + "/com.gone.app", kb: 64)
            try makeEntry(root + "/com.vendor.old", kb: 64)
            let proposal = CleanupProposal(findings: [
                leftoverFinding(root + "/com.gone.app", id: "com.gone.app", confidence: .likely),
                leftoverFinding(root + "/com.vendor.old", id: "com.vendor.old", confidence: .possible),
            ])
            #expect(!CleanupProposal.defaultGroups.contains(.leftovers))
            #expect(proposal.bucket(.leftovers)?.findings.map(\.target.key) == ["leftover.com.gone.app"])
            #expect(proposal.optional.map(\.target.key) == ["leftover.com.vendor.old"])
            #expect(proposal.undecidedBytes == proposal.bytes(enabling: [.leftovers], including: ["leftover.com.vendor.old"]))

            #expect(proposal.plans(enabling: CleanupProposal.defaultGroups).toTrash.isEmpty)
            let on = proposal.plans(enabling: [.leftovers]).toTrash
            #expect(on.removals.map(\.path) == [root + "/com.gone.app"])
        }
    }

    @Test("no bulk selection reaches a leftover")
    func bulk() throws {
        try withScratch { root in
            try makeEntry(root + "/com.gone.app")
            let finding = leftoverFinding(root + "/com.gone.app", id: "com.gone.app", confidence: .likely)
            #expect(DeletionPlan.build(from: [finding], selecting: .includingRebuilds, mode: .permanent).isEmpty)
        }
    }

    @Test("the engine removes a leftover only if it finds it again itself")
    func engine() throws {
        try withScratch { root in
            let path = root + "/com.gone.app"
            try makeEntry(path)
            let finding = leftoverFinding(path, id: "com.gone.app", confidence: .likely)
            let plan = DeletionPlan.build(from: [finding], selecting: .keys([finding.target.key]), mode: .permanent)
            #expect(plan.removals.count == 1)

            // The fixed catalog does not know this folder: refused.
            let refused = try DeletionEngine(catalog: Catalog.targets)
                .execute(plan: plan, approving: plan.digest, dryRun: false)
            #expect(refused.refused.count == 1)
            #expect(FileManager.default.fileExists(atPath: path))

            // Found again, it goes, whole.
            let removed = try DeletionEngine(catalog: Catalog.targets + [finding.target])
                .execute(plan: plan, approving: plan.digest, dryRun: false)
            #expect(removed.removed.count == 1)
            #expect(!FileManager.default.fileExists(atPath: path))
        }
    }
}
