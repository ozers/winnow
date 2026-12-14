import Foundation
import Testing
@testable import WinnowKit

/// Build folders are deleted for good, so what counts as one, and what stays,
/// is tested against real folders and a real git.
@Suite struct ProjectBuildTests {

    private func withScratch(_ body: (String) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("winnow-projects-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try body("/private" + base.path.replacingOccurrences(of: "/private", with: ""))
    }

    private func write(_ path: String, bytes: Int = 8192) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data((0..<bytes).map { _ in UInt8.random(in: 0...255) }).write(to: URL(fileURLWithPath: path))
    }

    private func age(_ path: String, days: Double) throws {
        let date = Date().addingTimeInterval(-days * 86_400)
        for case let item as String in FileManager.default.enumerator(atPath: path) ?? .init() {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path + "/" + item)
        }
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
    }

    private func git(_ arguments: [String], in folder: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try #require(GitProbe.installed))
        process.arguments = ["-C", folder, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    private func scanner(running: [RunningPrograms.Program] = []) -> ProjectScanner {
        ProjectScanner(git: GitProbe(), running: RunningPrograms(programs: running), homeDevice: nil)
    }

    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    // MARK: - What counts

    @Test("a build folder needs its tool's project file beside it")
    func evidence() throws {
        try withScratch { root in
            try write(root + "/app/pubspec.yaml")
            try write(root + "/app/build/out.o")
            try write(root + "/web/package.json")
            try write(root + "/web/node_modules/a/index.js")
            try write(root + "/crate/Cargo.toml")
            try write(root + "/crate/target/CACHEDIR.TAG")
            // The same names with nothing to say whose they are.
            try write(root + "/notes/build/plan.txt")
            try write(root + "/goals/target/2026.txt")
            try write(root + "/loose/node_modules/a/index.js")
            // Right neighbour, wrong contents: a folder somebody named target.
            try write(root + "/other/Cargo.toml")
            try write(root + "/other/target/list.txt")
            // An environment nothing says how to make again.
            try write(root + "/script/venv/pyvenv.cfg")

            let found = Set(scanner().scan([root]).builds.map(\.path))
            #expect(found == [root + "/app/build", root + "/web/node_modules", root + "/crate/target"])
        }
    }

    @Test("links are not followed, and packages are not opened")
    func links() throws {
        try withScratch { root in
            try write(root + "/real/package.json")
            try write(root + "/real/node_modules/a.js")
            try FileManager.default.createDirectory(atPath: root + "/projects", withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: root + "/projects/linked", withDestinationPath: root + "/real")
            try write(root + "/projects/p/package.json")
            try FileManager.default.createSymbolicLink(atPath: root + "/projects/p/node_modules", withDestinationPath: root + "/real/node_modules")
            try write(root + "/projects/Thing.app/Contents/package.json")
            try write(root + "/projects/Thing.app/Contents/node_modules/a.js")
            #expect(scanner().scan([root + "/projects"]).builds.isEmpty)
        }
    }

    @Test("a folder with files committed to git is set aside, whatever it is called")
    func committed() throws {
        try withScratch { root in
            for name in ["vendored", "clean"] {
                try write(root + "/\(name)/Podfile")
                try write(root + "/\(name)/Podfile.lock")
                try write(root + "/\(name)/Pods/Manifest.lock")
                try git(["init", "-q"], in: root + "/" + name)
            }
            try write(root + "/clean/.gitignore", bytes: 0)
            try Data("Pods/\n".utf8).write(to: URL(fileURLWithPath: root + "/clean/.gitignore"))
            for name in ["vendored", "clean"] {
                try git(["add", "-A"], in: root + "/" + name)
                try git(["commit", "-qm", "x"], in: root + "/" + name)
            }
            let report = scanner().scan([root])
            #expect(report.builds.map(\.path) == [root + "/clean/Pods"])
            #expect(report.setAside.map(\.path) == [root + "/vendored/Pods"])
        }
    }

    @Test("when git cannot answer, the folder is set aside rather than assumed clean")
    func gitSilent() throws {
        try withScratch { root in
            try write(root + "/p/package.json")
            try write(root + "/p/node_modules/a.js")
            try write(root + "/p/.git/HEAD")
            let mute = ProjectScanner(git: GitProbe(executable: nil), running: RunningPrograms(programs: []), homeDevice: nil)
            #expect(mute.scan([root]).builds.isEmpty)
            // A `.git` that is not a repository: git fails, which is no answer.
            #expect(scanner().scan([root]).builds.isEmpty)
        }
    }

    @Test("a folder that is not there is said to be missing")
    func missing() {
        #expect(scanner().scan(["/Volumes/Not Connected/repos"]).missing == ["/Volumes/Not Connected/repos"])
    }

    // MARK: - Idle

    @Test("idle means untouched, unused and able to come back as it was")
    func idle() throws {
        try withScratch { root in
            try write(root + "/old/package.json")
            try write(root + "/old/package-lock.json")
            try write(root + "/old/node_modules/a.js")
            try write(root + "/unlocked/package.json")
            try write(root + "/unlocked/node_modules/a.js")
            try age(root + "/old", days: 30)
            try age(root + "/unlocked", days: 30)
            try write(root + "/new/package.json")
            try write(root + "/new/package-lock.json")
            try write(root + "/new/node_modules/a.js")

            func idle(_ scanner: ProjectScanner) -> [String] {
                scanner.scan([root]).builds.filter { $0.isIdle() }.map(\.project)
            }
            #expect(idle(scanner()) == [root + "/old"])
            #expect(idle(scanner(running: [.init(path: "/usr/local/bin/node", folder: root + "/old/src")])).isEmpty)
            // A terminal left open there is not work.
            #expect(idle(scanner(running: [.init(path: "/bin/zsh", folder: root + "/old")])) == [root + "/old"])
            // Nor is a folder that only shares the beginning of the name.
            #expect(idle(scanner(running: [.init(path: "/usr/local/bin/node", folder: root + "/older")])) == [root + "/old"])
        }
    }

    // MARK: - Releases

    /// A Flutter build folder as `flutter build ipa` and `appbundle` leave it.
    private func makeFlutterApp(_ root: String) throws {
        try write(root + "/pubspec.yaml")
        try write(root + "/build/ios/archive/Runner.xcarchive/dSYMs/Runner.app.dSYM/Contents/Info.plist")
        try write(root + "/build/ios/ipa/app.ipa")
        try write(root + "/build/ios/ipa/ExportOptions.plist")
        try write(root + "/build/ios/Release-iphoneos/Runner.app/Runner")
        try write(root + "/build/ios/Release-iphoneos/Runner.app/embedded.mobileprovision")
        try write(root + "/build/ios/Release-iphoneos/Runner.app.dSYM/Contents/Info.plist")
        try write(root + "/build/ios/Debug-iphonesimulator/Runner.app.dSYM/Contents/Info.plist")
        try write(root + "/build/app/outputs/bundle/release/app-release.aab")
        try write(root + "/build/app/outputs/mapping/release/mapping.txt")
        try write(root + "/build/app/outputs/flutter-apk/app-debug.apk")
        try write(root + "/build/app/intermediates/bundle/release/intermediary.aab")
        try write(root + "/build/symbols/app.ios-arm64.symbols")
        try write(root + "/build/abcdef/kernel.dill")
    }

    @Test("deleting a build folder leaves every release in it, and only those")
    func releasesStay() throws {
        try withScratch { root in
            try makeFlutterApp(root + "/app")
            let scanner = scanner()
            let build = try #require(scanner.scan([root]).builds.first)
            #expect(build.kept.count == 6)

            let plan = ProjectScanner.plan(for: [build])
            #expect(plan.removals.allSatisfy { $0.mode == .permanent })
            let rehearsal = try scanner.remove([build], plan: plan, approving: plan.digest)
            #expect(rehearsal.wasDryRun && exists(root + "/app/build/abcdef/kernel.dill"))

            let report = try scanner.remove([build], plan: plan, approving: plan.digest, dryRun: false)
            #expect(report.refused.isEmpty && report.leftovers.isEmpty)
            let b = root + "/app/build"
            for kept in ["/ios/archive/Runner.xcarchive/dSYMs/Runner.app.dSYM/Contents/Info.plist", "/ios/ipa/app.ipa",
                         "/app/outputs/bundle/release/app-release.aab", "/app/outputs/mapping/release/mapping.txt",
                         "/symbols/app.ios-arm64.symbols",
                         // Not always the same build as the archive's.
                         "/ios/Release-iphoneos/Runner.app.dSYM/Contents/Info.plist"] {
                #expect(exists(b + kept), "\(kept) was deleted")
            }
            for gone in ["/abcdef", "/ios/Release-iphoneos/Runner.app", "/ios/Debug-iphonesimulator", "/app/intermediates", "/app/outputs/flutter-apk"] {
                #expect(!exists(b + gone), "\(gone) is still there")
            }
            #expect(exists(root + "/app/pubspec.yaml"))
        }
    }

    @Test("with no release inside, the folder goes whole")
    func whole() throws {
        try withScratch { root in
            try write(root + "/app/pubspec.yaml")
            try write(root + "/app/build/a/b.o")
            let scanner = scanner()
            let builds = scanner.scan([root]).builds
            let plan = ProjectScanner.plan(for: builds)
            #expect(plan.removals.map(\.path) == [root + "/app/build"])
            _ = try scanner.remove(builds, plan: plan, approving: plan.digest, dryRun: false)
            #expect(!exists(root + "/app/build"))
            #expect(exists(root + "/app/pubspec.yaml"))
        }
    }

    // MARK: - Between the list and the click

    @Test("a release that appears after the list was made is not deleted")
    func releaseAppears() throws {
        try withScratch { root in
            try write(root + "/app/pubspec.yaml")
            try write(root + "/app/build/a/b.o")
            let scanner = scanner()
            let builds = scanner.scan([root]).builds
            let plan = ProjectScanner.plan(for: builds)
            try write(root + "/app/build/ios/ipa/app.ipa")
            let report = try scanner.remove(builds, plan: plan, approving: plan.digest, dryRun: false)
            #expect(report.removed.isEmpty)
            #expect(exists(root + "/app/build/ios/ipa/app.ipa"))
        }
    }

    @Test("a project someone started working in since is left alone")
    func startedSince() throws {
        try withScratch { root in
            try write(root + "/app/pubspec.yaml")
            try write(root + "/app/build/a/b.o")
            let builds = scanner().scan([root]).builds
            let plan = ProjectScanner.plan(for: builds)
            let busy = scanner(running: [.init(path: "/opt/dart", folder: root + "/app")])
            #expect(try busy.remove(builds, plan: plan, approving: plan.digest, dryRun: false).removed.isEmpty)
            #expect(exists(root + "/app/build/a/b.o"))
        }
    }

    @Test("a folder that lost its project file is no longer a build folder")
    func evidenceGone() throws {
        try withScratch { root in
            try write(root + "/app/pubspec.yaml")
            try write(root + "/app/build/a/b.o")
            let builds = scanner().scan([root]).builds
            let plan = ProjectScanner.plan(for: builds)
            try FileManager.default.removeItem(atPath: root + "/app/pubspec.yaml")
            #expect(try scanner().remove(builds, plan: plan, approving: plan.digest, dryRun: false).removed.isEmpty)
            #expect(exists(root + "/app/build/a/b.o"))
        }
    }

    // MARK: - Where to look

    @Test("folders are remembered, protected ones refused, nested ones not scanned twice")
    func folders() throws {
        try withScratch { root in
            try FileManager.default.createDirectory(atPath: root + "/home/Projects/inner", withIntermediateDirectories: true)
            try FileManager.default.createDirectory(atPath: root + "/disk/repos", withIntermediateDirectories: true)
            try write(root + "/home/loose/.git/HEAD")
            let file = URL(fileURLWithPath: root + "/projects.json")
            var folders = ProjectFolders(url: file, home: root + "/home")
            #expect(folders.all == [root + "/home/Projects", root + "/home/loose"])

            try folders.add(root + "/disk/repos")
            try folders.add(root + "/home/Projects/inner")
            let reread = ProjectFolders(url: file, home: root + "/home")
            #expect(reread.all == [root + "/home/Projects", root + "/home/loose", root + "/disk/repos"])

            #expect(throws: ProjectFolders.Problem.self) { try folders.add("~/Documents") }
            #expect(throws: ProjectFolders.Problem.self) { try folders.add("/") }
            #expect(throws: ProjectFolders.Problem.self) { try folders.add(root + "/nowhere") }

            try folders.remove(root + "/disk/repos")
            #expect(!ProjectFolders(url: file, home: root + "/home").all.contains(root + "/disk/repos"))
        }
    }
}
