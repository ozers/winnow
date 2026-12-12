import Foundation

/// Launch agents and daemons whose program is gone.
///
/// An app that installs a background helper writes a property list into a
/// `LaunchAgents` or `LaunchDaemons` folder, and dragging the app to the
/// Trash leaves it there. launchd then tries to start a program that no
/// longer exists, at every login, for good. The files are tiny; the point of
/// listing them is that they are the part of a removed app that keeps
/// running, or trying to.
///
/// An item counts as orphaned only when the program it names is an absolute
/// path that does not exist. Items that name no path (`BundleProgram`, which
/// a sandboxed app's helper uses, resolved inside the app by launchd) are
/// left alone, and so is a program on another disk under `/Volumes`, which
/// may only be unplugged.
///
/// The ones in `~/Library/LaunchAgents` are the user's, and are offered as
/// leftovers, one by one. The ones in `/Library` belong to the system and
/// need an administrator to remove: Winnow only says what to run.
public enum LaunchItems {

    public static let keyPrefix = "launchagent."

    public static let userFolder = "~/Library/LaunchAgents"
    public static let systemFolders = ["/Library/LaunchAgents", "/Library/LaunchDaemons"]

    /// One property list, read.
    public struct Item: Sendable, Equatable {
        public var plist: String
        public var label: String
        /// The program launchd would start.
        public var program: String
        public var modified: Date
        /// Whether launchd holds it now. Nil when not asked, or no clear
        /// answer. An item that is switched off stays on disk, not loaded.
        public var isLoaded: Bool? = nil
        /// True for a daemon, which launchd runs as root in the system domain.
        public var isDaemon: Bool {
            plist.hasPrefix("/Library/LaunchDaemons/")
        }
    }

    // MARK: - This Mac

    /// The user's orphaned agents, as leftover targets.
    public static func currentTargets() -> [Target] {
        orphans(in: ProtectedPaths.expand(userFolder)).map(target(for:))
    }

    /// Orphaned items in the system folders, for the doctor.
    public static func currentSystemOrphans(runner: some CommandRunner = SystemCommandRunner()) -> [Item] {
        systemFolders.flatMap { orphans(in: $0) }.map { item in
            var item = item
            item.isLoaded = isLoaded(item, runner: runner)
            return item
        }
    }

    /// Asks launchd, which answers without an administrator. Only its own
    /// "could not find service" counts as not loaded.
    static func isLoaded(_ item: Item, runner: some CommandRunner) -> Bool? {
        let domain = item.isDaemon ? "system" : "gui/\(getuid())"
        switch runner.run("/bin/launchctl", ["print", "\(domain)/\(item.label)"], timeout: 5) {
        case .finished(status: 0, stdout: _): return true
        case .finished(status: 113, stdout: _): return false
        default: return nil
        }
    }

    // MARK: - The rule

    /// Orphaned items in one folder, sorted by label.
    public static func orphans(in folder: String) -> [Item] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.sorted().compactMap { name in
            guard name.hasSuffix(".plist"), !name.hasPrefix(".") else { return nil }
            return orphan(at: folder + "/" + name)
        }
        .sorted { $0.label < $1.label }
    }

    /// The item at `path` when it is a regular file whose program is
    /// missing; nil otherwise, including when it cannot be read.
    public static func orphan(at path: String) -> Item? {
        guard AppCaches.isRegularFile(path),
              let data = FileManager.default.contents(atPath: path),
              let value = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let plist = value as? [String: Any] else { return nil }
        guard let program = program(in: plist), isMissing(program) else { return nil }
        let label = (plist["Label"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        var info = stat()
        lstat(path, &info)
        return Item(
            plist: path,
            label: label,
            program: program,
            modified: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
        )
    }

    /// `Program`, or the first of `ProgramArguments`: what launchd runs.
    static func program(in plist: [String: Any]) -> String? {
        if let program = plist["Program"] as? String, !program.isEmpty { return program }
        if let arguments = plist["ProgramArguments"] as? [String], let first = arguments.first, !first.isEmpty {
            return first
        }
        return nil
    }

    /// Gone for certain: an absolute path, not on another disk, and nothing
    /// at it. A link to nowhere counts as gone; launchd cannot run it either.
    static func isMissing(_ program: String) -> Bool {
        let expanded = (program as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/"), !expanded.hasPrefix("/Volumes/") else { return false }
        return !FileManager.default.fileExists(atPath: expanded)
    }

    // MARK: - Presenting

    static func target(for item: Item) -> Target {
        Target(
            key: keyPrefix + item.label.lowercased(),
            title: "\(item.label) launch agent",
            producer: "An app that set \(item.label) to start at login, and is gone",
            paths: [item.plist],
            tier: .userDecision,
            refill: .staysGone,
            regeneration: .manual("Not by itself. Reinstalling the app that made it puts it back."),
            consequence: "launchd stops trying to start \((item.program as NSString).abbreviatingWithTildeInPath), which is no longer on this Mac. If it was loaded, the attempts stop at the next login. Frees almost no space: this is about what runs, not what is stored.",
            preservesContainer: false,
            origin: .leftover(bundleID: item.label, confidence: .possible, lastModified: item.modified, match: .launchAgent)
        )
    }

    /// What to run to remove a system item. Winnow never runs it.
    ///
    /// Stopping an item launchd does not hold prints "Boot-out failed", which
    /// reads as if the removal went wrong, so that half is left out then.
    public static func remedies(for item: Item) -> [Remedy] {
        let remove = "sudo rm \(quoted(item.plist))"
        if item.isLoaded == false {
            return [Remedy(
                command: remove,
                why: "Removes the item, so launchd cannot try to start \(item.program), which is gone. It is not loaded now, so there is nothing to stop.",
                needsAdmin: true
            )]
        }
        let domain = item.isDaemon ? "system" : "gui/$(id -u)"
        return [Remedy(
            command: "sudo launchctl bootout \(domain)/\(quotedIfNeeded(item.label)); \(remove)",
            why: "Stops launchd trying to start \(item.program), which is gone, and removes the item."
                + (item.isLoaded == nil ? " If the first half says \"No such process\", it was not loaded; the item is removed all the same." : ""),
            needsAdmin: true
        )]
    }

    /// Why these are worth removing, without claiming launchd is trying to
    /// start something it does not hold.
    public static func explanation(for items: [Item]) -> String {
        let removal = "They take no space; removing them needs an administrator."
        let idle = items.filter { $0.isLoaded == false }.count
        if idle == 0 { return "launchd tries to start them, and cannot. " + removal }
        if idle == items.count { return "None is loaded now, so nothing is being tried. " + removal }
        return "\(idle) of \(items.count) \(idle == 1 ? "is" : "are") not loaded now. " + removal
    }

    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The label comes out of a file an app wrote, and this is pasted after
    /// `sudo`: anything but a plain identifier is quoted.
    private static func quotedIfNeeded(_ label: String) -> String {
        let plain = label.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0))
        }
        return plain ? label : quoted(label)
    }
}
