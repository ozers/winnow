import Foundation
import Testing
@testable import WinnowKit

/// An extension folder is listed only when the editor's own two records say
/// it was replaced.
@Suite struct StaleExtensionTests {

    private func withScratch(_ body: (String) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("winnow-ext-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try body(base.resolvingSymlinksInPath().path)
    }

    private func json(_ value: Any, _ path: String) throws {
        try JSONSerialization.data(withJSONObject: value).write(to: URL(fileURLWithPath: path))
    }

    /// An extensions folder with `installed` listed and `obsolete` marked.
    private func makeEditor(_ root: String, folders: [String], installed: [String], obsolete: [String: Bool]) throws {
        let ext = root + "/.cursor/extensions"
        try FileManager.default.createDirectory(atPath: ext, withIntermediateDirectories: true)
        for folder in folders {
            try FileManager.default.createDirectory(atPath: ext + "/" + folder, withIntermediateDirectories: true)
        }
        try json(installed.map { ["relativeLocation": $0, "location": ["path": ext + "/" + $0]] }, ext + "/extensions.json")
        try json(obsolete, ext + "/.obsolete")
    }

    @Test("a version both records retired is listed; the installed one is not")
    func listed() throws {
        try withScratch { root in
            try makeEditor(root,
                           folders: ["openai.chatgpt-1.0", "openai.chatgpt-2.0"],
                           installed: ["openai.chatgpt-2.0"],
                           obsolete: ["openai.chatgpt-1.0": true])
            let found = StaleExtensions.currentTargets(home: root)
            #expect(found.map(\.key) == ["editor.old-extensions.cursor"])
            #expect(found.first?.paths == [root + "/.cursor/extensions/openai.chatgpt-1.0"])
            #expect(found.first?.tier == .userDecision)
            #expect(found.first?.preservesContainer == false)
        }
    }

    @Test("records that disagree list nothing")
    func disagreement() throws {
        try withScratch { root in
            // Obsolete, but still listed as installed.
            try makeEditor(root, folders: ["a.b-1.0"], installed: ["a.b-1.0"], obsolete: ["a.b-1.0": true])
            #expect(StaleExtensions.currentTargets(home: root).isEmpty)
        }
        try withScratch { root in
            // Not installed, but never marked obsolete.
            try makeEditor(root, folders: ["a.b-1.0"], installed: [], obsolete: [:])
            #expect(StaleExtensions.currentTargets(home: root).isEmpty)
        }
        try withScratch { root in
            // Marked false.
            try makeEditor(root, folders: ["a.b-1.0"], installed: [], obsolete: ["a.b-1.0": false])
            #expect(StaleExtensions.currentTargets(home: root).isEmpty)
        }
    }

    @Test("a missing or broken record lists nothing")
    func missingRecords() throws {
        try withScratch { root in
            try makeEditor(root, folders: ["a.b-1.0"], installed: [], obsolete: ["a.b-1.0": true])
            try "not json".write(toFile: root + "/.cursor/extensions/extensions.json", atomically: true, encoding: .utf8)
            #expect(StaleExtensions.currentTargets(home: root).isEmpty)
            try FileManager.default.removeItem(atPath: root + "/.cursor/extensions/extensions.json")
            #expect(StaleExtensions.currentTargets(home: root).isEmpty)
        }
    }

    @Test("names that reach out of the folder, and links, are refused")
    func unsafeNames() throws {
        try withScratch { root in
            try FileManager.default.createDirectory(atPath: root + "/elsewhere", withIntermediateDirectories: true)
            try makeEditor(root, folders: [], installed: [],
                           obsolete: ["../../elsewhere": true, ".hidden": true, "linked": true, "gone-1.0": true])
            try FileManager.default.createSymbolicLink(atPath: root + "/.cursor/extensions/linked", withDestinationPath: root + "/elsewhere")
            #expect(StaleExtensions.currentTargets(home: root).isEmpty)
        }
    }

    @Test("Apple's install deltas are found by exact path, with access only")
    func installDeltas() throws {
        try withScratch { root in
            let deltas = root + "/containers/com.apple.CoreDevice.CoreDeviceService/Data/Library/Caches/AppInstallationBinaryDeltas"
            try FileManager.default.createDirectory(atPath: deltas, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(atPath: root + "/support", withIntermediateDirectories: true)
            #expect(AppCacheScanner(supportRoot: root + "/support", containersRoot: nil).scan().isEmpty)
            let found = AppCacheScanner(supportRoot: root + "/support", containersRoot: root + "/containers").scan()
            #expect(found.map(\.key) == ["xcode.install-deltas"])
            #expect(found.first?.paths == [deltas])
            // Apple's container is still not swept up as a sandboxed cache.
            #expect(!found.contains { $0.key == AppCaches.sandboxKey })
        }
    }
}
