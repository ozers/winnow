import Foundation
import Testing
@testable import WinnowKit

/// These tests exist because the whole point of Winnow is that its numbers are
/// not `du`'s numbers. If a clone stops being detected, the product quietly
/// becomes one more cleaner that overstates what it can free, and nothing else
/// in the code would complain.
@Suite struct CloneAwarenessTests {

    /// Makes a scratch directory on the volume under test and cleans it up.
    private func withScratch(_ body: (String) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try body(base.path)
    }

    private func write(_ bytes: Int, to path: String) throws {
        let data = Data(repeating: 0x41, count: bytes)
        try data.write(to: URL(fileURLWithPath: path))
    }

    @Test("a clone adds allocated bytes but almost no reclaimable bytes")
    func cloneIsNotDoubleCounted() throws {
        try withScratch { root in
            let original = root + "/original.bin"
            try write(4 * 1024 * 1024, to: original)

            let before = DiskScanner().scan(root: root).total
            // Guard the premise: if the volume will not answer PRIVATESIZE at
            // all, this test proves nothing about clone handling.
            try #require(before.hasCompleteCloneData,
                         "volume did not report private sizes; test is meaningless here")
            #expect(before.reclaimable >= 4 * 1024 * 1024)

            // clonefile(2) is what Finder's Duplicate and `cp -c` use.
            let clone = root + "/clone.bin"
            #expect(clonefile(original, clone, 0) == 0)

            let after = DiskScanner().scan(root: root).total

            // Both files now report their full allocation...
            #expect(after.allocated > before.allocated)

            // ...while the reclaim figure *drops to nothing*: neither file can
            // be deleted for any gain, because each shares all its blocks with
            // the other. A du-style tool would claim the directory doubled.
            #expect(after.reclaimable < 1024 * 1024,
                    "clone pair reports \(after.reclaimable) reclaimable bytes; blocks are shared")

            // The gap between "on disk" and "yours to reclaim" is exactly the
            // shared data, which is what the UI has to explain rather than
            // quietly drop.
            #expect(after.allocated - after.reclaimable == after.allocated)
            #expect(after.fileCount == 2)
        }
    }

    @Test("a sparse file is measured by what it occupies, not what it claims")
    func sparseFileIsNotOverstated() throws {
        try withScratch { root in
            let path = root + "/sparse.bin"
            let fd = open(path, O_CREAT | O_RDWR, 0o644)
            try #require(fd >= 0)
            // Claim 512 MB, write one byte at the end.
            #expect(ftruncate(fd, 512 * 1024 * 1024) == 0)
            var byte: UInt8 = 1
            #expect(pwrite(fd, &byte, 1, 512 * 1024 * 1024 - 1) == 1)
            close(fd)

            let total = DiskScanner().scan(root: root).total
            #expect(total.logical >= 512 * 1024 * 1024)
            #expect(total.allocated < 16 * 1024 * 1024,
                    "sparse file reported \(total.allocated) allocated bytes")
        }
    }

    @Test("a second hard link contributes no reclaimable bytes")
    func hardLinkCountedOnce() throws {
        try withScratch { root in
            let original = root + "/original.bin"
            try write(2 * 1024 * 1024, to: original)
            let before = DiskScanner().scan(root: root).total

            #expect(link(original, root + "/second.bin") == 0)
            let after = DiskScanner().scan(root: root).total

            #expect(after.reclaimable == before.reclaimable,
                    "hard link changed reclaimable from \(before.reclaimable) to \(after.reclaimable)")
            #expect(after.hardLinkedBytes > 0, "the skipped link should be reported, not hidden")
        }
    }

    @Test("names and sizes survive a directory with many entries")
    func enumeratesManyEntries() throws {
        try withScratch { root in
            // Enough entries to need several getattrlistbulk batches, with
            // names of varying length to shake out packing-offset mistakes.
            for index in 0..<900 {
                let name = String(repeating: "n", count: (index % 40) + 1) + "\(index)"
                try write(1024, to: root + "/" + name)
            }
            let result = DiskScanner().scan(root: root)
            #expect(result.total.fileCount == 900)
            #expect(result.gaps.isEmpty)
        }
    }
}

@Suite struct SafetyTests {

    @Test("the never-delete floor covers children, not just exact paths")
    func floorCoversChildren() {
        let documents = ProtectedPaths.expand("~/Documents")
        #expect(ProtectedPaths.isDeletionBlocked(documents))
        #expect(ProtectedPaths.isDeletionBlocked(documents + "/taxes/2026.pdf"))
        #expect(ProtectedPaths.isDeletionBlocked(ProtectedPaths.expand("~/.ssh/id_ed25519")))
    }

    @Test("a sibling with a shared prefix is not swept up by the floor")
    func floorDoesNotOvermatch() {
        // "~/Documents-old" must not be protected merely because it starts
        // with a protected path's characters.
        let lookalike = ProtectedPaths.expand("~/Documents-old")
        #expect(!ProtectedPaths.isDeletionBlocked(lookalike))
    }

    @Test("no catalog entry points inside the never-delete floor")
    func catalogRespectsTheFloor() {
        for target in Catalog.targets {
            for pattern in target.paths {
                let path = ProtectedPaths.expand(pattern)
                guard !path.contains("*") else { continue }
                let allowed = TargetSurvey.expand(pattern)
                    .allSatisfy { !ProtectedPaths.isDeletionBlocked($0) || isKnownException($0) }
                #expect(allowed, "catalog entry \(target.key) points at protected \(path)")
            }
        }
    }

    private func isKnownException(_ path: String) -> Bool {
        path.contains("/Application Support/Code/Cache")
            || path.contains("/Application Support/Code/CachedData")
            || path.contains("/Application Support/Code/CachedExtensionVSIXs")
    }

    @Test("glob expansion refuses more than one wildcard")
    func globStaysNarrow() {
        #expect(TargetSurvey.expand("~/a/*/b/*/c").isEmpty)
    }

    @Test("every user-decision target explains itself")
    func riskyTargetsAreExplained() {
        for target in Catalog.targets where target.tier == .userDecision {
            #expect(target.consequence.count > 40,
                    "\(target.key) is the riskiest tier and needs a real explanation")
        }
    }
}

@Suite struct OverlapTests {

    private func finding(_ key: String, _ path: String, reclaimable: Int64) -> Finding {
        var total = ByteTotal()
        total.reclaimable = reclaimable
        total.allocated = reclaimable
        let target = Target(
            key: key,
            title: key,
            producer: "test",
            paths: [path],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "test"),
            consequence: "test"
        )
        return Finding(target: target, located: [(path, total)], gaps: [])
    }

    @Test("a nested target's bytes are not also counted by its parent")
    func nestedTargetIsDeductedFromParent() {
        // The real case: ~/Library/Caches is a target, and so are two things
        // inside it. Summed naively, the shared bytes appear three times.
        let findings = [
            finding("all-caches", "/Users/x/Library/Caches", reclaimable: 1_000),
            finding("chrome", "/Users/x/Library/Caches/Google/Chrome", reclaimable: 600),
            finding("brew", "/Users/x/Library/Caches/Homebrew", reclaimable: 300),
        ]

        let adjusted = TargetSurvey.removingOverlap(in: findings)
        let byKey = Dictionary(uniqueKeysWithValues: adjusted.map { ($0.target.key, $0.total.reclaimable) })

        #expect(byKey["chrome"] == 600, "the specific target keeps its bytes")
        #expect(byKey["brew"] == 300)
        #expect(byKey["all-caches"] == 100, "the parent keeps only what is not claimed")

        let sum = adjusted.reduce(0) { $0 + $1.total.reclaimable }
        #expect(sum == 1_000, "the total must equal the real bytes on disk, not 1,900")
    }

    @Test("a sibling path that merely shares a prefix is left alone")
    func siblingPrefixIsNotTreatedAsNested() {
        let findings = [
            finding("caches", "/Users/x/Library/Caches", reclaimable: 500),
            finding("caches-old", "/Users/x/Library/Caches-old", reclaimable: 400),
        ]
        let adjusted = TargetSurvey.removingOverlap(in: findings)
        let byKey = Dictionary(uniqueKeysWithValues: adjusted.map { ($0.target.key, $0.total.reclaimable) })
        #expect(byKey["caches"] == 500)
        #expect(byKey["caches-old"] == 400)
    }

    @Test("the same path in two targets is counted once")
    func duplicatePathCountedOnce() {
        let findings = [
            finding("first", "/Users/x/.cache", reclaimable: 700),
            finding("second", "/Users/x/.cache", reclaimable: 700),
        ]
        let adjusted = TargetSurvey.removingOverlap(in: findings)
        let sum = adjusted.reduce(0) { $0 + $1.total.reclaimable }
        #expect(sum == 700)
    }
}

@Suite struct UnreadableRootTests {

    @Test("an unreadable directory is reported as unreadable, not as empty")
    func unreadableRootIsNotReportedAsZero() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-perm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: base.path)
            try? FileManager.default.removeItem(at: base)
        }
        let root = base.resolvingSymlinksInPath().path
        try Data(repeating: 7, count: 4096).write(to: URL(fileURLWithPath: root + "/hidden.bin"))

        // Take away the ability to open it, which is what TCC effectively does
        // to ~/.Trash and ~/Library/Caches without Full Disk Access.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root)

        let result = DiskScanner().scan(root: root)

        #expect(result.total.reclaimable == 0, "there is genuinely nothing to report")
        #expect(result.rootWasUnreadable, "but the zero must be labelled as a refusal, not a measurement")
        #expect(result.actionableGaps.count == 1)
    }

    @Test("a genuinely empty directory is not mistaken for an unreadable one")
    func emptyRootIsNotFlagged() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let result = DiskScanner().scan(root: base.resolvingSymlinksInPath().path)
        #expect(result.total.reclaimable == 0)
        #expect(!result.rootWasUnreadable)
    }
}
