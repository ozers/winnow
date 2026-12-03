import Foundation
import Testing
@testable import WinnowKit

@Suite struct HomeProjectDoctorTests {

    private func withScratch(_ body: (String) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try body(base.path.hasPrefix("/var/") ? "/private" + base.path : base.resolvingSymlinksInPath().path)
    }

    private func doctor(_ home: String) -> HomeProjectDoctor {
        HomeProjectDoctor(home: home, measure: { _ in 4096 })
    }

    @Test("a clean home folder has nothing to say")
    func clean() throws {
        try withScratch { home in
            try FileManager.default.createDirectory(atPath: home + "/Documents", withIntermediateDirectories: true)
            #expect(doctor(home).diagnose().isEmpty)
        }
    }

    @Test("Node files are found, with what package.json depends on")
    func node() throws {
        try withScratch { home in
            try Data(#"{"dependencies":{"nvm":"^0.0.4"},"devDependencies":{"left-pad":"1"}}"#.utf8)
                .write(to: URL(fileURLWithPath: home + "/package.json"))
            try Data("{}".utf8).write(to: URL(fileURLWithPath: home + "/package-lock.json"))
            try FileManager.default.createDirectory(atPath: home + "/node_modules", withIntermediateDirectories: true)

            let groups = doctor(home).diagnose()
            #expect(groups.map(\.ecosystem.name) == ["Node.js"])
            let found = try #require(groups.first).found
            #expect(found.map(\.name) == ["package.json", "package-lock.json", "node_modules"])
            #expect(found.first?.dependencies == ["left-pad", "nvm"])
            #expect(found.last?.bytes == 4096)
            #expect(found.first?.bytes == nil)
            #expect(groups.first?.remedies.first?.command == "mv ~/package.json ~/package-lock.json ~/node_modules ~/.Trash/")
            #expect(groups.first?.remedies.first?.needsAdmin == false)
        }
    }

    @Test("a folder called venv counts only if it is a virtual environment")
    func python() throws {
        try withScratch { home in
            try FileManager.default.createDirectory(atPath: home + "/venv", withIntermediateDirectories: true)
            #expect(doctor(home).diagnose().isEmpty)
            try FileManager.default.createDirectory(atPath: home + "/.venv", withIntermediateDirectories: true)
            try Data("home = /usr/bin".utf8).write(to: URL(fileURLWithPath: home + "/.venv/pyvenv.cfg"))
            #expect(doctor(home).diagnose().first?.found.map(\.name) == [".venv"])
        }
    }

    @Test("links and folders named like files are not taken for project files")
    func notFiles() throws {
        try withScratch { home in
            try FileManager.default.createDirectory(atPath: home + "/elsewhere", withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: URL(fileURLWithPath: home + "/elsewhere/package.json"))
            try FileManager.default.createSymbolicLink(atPath: home + "/package.json", withDestinationPath: home + "/elsewhere/package.json")
            try FileManager.default.createDirectory(atPath: home + "/Podfile", withIntermediateDirectories: true)
            #expect(doctor(home).diagnose().isEmpty)
        }
    }

    @Test("names that need quoting are quoted")
    func quoting() {
        #expect(HomeProjectDoctor.shellQuoted("package.json") == "package.json")
        #expect(HomeProjectDoctor.shellQuoted("it's here") == "'it'\\''s here'")
    }
}
