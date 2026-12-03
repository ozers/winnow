import Foundation
import Testing
@testable import WinnowKit

/// Application Support holds an app's sign-in and offline data next to its
/// caches. These hold the rule that tells the two apart, and the places it
/// must say no.
@Suite struct AppCacheTests {

    private func withScratch(_ body: (String) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-appcaches-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try body(base.path.hasPrefix("/var/") ? "/private" + base.path : base.resolvingSymlinksInPath().path)
    }

    private func dir(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    private func file(_ path: String, kb: Int = 4) throws {
        try dir((path as NSString).deletingLastPathComponent)
        try Data(repeating: 0x41, count: kb * 1024).write(to: URL(fileURLWithPath: path))
    }

    /// A Chromium profile the way Electron lays one out.
    private func makeProfile(_ path: String) throws {
        try file(path + "/Preferences")
        try file(path + "/Cache/Cache_Data/f_000001")
        try file(path + "/Code Cache/js/index")
        try file(path + "/GPUCache/data_0")
        // What the app saved for itself: never a cache.
        try file(path + "/IndexedDB/https_app.example_0.indexeddb.leveldb/000003.log")
        try file(path + "/Local Storage/leveldb/000003.log")
        try file(path + "/Service Worker/CacheStorage/abc/index")
    }

    private func scanner(_ support: String, containers: String? = nil) -> AppCacheScanner {
        AppCacheScanner(supportRoot: support, containersRoot: containers)
    }

    @Test("an Electron app's caches are found, and nothing it saved for itself")
    func electron() throws {
        try withScratch { root in
            try makeProfile(root + "/Slack")
            let found = scanner(root).scan()
            #expect(found.map(\.key) == ["appcache.slack"])
            let names = found.first?.paths.map { ($0 as NSString).lastPathComponent }
            #expect(names == ["Cache", "Code Cache", "GPUCache"])
            #expect(found.first?.tier == .regenerating)
            #expect(found.first?.refill == .asYouWork)
            #expect(found.first?.preservesContainer == false)
        }
    }

    @Test("a partition's caches belong to the app that holds it")
    func partitions() throws {
        try withScratch { root in
            try file(root + "/Notion/Preferences")
            try makeProfile(root + "/Notion/Partitions/notion")
            let found = scanner(root).scan()
            #expect(found.count == 1)
            #expect(found.first?.paths.allSatisfy { $0.contains("/Partitions/notion/") } == true)
        }
    }

    @Test("a folder called Cache is not enough")
    func nameAlone() throws {
        try withScratch { root in
            // No Chromium profile around it.
            try file(root + "/Tool/Cache/Cache_Data/f_000001")
            // A profile, but the cache is not laid out the way Chromium lays it.
            try file(root + "/Other/Preferences")
            try file(root + "/Other/Cache/important.db")
            try file(root + "/Other/Code Cache/notes.txt")
            #expect(scanner(root).scan().isEmpty)
            #expect(!AppCaches.isChromiumCache(root + "/Other/Cache", under: root))
        }
    }

    @Test("a link anywhere on the way is refused")
    func links() throws {
        try withScratch { root in
            try makeProfile(root + "/Elsewhere")
            try dir(root + "/support")
            try FileManager.default.createSymbolicLink(atPath: root + "/support/Linked", withDestinationPath: root + "/Elsewhere")
            #expect(!AppCaches.isChromiumCache(root + "/support/Linked/Cache", under: root + "/support"))

            try file(root + "/support/Real/Preferences")
            try FileManager.default.createSymbolicLink(atPath: root + "/support/Real/Cache", withDestinationPath: root + "/Elsewhere/Cache")
            #expect(!AppCaches.isChromiumCache(root + "/support/Real/Cache", under: root + "/support"))
            #expect(scanner(root + "/support").scan().isEmpty)
        }
    }

    @Test("only the two shapes are allowed, and nothing deeper")
    func depth() throws {
        try withScratch { root in
            try makeProfile(root + "/App/Profiles/one")
            try makeProfile(root + "/App/Partitions/a/Partitions/b")
            #expect(!AppCaches.isChromiumCache(root + "/App/Profiles/one/Cache", under: root))
            #expect(!AppCaches.isChromiumCache(root + "/App/Partitions/a/Partitions/b/Cache", under: root))
            #expect(!AppCaches.isChromiumCache(root + "/App/IndexedDB", under: root))
            #expect(!AppCaches.isChromiumCache(root + "/App/Service Worker/CacheStorage", under: root))
            #expect(!AppCaches.isChromiumCache(root + "/App/../App/Cache", under: root + "/x"))
        }
    }

    @Test("Apple's folders and hidden ones are left alone")
    func appleAndHidden() throws {
        try withScratch { root in
            try makeProfile(root + "/com.apple.WebKit")
            try makeProfile(root + "/.hidden")
            #expect(scanner(root).scan().isEmpty)
        }
    }

    @Test("paths another target owns, and folders removed whole, are left to them")
    func exclusions() throws {
        try withScratch { root in
            try makeProfile(root + "/Code")
            try makeProfile(root + "/com.gone.app")
            var scanner = scanner(root)
            scanner.excludingPaths = [root + "/Code/Cache"]
            scanner.excludingTrees = [root + "/com.gone.app"]
            let found = scanner.scan()
            // The catalog names VS Code, so its folder is the catalog's.
            #expect(found.isEmpty)
        }
    }

    @Test("sandboxed caches are looked for only when the containers may be read")
    func sandbox() throws {
        try withScratch { root in
            try dir(root + "/support")
            try file(root + "/containers/com.vendor.app/Data/Library/Caches/blob")
            try file(root + "/containers/com.vendor.app/Data/Documents/keep.txt")
            try file(root + "/containers/com.apple.mail/Data/Library/Caches/blob")
            #expect(scanner(root + "/support").scan().isEmpty)

            let found = scanner(root + "/support", containers: root + "/containers").scan()
            #expect(found.map(\.key) == [AppCaches.sandboxKey])
            #expect(found.first?.paths == [root + "/containers/com.vendor.app/Data/Library/Caches"])
            #expect(found.first?.preservesContainer == true)
            // Refills like Application caches, so it is not in the headline.
            #expect(found.first?.refill == .immediately)
        }
    }

    @Test("keys and titles read well")
    func naming() {
        #expect(AppCaches.slug("Wispr Flow") == "wispr-flow")
        #expect(AppCaches.slug("MongoDB Compass") == "mongodb-compass")
        #expect(AppCaches.slug("t3code-v2") == "t3code-v2")
        #expect(AppCaches.displayName("discord") == "Discord")
        #expect(AppCaches.displayName("Wispr Flow") == "Wispr Flow")
        #expect(AppCaches.displayName("RealtimeBoard") == "Miro")
    }

    @Test("the floor lets these through and nothing beside them")
    func floor() {
        let support = ProtectedPaths.expand("~/Library/Application Support")
        // Not a real cache on this machine's disk: the rule reads the disk.
        #expect(!AppCaches.isRemovableInProtectedFolder(support + "/NoSuchApp-\(UUID())/Cache"))
        #expect(!AppCaches.isRemovableInProtectedFolder(support))
        #expect(!CatalogAccess.isPermittedException(support + "/Slack/IndexedDB"))
        #expect(!CatalogAccess.isPermittedException(support + "/Slack/Local Storage"))
    }
}
