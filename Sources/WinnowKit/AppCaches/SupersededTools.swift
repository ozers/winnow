import Foundation

/// Command-line tools that keep every version they ever installed, and
/// installs that were abandoned halfway.
///
/// Both are listed only against evidence that something newer is in place:
/// the version the command really runs, or a finished install next to the
/// unfinished one. Without that evidence nothing is listed.
public enum SupersededTools {

    public static func currentTargets(home: String = NSHomeDirectory(), running: RunningPrograms = .now(), now: Date = .now) -> [Target] {
        [claudeCode(home: home, running: running), codexInstalls(home: home, now: now)].compactMap { $0 }
    }

    // MARK: - Claude Code

    /// `~/.local/bin/claude` is a link to one file in `versions`; updates add
    /// a file and move the link. Kept: the linked one, anything newer (an
    /// update not switched to yet), and any a session is still running.
    static func claudeCode(home: String, running: RunningPrograms) -> Target? {
        let folder = home + "/.local/share/claude/versions"
        guard AppCaches.isRealDirectory(folder),
              let link = try? FileManager.default.destinationOfSymbolicLink(atPath: home + "/.local/bin/claude"),
              (link as NSString).deletingLastPathComponent == folder else { return nil }
        let current = (link as NSString).lastPathComponent
        guard let currentVersion = version(current), AppCaches.isRegularFile(link) else { return nil }

        let old = (DirectoryListing.read(folder) ?? []).compactMap { entry -> String? in
            let path = folder + "/" + entry.name
            guard let found = version(entry.name), found.lexicographicallyPrecedes(currentVersion),
                  AppCaches.isRegularFile(path), !running.isRunning(path) else { return nil }
            return path
        }
        guard !old.isEmpty else { return nil }
        return Target(
            key: "claude.old-versions",
            title: "Old Claude Code versions",
            producer: "Claude Code, which keeps them after updating",
            paths: old,
            tier: .userDecision,
            refill: .staysGone,
            regeneration: .manual("Any version can be installed again with claude install and its number."),
            consequence: "\(old.count) version\(old.count == 1 ? "" : "s") older than \(current), the one your claude command runs. Your settings, sessions and sign-in are kept elsewhere and are not touched.",
            preservesContainer: false,
            isSuperseded: true
        )
    }

    /// `2.1.333` as numbers; nil for anything else.
    static func version(_ name: String) -> [Int]? {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, !parts.contains(nil) else { return nil }
        return parts.compactMap { $0 }
    }

    // MARK: - Codex

    /// Codex unpacks a runtime into `codex-runtime-install-…` and moves it
    /// into place. An install that was cut short leaves that folder, download
    /// and all. Listed once a finished runtime newer than it is there, and
    /// only after a week, so one under way is never taken for an old one.
    static func codexInstalls(home: String, now: Date) -> Target? {
        let folder = home + "/.cache/codex-runtimes"
        guard let finished = modified(folder + "/codex-primary-runtime/runtime.json") else { return nil }
        let abandoned = (DirectoryListing.read(folder) ?? []).compactMap { entry -> String? in
            let path = folder + "/" + entry.name
            guard entry.isDirectory, entry.name.hasPrefix("codex-runtime-install-"),
                  let started = modified(path), started < finished,
                  now.timeIntervalSince(started) > 7 * 86_400 else { return nil }
            return path
        }
        guard !abandoned.isEmpty else { return nil }
        return Target(
            key: "codex.unfinished-installs",
            title: "Unfinished Codex installs",
            producer: "Codex, setting up its runtime",
            paths: abandoned,
            tier: .userDecision,
            refill: .staysGone,
            regeneration: .manual("Nothing to bring back: the runtime Codex uses is installed."),
            consequence: "What an install that was cut short left behind. The runtime Codex finished installing later is next to it and is not touched.",
            preservesContainer: false,
            isSuperseded: true
        )
    }

    private static func modified(_ path: String) -> Date? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
    }
}
