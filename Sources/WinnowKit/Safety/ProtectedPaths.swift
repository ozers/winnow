import Foundation

/// Places the scanner refuses to enter, and places the cleaner refuses to
/// touch. Two separate lists, because they answer different questions.
public enum ProtectedPaths {

    /// Not entered during a scan. These are either other volumes reached
    /// through the boot volume's firmlinks, or synthetic trees where walking
    /// would double-count or never finish.
    ///
    /// Without this list a scan of `/` counts the data volume twice, which is
    /// the classic reason a home-grown analyzer reports a disk as twice its
    /// real size.
    public static let notTraversed: [String] = [
        "/System/Volumes",
        "/Volumes",
        "/dev",
        "/net",
        "/home",
        "/.vol",
        "/.VolumeIcon.icns",
        "/private/var/vm",       // swap and sleepimage; managed by the kernel
        "/private/var/db/lockdown",
    ]

    /// Never offered for deletion, whatever a catalog rule or a scan says.
    ///
    /// This is a floor, not a policy. Rules are allowed to be conservative on
    /// top of it; nothing is allowed to go under it.
    public static let neverDeleted: [String] = [
        "~/Documents",
        "~/Desktop",
        "~/Pictures",
        "~/Movies",
        "~/Music",
        "~/Library/Keychains",
        "~/Library/Mail",
        "~/Library/Messages",
        "~/Library/Preferences",
        "~/Library/Application Support",
        "~/Library/Mobile Documents",   // iCloud Drive
        // The per-user Spotlight index of what apps donate — Mail, Notes,
        // Messages. Deleting it does not free space for long and leaves
        // search broken until macOS rebuilds it; the cache folder named
        // com.apple.Spotlight under ~/Library/Caches is not this.
        "~/Library/Metadata/CoreSpotlight",
        "~/.ssh",
        "~/.gnupg",
        "~/.aws",
        "~/.config",
        "/System",
        "/Library/Keychains",
        "/usr",
        "/bin",
        "/sbin",
        "/etc",
    ]

    private static let home = FileManager.default.homeDirectoryForCurrentUser.path

    public static func expand(_ path: String) -> String {
        var expanded = path
        if expanded.hasPrefix("~") {
            expanded = home + String(expanded.dropFirst(1))
        }
        if expanded.contains("$FLUTTER_ROOT") {
            guard let root = flutterRoot else { return "" }
            expanded = expanded.replacingOccurrences(of: "$FLUTTER_ROOT", with: root)
        }
        return expanded
    }

    /// Finds the Flutter SDK, which on a developer Mac is frequently not in the
    /// home folder — a checkout on an external disk is normal. Trusting
    /// `~/flutter` would simply miss it.
    static let flutterRoot: String? = {
        if let declared = ProcessInfo.processInfo.environment["FLUTTER_ROOT"],
           !declared.isEmpty {
            return declared
        }
        // Resolve the `flutter` launcher on PATH back to its SDK root. The
        // binary lives at <root>/bin/flutter, and may be reached via symlink.
        for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            let candidate = String(directory) + "/flutter"
            guard FileManager.default.isExecutableFile(atPath: candidate) else { continue }
            let resolved = (candidate as NSString).resolvingSymlinksInPath
            let binDirectory = (resolved as NSString).deletingLastPathComponent
            if (binDirectory as NSString).lastPathComponent == "bin" {
                return (binDirectory as NSString).deletingLastPathComponent
            }
        }
        return nil
    }()

    /// True when the scanner must not descend into `path`.
    public static func isTraversalBlocked(_ path: String) -> Bool {
        notTraversed.contains { expand($0) == path }
    }

    /// True when `path` is, or sits inside, something that must never be
    /// deleted. Checked at the moment of deletion, not only when the plan is
    /// built, so a path that becomes protected in between is still caught.
    public static func isDeletionBlocked(_ path: String) -> Bool {
        let target = (path as NSString).standardizingPath
        for raw in neverDeleted {
            let guarded = expand(raw)
            if target == guarded { return true }
            if target.hasPrefix(guarded + "/") { return true }
        }
        return false
    }
}
