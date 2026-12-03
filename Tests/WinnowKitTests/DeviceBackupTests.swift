import Foundation
import Testing
@testable import WinnowKit

/// A device backup can be the only copy of a phone. These hold the rules that
/// keep it out of anything automatic, and the shape a folder must have before
/// the floor lets it through.
@Suite struct DeviceBackupTests {

    private func withScratch(_ body: (String) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("winnow-backups-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try body(base.path.hasPrefix("/var/") ? "/private" + base.path : base.resolvingSymlinksInPath().path)
    }

    private func write(_ plist: [String: Any], to path: String) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: path))
    }

    /// A backup the way Finder writes one.
    private func makeBackup(
        _ path: String,
        device: String? = "Özer's iPhone",
        product: String? = "iPhone 15 Pro",
        encrypted: Bool = false
    ) throws {
        try FileManager.default.createDirectory(atPath: path + "/00", withIntermediateDirectories: true)
        var info: [String: Any] = ["Last Backup Date": Date(timeIntervalSince1970: 1_780_000_000)]
        if let device { info["Device Name"] = device }
        if let product { info["Product Name"] = product }
        try write(info, to: path + "/Info.plist")
        try write(["IsEncrypted": encrypted], to: path + "/Manifest.plist")
        try Data(repeating: 0, count: 4096).write(to: URL(fileURLWithPath: path + "/Manifest.db"))
        try Data(repeating: 0x41, count: 64 * 1024).write(to: URL(fileURLWithPath: path + "/00/00a1b2"))
    }

    private func backupRoot(_ scratch: String) throws -> String {
        let root = scratch + "/MobileSync/Backup"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        return root
    }

    @Test("each backup is its own item, named after its device, and never in bulk")
    func found() throws {
        try withScratch { scratch in
            let root = try backupRoot(scratch)
            try makeBackup(root + "/00008130-001A2B3C4D5E")
            let found = DeviceBackupScanner(root: root).scan()
            #expect(found.count == 1)
            let target = try #require(found.first)
            #expect(target.key == "backup.00008130-001a2b3c4d5e")
            #expect(target.title == "Özer's iPhone backup")
            #expect(target.producer.contains("iPhone 15 Pro"))
            #expect(target.tier == .userDecision)
            #expect(target.refill == .staysGone)
            #expect(target.preservesContainer == false)

            let finding = TargetSurvey().measure(target, among: found)
            for selection in [DeletionPlan.Selection.selfRebuilding, .includingRebuilds] {
                #expect(selection.offered(from: [finding]).isEmpty)
            }
            let proposal = CleanupProposal(findings: [finding])
            #expect(proposal.buckets.isEmpty)
            #expect(proposal.optional.map(\.target.key) == [target.key])
        }
    }

    @Test("an encrypted backup says what else it holds")
    func encrypted() throws {
        try withScratch { scratch in
            let root = try backupRoot(scratch)
            try makeBackup(root + "/A", encrypted: true)
            try makeBackup(root + "/B", encrypted: false)
            let found = DeviceBackupScanner(root: root).scan()
            #expect(found[0].consequence.contains("Health"))
            #expect(!found[1].consequence.contains("Health"))
        }
    }

    @Test("a backup with no name is not given one")
    func unnamed() throws {
        try withScratch { scratch in
            let root = try backupRoot(scratch)
            try makeBackup(root + "/A", device: nil, product: nil)
            #expect(DeviceBackupScanner(root: root).scan().first?.title == "Unnamed device backup")
        }
    }

    @Test("a folder is a backup only with a backup's files in it")
    func shape() throws {
        try withScratch { scratch in
            let root = try backupRoot(scratch)
            try FileManager.default.createDirectory(atPath: root + "/Empty", withIntermediateDirectories: true)
            try FileManager.default.createDirectory(atPath: root + "/InfoOnly", withIntermediateDirectories: true)
            try write(["Device Name": "x"], to: root + "/InfoOnly/Info.plist")
            try makeBackup(root + "/.Hidden")
            #expect(DeviceBackupScanner(root: root).scan().isEmpty)
            #expect(!DeviceBackups.isBackup(root, under: root))
            #expect(!DeviceBackups.isBackup(root + "/../Backup", under: root))
        }
    }

    @Test("links are refused: the backup, the Backup folder, and MobileSync")
    func links() throws {
        try withScratch { scratch in
            try makeBackup(scratch + "/external/A")
            // A backup that is a link.
            let root = try backupRoot(scratch)
            try FileManager.default.createSymbolicLink(atPath: root + "/A", withDestinationPath: scratch + "/external/A")
            #expect(!DeviceBackups.isBackup(root + "/A", under: root))
            #expect(DeviceBackupScanner(root: root).scan().isEmpty)

            // The whole Backup folder moved to another disk with a link.
            try FileManager.default.createDirectory(atPath: scratch + "/other/MobileSync", withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: scratch + "/other/MobileSync/Backup", withDestinationPath: scratch + "/external")
            #expect(!DeviceBackups.isBackup(scratch + "/other/MobileSync/Backup/A", under: scratch + "/other/MobileSync/Backup"))
        }
    }

    @Test("the floor lets a backup through and nothing beside it")
    func floor() {
        let support = ProtectedPaths.expand("~/Library/Application Support")
        #expect(!DeviceBackups.isRemovableInProtectedFolder(support + "/MobileSync/Backup"))
        #expect(!DeviceBackups.isRemovableInProtectedFolder(support + "/MobileSync"))
        #expect(!DeviceBackups.isRemovableInProtectedFolder(support + "/MobileSync/Backup/\(UUID())"))
        #expect(!CatalogAccess.isPermittedException(support + "/MobileSync/Backup"))
    }
}
