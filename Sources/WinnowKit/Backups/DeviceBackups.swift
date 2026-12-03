import Foundation

/// iPhone and iPad backups that Finder keeps on this Mac.
///
/// Often the largest thing in `~/Library`, and the one most likely to be
/// forgotten: Finder keeps one per device and never removes it. Each is shown
/// on its own, named after the device it came from, and only ever removed by
/// name. A backup can be the only copy of what was on a device, so it is
/// never part of a bulk clean-up.
///
/// They live in `~/Library/Application Support/MobileSync/Backup`, which is on
/// the floor. The exception is one folder deep, and only for a folder laid out
/// like a backup, with no link anywhere on the way: people who move their
/// backups to an external disk usually do it with a link, and Winnow does not
/// follow one into a disk it was not asked about.
public enum DeviceBackups {

    public static let keyPrefix = "backup."
    static let root = "~/Library/Application Support/MobileSync/Backup"

    /// This Mac's backups as targets. Reading them needs Full Disk Access;
    /// without it there is nothing to list.
    public static func currentTargets() -> [Target] {
        guard FullDiskAccess.isProbablyGranted else { return [] }
        return DeviceBackupScanner(root: ProtectedPaths.expand(root)).scan()
    }

    /// The floor's exception for backups, decided again from the disk at
    /// every call.
    public static func isRemovableInProtectedFolder(_ path: String) -> Bool {
        isBackup(path, under: ProtectedPaths.expand(root))
    }

    /// `path` is a folder directly in `root`, `root` and everything above it
    /// up to `Application Support` are real folders, and the folder holds a
    /// backup's `Info.plist` and manifest.
    static func isBackup(_ path: String, under root: String) -> Bool {
        guard path.hasPrefix(root + "/") else { return false }
        let name = String(path.dropFirst(root.count + 1))
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix("."),
              name != "..", name != "." else { return false }
        // The backup folder, `Backup` and `MobileSync`: a link at any of them
        // would send the removal somewhere else.
        let parent = (root as NSString).deletingLastPathComponent
        for folder in [parent, root, path] {
            guard AppCaches.isRealDirectory(folder) else { return false }
        }
        return AppCaches.isRegularFile(path + "/Info.plist")
            && (AppCaches.isRegularFile(path + "/Manifest.db") || AppCaches.isRegularFile(path + "/Manifest.plist"))
    }
}

/// Finds backups in one folder, so tests can point it at a scratch one.
public struct DeviceBackupScanner: Sendable {
    let root: String

    public init(root: String) {
        self.root = root
    }

    public func scan() -> [Target] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).sorted()
        return names.compactMap { name in
            let path = root + "/" + name
            guard DeviceBackups.isBackup(path, under: root) else { return nil }
            return Self.target(for: Backup(path: path))
        }
    }

    /// What a backup says about itself. Every field is optional: an old or
    /// half-written backup may lack any of them, and a missing name is shown
    /// as missing rather than guessed.
    struct Backup {
        let path: String
        let deviceName: String?
        let productName: String?
        let lastBackup: Date?
        let isEncrypted: Bool

        init(path: String) {
            self.path = path
            let info = Self.plist(path + "/Info.plist")
            deviceName = (info["Device Name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            productName = (info["Product Name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            lastBackup = info["Last Backup Date"] as? Date
            isEncrypted = Self.plist(path + "/Manifest.plist")["IsEncrypted"] as? Bool ?? false
        }

        private static func plist(_ path: String) -> [String: Any] {
            guard let data = FileManager.default.contents(atPath: path),
                  let value = try? PropertyListSerialization.propertyList(from: data, format: nil),
                  let dictionary = value as? [String: Any] else { return [:] }
            return dictionary
        }
    }

    static func target(for backup: Backup) -> Target {
        let name = (backup.path as NSString).lastPathComponent
        let device = backup.deviceName ?? backup.productName ?? "Unnamed device"
        let when = backup.lastBackup?.formatted(date: .abbreviated, time: .omitted)

        var producer = "Finder"
        if let product = backup.productName, product != device { producer += ", from \(device) (\(product))" }
        if let when { producer += ", last backed up \(when)" }

        var consequence = "This is a copy of what was on \(device)"
        consequence += when.map { " on \($0)" } ?? ""
        consequence += ": messages, photos not kept in iCloud, and app data"
        consequence += backup.isEncrypted ? ", and because it is encrypted, saved passwords and Health data too." : "."
        consequence += " If the device is lost or reset before it is backed up again, this is the copy that would have brought it back. Back the device up again first, or keep this one."

        return Target(
            key: DeviceBackups.keyPrefix + name.lowercased(),
            title: "\(device) backup",
            producer: producer,
            paths: [backup.path],
            tier: .userDecision,
            refill: .staysGone,
            regeneration: .manual("Not this one. Connect the device and back it up in Finder to make a new one, which holds what the device has then."),
            consequence: consequence,
            preservesContainer: false
        )
    }
}
