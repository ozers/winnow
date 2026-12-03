import Foundation
import Testing
@testable import WinnowKit

/// The map names folders Winnow does not understand. These hold that it
/// points at the most specific big folder, never counts what the catalog
/// already lists, and never opens a package.
@Suite struct FolderMapTests {

    private let gb: Int64 = 1_000_000_000

    /// A node whose total is its own `bytes` plus its children's.
    private func node(_ path: String, _ bytes: Int64 = 0, _ children: [ScanNode] = []) -> ScanNode {
        var total = ByteTotal()
        total.reclaimable = bytes + children.reduce(0) { $0 + $1.total.reclaimable }
        return ScanNode(path: path, name: (path as NSString).lastPathComponent, total: total, children: children)
    }

    private func draw(_ root: ScanNode, known: Set<String> = [], packages: Set<String> = []) -> (entries: [FolderMap.Entry], explained: Int64) {
        FolderMapper.draw(root, known: known, threshold: gb, isPackage: { packages.contains($0) })
    }

    @Test("points at the most specific folder that holds the space")
    func drillsDown() {
        let tree = node("/h", 0, [
            node("/h/Projects", 0, [
                node("/h/Projects/video", 0, [node("/h/Projects/video/raw", 5 * gb)]),
                node("/h/Projects/small", gb / 10),
            ]),
        ])
        let entries = draw(tree).entries
        #expect(entries.map(\.path) == ["/h/Projects/video/raw"])
        #expect(entries.first?.kind == .folder)
    }

    @Test("what the catalog lists is taken out, all the way up")
    func knownIsTakenOut() {
        let tree = node("/h", 0, [
            node("/h/Library", 0, [
                node("/h/Library/Caches", 8 * gb),
                node("/h/Library/Mystery", 2 * gb),
            ]),
        ])
        let drawn = draw(tree, known: ["/h/Library/Caches"])
        #expect(drawn.entries.map(\.path) == ["/h/Library/Mystery"])
        #expect(drawn.entries.first?.bytes == 2 * gb)
        #expect(drawn.explained == 8 * gb)
    }

    @Test("space spread across a folder is listed as the rest of it")
    func rest() {
        let tree = node("/h", 0, [
            node("/h/Work", 3 * gb, [node("/h/Work/big", 2 * gb)]),
        ])
        let entries = draw(tree).entries
        #expect(entries.count == 2)
        #expect(entries.contains(.init(path: "/h/Work", bytes: 3 * gb, kind: .rest, hint: nil)))
        #expect(entries.contains(.init(path: "/h/Work/big", bytes: 2 * gb, kind: .folder, hint: nil)))
    }

    @Test("small things add up to one entry, not many")
    func manySmall() {
        let children = (0..<20).map { node("/h/Data/f\($0)", gb / 10) }
        let entries = draw(node("/h", 0, [node("/h/Data", 0, children)])).entries
        #expect(entries.map(\.path) == ["/h/Data"])
        #expect(entries.first?.bytes == 2 * gb)
    }

    @Test("a package is one thing and is never opened")
    func packages() {
        let tree = node("/h", 0, [
            node("/h/Pictures", 0, [
                node("/h/Pictures/Photos Library.photoslibrary", 0, [
                    node("/h/Pictures/Photos Library.photoslibrary/originals", 40 * gb),
                ]),
            ]),
        ])
        let entries = draw(tree, packages: ["/h/Pictures/Photos Library.photoslibrary"]).entries
        #expect(entries.map(\.path) == ["/h/Pictures/Photos Library.photoslibrary"])
        #expect(entries.first?.kind == .package)
    }

    @Test("under the threshold there is nothing to show")
    func belowThreshold() {
        #expect(draw(node("/h", gb / 2)).entries.isEmpty)
    }

    @Test("deep enough to see every known path")
    func depth() {
        #expect(FolderMapper.depthNeeded(for: [], under: "/h") == 6)
        #expect(FolderMapper.depthNeeded(for: ["/h/a/b/c/d/e/f/g"], under: "/h") == 8)
        #expect(FolderMapper.depthNeeded(for: ["/elsewhere/a/b/c/d/e/f/g/h"], under: "/h") == 6)
    }

    @Test("hints come from where a folder sits, and only when it says")
    func hints() {
        let home = "/Users/x"
        #expect(FolderMapper.hint(for: home + "/Library/Application Support/Steam/steamapps", home: home) == "Kept by Steam")
        #expect(FolderMapper.hint(for: home + "/Library/Containers/com.docker.docker", home: home) == "The container of com.docker.docker")
        #expect(FolderMapper.hint(for: home + "/Pictures/Photos Library.photoslibrary", home: home) == "A Photos library")
        #expect(FolderMapper.hint(for: home + "/.cache", home: home)?.contains("hidden") == true)
        #expect(FolderMapper.hint(for: home + "/.npm/_npx", home: home) == "Inside the hidden folder ~/.npm")
        #expect(FolderMapper.hint(for: home + "/projects/thing", home: home) == nil)
        #expect(FolderMapper.hint(for: "/elsewhere/x", home: home) == nil)
        #expect(FolderMapper.hint(for: "/Volumes/D/app/build/ios", home: home)?.contains("build folder") == true)
        #expect(FolderMapper.hint(for: home + "/code/web/node_modules", home: home)?.contains("node_modules") == true)
    }

    @Test("a real walk: known paths out, skipped folders reported, not counted")
    func realWalk() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("winnow-map-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.resolvingSymlinksInPath().path
        for (dir, kb) in [("mystery/deep", 256), ("cache", 512)] {
            try FileManager.default.createDirectory(atPath: root + "/" + dir, withIntermediateDirectories: true)
            try Data(repeating: 0x41, count: kb * 1024).write(to: URL(fileURLWithPath: root + "/" + dir + "/blob"))
        }
        var mapper = FolderMapper(known: [root + "/cache"], threshold: 100 * 1024)
        mapper.threshold = 100 * 1024
        let map = mapper.map(root: root)
        #expect(map.entries.map(\.path) == [root + "/mystery/deep"])
        #expect(map.explained >= 512 * 1024)
        #expect(map.unreadable.isEmpty)
    }
}
