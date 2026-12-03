import CoreServices
import Foundation

/// What an app that is no longer installed left behind in `~/Library`.
///
/// Uninstalling a Mac app means dragging it to the Trash, which takes the app
/// and none of what it wrote: its sandbox container, its Application Support
/// folder, its web storage. Those are often the largest things in `~/Library`
/// that nothing will ever read again.
///
/// The hard part is not finding folders but being sure. A folder is only
/// called a leftover when all of these hold:
///
/// - its name is a bundle identifier (`com.vendor.app`), so there is
///   something exact to look up. A folder called `Slack` could be anyone's,
///   so a plain name counts only in one case: a folder in
///   `~/Library/Application Support` laid out as a Chromium profile, the way
///   Electron apps lay out theirs, that no installed app's name matches.
///   Those are only ever possible (see ``Match/folderName``);
/// - no app with that identifier, or one it belongs to, is installed —
///   checked against the app folders and against Launch Services, which also
///   knows apps on other disks;
/// - it is not Apple's;
/// - nothing has written to it for a while, because something that is still
///   writing is still in use.
///
/// When another app by the same maker is installed, the folder may be shared
/// between them, so it is only ever *possibly* a leftover: shown, never
/// switched on in bulk.
public enum Leftovers {

    public enum Confidence: String, Sendable {
        /// Nothing by this maker is installed.
        case likely
        /// Another app by the same maker is installed and might use it.
        case possible
    }

    /// What tied the folders to an app.
    public enum Match: String, Sendable {
        /// Their name is the app's bundle identifier.
        case bundleID
        /// A folder in `~/Library/Application Support` named like an app
        /// (`Superhuman`), holding a Chromium profile, with no installed app
        /// of that name. A name is weaker than an identifier, so these are
        /// only ever possible.
        case folderName
        /// A launch agent whose program is gone (see ``LaunchItems``).
        case launchAgent
    }

    /// One place leftovers are looked for.
    public struct Root: Sendable {
        public var path: String
        /// What the entries' names are, so the bundle identifier can be read
        /// out of them.
        public var naming: Naming
        /// Sandbox containers belong to other apps, and since macOS 14 reading
        /// inside one without Full Disk Access asks the user, once per app.
        /// A scan must not set off a run of prompts, so these are skipped
        /// without it.
        public var needsFullDiskAccess: Bool

        public init(path: String, naming: Naming, needsFullDiskAccess: Bool) {
            self.path = path
            self.naming = naming
            self.needsFullDiskAccess = needsFullDiskAccess
        }
    }

    public enum Naming: Sendable {
        /// The entry is named after the bundle identifier, possibly with a
        /// file extension (`com.vendor.app.binarycookies`).
        case bundleID
        /// An app group: `group.com.vendor.shared` or `TEAMID.com.vendor.shared`.
        /// Groups are shared across a maker's apps, so they only count when
        /// nothing by that maker is installed.
        case appGroup
    }

    /// Where uninstalled apps leave the most behind.
    ///
    /// `~/Library/Caches`, `Logs` and `Saved Application State` are not here:
    /// catalog targets already clean them whole, leftovers included.
    /// `Preferences` is not here either: a plist is a few kilobytes, and
    /// deleting one frees nothing worth the risk.
    public static let roots: [Root] = [
        Root(path: "~/Library/Application Support", naming: .bundleID, needsFullDiskAccess: false),
        Root(path: "~/Library/Containers", naming: .bundleID, needsFullDiskAccess: true),
        Root(path: "~/Library/Group Containers", naming: .appGroup, needsFullDiskAccess: true),
        Root(path: "~/Library/HTTPStorages", naming: .bundleID, needsFullDiskAccess: false),
        Root(path: "~/Library/WebKit", naming: .bundleID, needsFullDiskAccess: false),
    ]

    /// Catalog keys of leftovers start with this, so a key alone says which
    /// kind of thing it names.
    public static let keyPrefix = "leftover."

    /// Something written within this long ago is still in use by something.
    public static let quietPeriod: TimeInterval = 14 * 24 * 60 * 60

    // MARK: - Names

    /// The bundle identifier an entry is named after, or nil when its name is
    /// not one.
    ///
    /// Deliberately strict: three or more components, the first a short
    /// lowercase domain, the rest plain identifier characters. `node.js` and
    /// `Google` are not bundle identifiers, and treating a near miss as one is
    /// how a folder somebody still needs gets called a leftover.
    public static func bundleID(fromEntry name: String, naming: Naming) -> String? {
        var candidate = name
        for suffix in [".binarycookies", ".savedState", ".plist"] where candidate.hasSuffix(suffix) {
            candidate = String(candidate.dropLast(suffix.count))
        }
        if naming == .appGroup {
            // `TEAMID.group.com.vendor.x`, `TEAMID.groups.com.vendor.x`,
            // `group.com.vendor.x`, `TEAMID.com.vendor.x`: a team prefix, a
            // group prefix, or both, in that order. Everything else in Group
            // Containers is left alone.
            var stripped = false
            let first = candidate.split(separator: ".", maxSplits: 1).map(String.init)
            if first.count == 2, isTeamID(first[0]) {
                candidate = first[1]
                stripped = true
            }
            for prefix in ["group.", "groups."] where candidate.hasPrefix(prefix) {
                candidate = String(candidate.dropFirst(prefix.count))
                stripped = true
            }
            guard stripped else { return nil }
        }
        return isBundleID(candidate) ? candidate : nil
    }

    static func isBundleID(_ name: String) -> Bool {
        let components = name.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count >= 3 else { return false }
        let domain = components[0]
        guard (2...6).contains(domain.count),
              domain.allSatisfy({ $0.isASCII && $0.isLowercase && $0.isLetter }) else { return false }
        return components.allSatisfy { component in
            !component.isEmpty && component.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        }
    }

    static func isTeamID(_ text: String) -> Bool {
        text.count == 10 && text.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
    }

    /// `com.vendor` of `com.vendor.app`.
    static func vendor(of bundleID: String) -> String {
        bundleID.split(separator: ".").prefix(2).joined(separator: ".")
    }

    /// Command-line tools also name their folders like apps
    /// (`com.vercel.cli` holds the Vercel CLI's login), and there is no app
    /// to look up for them. These are the command names an identifier could
    /// stand for: every component after the domain, less words that name a
    /// kind of thing rather than a thing.
    static func commandNames(for bundleID: String) -> [String] {
        let generic: Set<String> = ["app", "apps", "mac", "macos", "osx", "desktop", "client", "cli", "helper", "agent", "launcher"]
        return bundleID.lowercased().split(separator: ".").dropFirst()
            .map(String.init)
            .filter { $0.count >= 3 && !generic.contains($0) }
    }

    /// An identifier that says it is a command-line tool's. No app registry
    /// can say whether it is still installed, so it is never more than
    /// possibly a leftover.
    static func namesCommandLineTool(_ bundleID: String) -> Bool {
        let last = bundleID.lowercased().split(separator: ".").last ?? ""
        return last == "cli" || last.hasSuffix("-cli")
    }

    /// Identifiers Apple owns without `com.apple.` in them. Shortcuts keeps
    /// its library under the name of Workflow, the app Apple bought.
    static let appleOwnedPrefixes = ["com.apple.", "is.workflow."]

    /// Anything of Apple's, wherever the prefix sits in the name: a group
    /// container can carry it after one of its own.
    static func isApple(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return appleOwnedPrefixes.contains { id.hasPrefix($0) || id.contains("." + $0) }
    }

    /// `com.figma.Desktop` → "Figma Desktop". There is no record of the app's
    /// real name once it is gone, so this is the best a title can be; the
    /// identifier itself is always shown beside it.
    public static func displayName(for bundleID: String) -> String {
        bundleID.split(separator: ".").dropFirst()
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    // MARK: - Listing

    /// Below this a leftover is listed only when asked for: a container a
    /// removed app left with a few kilobytes in it is real, and not worth
    /// the read. The same figure as the app's other lists.
    public static let listingThreshold: Int64 = 10_000_000

    /// Big enough to list by default, or not about space at all: a launch
    /// agent is a kilobyte and is listed for what it keeps trying to run.
    /// The app and the CLI both ask this, so they hide the same ones.
    public static func isWorthListing(_ finding: Finding, threshold: Int64 = listingThreshold) -> Bool {
        if case .leftover(_, _, _, .launchAgent) = finding.target.origin { return true }
        return finding.total.reclaimable >= threshold
    }

    // MARK: - The running system

    /// Leftovers on this Mac, as catalog targets. Measuring them is
    /// ``TargetSurvey``'s job, like any other target.
    public static func currentTargets() -> [Target] {
        currentScan().leftovers.map(\.target)
    }

    /// This Mac's leftovers, with the places that could not be looked in.
    public static func currentScan() -> LeftoverScan {
        LeftoverScanner(
            registry: SystemAppRegistry(),
            roots: roots,
            hasFullDiskAccess: FullDiskAccess.isProbablyGranted,
            excludingPaths: CatalogAccess.permittedPaths(in: Catalog.targets),
            namedRoot: ProtectedPaths.expand(namedRoot)
        )
        .scan()
    }

    /// The one exception to the floor's `~/Library/Application Support`: a
    /// folder directly inside it, named after a bundle identifier that is not
    /// Apple's, not installed, and quiet. Decided again from the disk at every
    /// call, so an app reinstalled between review and removal blocks it.
    public static func isRemovableInProtectedFolder(_ path: String, registry: AppRegistry = SystemAppRegistry(), now: Date = .now) -> Bool {
        let standardized = (path as NSString).standardizingPath
        let parent = (standardized as NSString).deletingLastPathComponent
        guard parent == ProtectedPaths.expand(namedRoot) else { return false }
        let name = (standardized as NSString).lastPathComponent
        if let id = bundleID(fromEntry: name, naming: .bundleID), name == id {
            guard !isApple(id), !registry.isInstalled(id), !namesCommandLineTool(id) else { return false }
        } else {
            guard isAppNamedFolder(standardized), !registry.hasApp(named: name) else { return false }
        }
        guard let modified = LeftoverScanner.lastModified(standardized),
              now.timeIntervalSince(modified) >= quietPeriod else { return false }
        return true
    }

    // MARK: - Folders named after an app

    /// Where apps name their folder after themselves rather than their
    /// identifier.
    static let namedRoot = "~/Library/Application Support"

    /// A folder that can be matched by name: a real folder (not a link), not
    /// hidden, not Apple's, not named like a bundle identifier (those are
    /// matched exactly), holding Chromium's `Preferences` file directly.
    ///
    /// The profile is what makes a name enough to go on. Electron apps
    /// (Slack, Notion, Superhuman) keep one at the top of a folder named
    /// after themselves, and nothing else lays a folder out that way. A
    /// folder without one could be anything, a library or a tool's data,
    /// and is not guessed at.
    static func isAppNamedFolder(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard AppCaches.isAppFolderName(name), bundleID(fromEntry: name, naming: .bundleID) == nil else { return false }
        return AppCaches.isRealDirectory(path) && AppCaches.isRegularFile(path + "/Preferences")
    }

    /// `Docker Desktop` → `dockerdesktop`: case, spaces and punctuation are
    /// where an app's name and its folder's name differ most.
    static func normalizedName(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// True when a folder called `folder` could belong to an app whose names
    /// are `installed` (already normalized). A prefix either way counts, so
    /// `Docker Desktop` is Docker's and `obs-studio` is OBS's: a miss here
    /// leaves a leftover unlisted, which is the safe way to be wrong.
    static func nameMatches(_ folder: String, anyOf installed: Set<String>) -> Bool {
        let name = normalizedName(folder)
        guard !name.isEmpty else { return true }
        if installed.contains(name) { return true }
        return installed.contains { app in
            app.count >= 3 && (name.hasPrefix(app) || (name.count >= 3 && app.hasPrefix(name)))
        }
    }
}

/// One app's leftovers, in every place it left them.
public struct Leftover: Sendable {
    /// The bundle identifier, or for a match by name, the folder's name.
    public var bundleID: String
    public var confidence: Leftovers.Confidence
    public var paths: [String]
    public var lastModified: Date
    public var match: Leftovers.Match = .bundleID

    public init(bundleID: String, confidence: Leftovers.Confidence, paths: [String], lastModified: Date, match: Leftovers.Match = .bundleID) {
        self.bundleID = bundleID
        self.confidence = confidence
        self.paths = paths
        self.lastModified = lastModified
        self.match = match
    }

    /// A folder name can hold spaces and capitals, so its key uses a slug.
    /// A slug has no dots and an identifier always has two, so the two kinds
    /// of key cannot meet.
    public var key: String {
        Leftovers.keyPrefix + (match == .bundleID ? bundleID : AppCaches.slug(bundleID))
    }

    public var target: Target {
        var consequence = "Settings and data this app kept are gone. If you install it again, it starts as new."
        switch (match, confidence) {
        case (.folderName, _):
            consequence = "Sign-in, settings and data this app kept are gone. If you install it again, it starts as new. Only the folder's name ties it to the app, so check it is not another app's first."
        case (.bundleID, .possible):
            consequence += " Another app by the same maker is installed and may share this."
        case (.bundleID, .likely), (.launchAgent, _):
            break
        }
        let title = match == .bundleID ? Leftovers.displayName(for: bundleID) : AppCaches.displayName(bundleID)
        let producer = match == .bundleID
            ? "Left by \(bundleID), which is no longer installed"
            : "Left by \(bundleID), which is no longer installed"
        return Target(
            key: key,
            title: title,
            producer: producer,
            paths: paths,
            tier: .userDecision,
            refill: .staysGone,
            regeneration: .manual("Not by itself. Reinstalling the app starts it from scratch."),
            consequence: consequence,
            preservesContainer: false,
            origin: .leftover(bundleID: bundleID, confidence: confidence, lastModified: lastModified, match: match)
        )
    }
}

public struct LeftoverScan: Sendable {
    public var leftovers: [Leftover]
    /// Roots not looked in, because reading them needs Full Disk Access.
    public var skippedRoots: [String]
}

/// Finds leftovers. Everything it depends on is passed in, so tests can run
/// it against a scratch folder and an invented set of installed apps.
public struct LeftoverScanner: Sendable {
    let registry: AppRegistry
    let roots: [Leftovers.Root]
    let hasFullDiskAccess: Bool
    /// Paths catalog targets already own. Anything equal to, inside, or
    /// around one is theirs, not a leftover.
    let excludingPaths: Set<String>
    /// Where folders named after an app, rather than its identifier, are
    /// looked for. `nil` leaves them out.
    let namedRoot: String?
    let now: Date

    public init(
        registry: AppRegistry,
        roots: [Leftovers.Root],
        hasFullDiskAccess: Bool,
        excludingPaths: Set<String> = [],
        namedRoot: String? = nil,
        now: Date = .now
    ) {
        self.registry = registry
        self.roots = roots
        self.hasFullDiskAccess = hasFullDiskAccess
        self.excludingPaths = excludingPaths
        self.namedRoot = namedRoot
        self.now = now
    }

    public func scan() -> LeftoverScan {
        var byID: [String: Leftover] = [:]
        var skipped: [String] = []

        for root in roots {
            let directory = ProtectedPaths.expand(root.path)
            if root.needsFullDiskAccess && !hasFullDiskAccess {
                skipped.append(directory)
                continue
            }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { continue }

            for name in names.sorted() where !name.hasPrefix(".") {
                guard let id = Leftovers.bundleID(fromEntry: name, naming: root.naming) else { continue }
                guard !Leftovers.isApple(id), !registry.isInstalled(id) else { continue }

                let vendorInstalled = registry.installedVendors.contains(Leftovers.vendor(of: id.lowercased()))
                    || Leftovers.namesCommandLineTool(id)
                // A group belongs to the maker, not one app: any app of theirs
                // may be reading it.
                if root.naming == .appGroup && vendorInstalled { continue }

                let path = directory + "/" + name
                guard !overlapsCatalog(path) else { continue }
                var info = stat()
                guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) != S_IFLNK else { continue }
                guard let modified = Self.lastModified(path),
                      now.timeIntervalSince(modified) >= Leftovers.quietPeriod else { continue }

                // An app group's name is chosen freely and need not match any
                // app's identifier (Shortcuts' is `group.is.workflow.*`), so a
                // group is never more than possible: it is shown, never
                // swept up in bulk.
                let confidence: Leftovers.Confidence =
                    vendorInstalled || root.naming == .appGroup ? .possible : .likely
                if var existing = byID[id] {
                    existing.paths.append(path)
                    existing.lastModified = max(existing.lastModified, modified)
                    if confidence == .possible { existing.confidence = .possible }
                    byID[id] = existing
                } else {
                    byID[id] = Leftover(bundleID: id, confidence: confidence, paths: [path], lastModified: modified)
                }
            }
        }

        let leftovers = (byID.values.sorted { $0.bundleID < $1.bundleID }) + namedLeftovers()
        return LeftoverScan(leftovers: leftovers, skippedRoots: skipped)
    }

    /// Folders in ``namedRoot`` named after an app that is gone. Always
    /// possible: a name is a weaker tie than an identifier.
    func namedLeftovers() -> [Leftover] {
        guard let namedRoot,
              let names = try? FileManager.default.contentsOfDirectory(atPath: namedRoot) else { return [] }
        var found: [Leftover] = []
        for name in names.sorted() {
            let path = namedRoot + "/" + name
            guard Leftovers.isAppNamedFolder(path), !registry.hasApp(named: name), !overlapsCatalog(path) else { continue }
            guard let modified = Self.lastModified(path),
                  now.timeIntervalSince(modified) >= Leftovers.quietPeriod else { continue }
            found.append(Leftover(bundleID: name, confidence: .possible, paths: [path], lastModified: modified, match: .folderName))
        }
        return found
    }

    private func overlapsCatalog(_ path: String) -> Bool {
        excludingPaths.contains { owned in
            owned == path || owned.hasPrefix(path + "/") || path.hasPrefix(owned + "/")
        }
    }

    /// The newest modification time of an entry and of what is directly in
    /// it. One level is enough to see an app that still writes its files,
    /// without walking a container that may hold gigabytes.
    static func lastModified(_ path: String) -> Date? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        var newest = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
        if (info.st_mode & S_IFMT) == S_IFDIR,
           let children = try? FileManager.default.contentsOfDirectory(atPath: path) {
            for child in children {
                var childInfo = stat()
                if lstat(path + "/" + child, &childInfo) == 0 {
                    newest = max(newest, Date(timeIntervalSince1970: TimeInterval(childInfo.st_mtimespec.tv_sec)))
                }
            }
        }
        return newest
    }
}

// MARK: - Installed apps

/// Which apps are installed. A protocol so tests can say.
public protocol AppRegistry: Sendable {
    /// True when `bundleID` is an installed app, part of one (an extension or
    /// helper named under it), or the stem of one.
    func isInstalled(_ bundleID: String) -> Bool
    /// `com.vendor` for every installed app.
    var installedVendors: Set<String> { get }
    /// True when an installed app, or a command, could go by `name`: the
    /// name of a folder an app made for itself.
    func hasApp(named name: String) -> Bool
}

extension AppRegistry {
    /// The relation shared by every registry: a helper or extension is
    /// named under its app (`com.vendor.app.helper`), and some apps keep data
    /// under their own stem (`com.vendor` for `com.vendor.app`).
    static func related(_ bundleID: String, toAnyOf installed: Set<String>) -> Bool {
        let id = bundleID.lowercased()
        return installed.contains { app in
            id == app || id.hasPrefix(app + ".") || app.hasPrefix(id + ".")
        }
    }
}

/// A fixed set of installed apps, for tests.
public struct FixedAppRegistry: AppRegistry {
    let ids: Set<String>
    let commands: Set<String>
    let names: Set<String>

    public init(_ ids: [String], commands: [String] = [], names: [String] = []) {
        self.ids = Set(ids.map { $0.lowercased() })
        self.commands = Set(commands)
        self.names = SystemAppRegistry.names(of: names, ids: ids)
    }

    public func hasApp(named name: String) -> Bool {
        Leftovers.nameMatches(name, anyOf: names)
            || commands.contains(name.lowercased())
    }

    public func isInstalled(_ bundleID: String) -> Bool {
        Self.related(bundleID, toAnyOf: ids)
            || Leftovers.commandNames(for: bundleID).contains(where: commands.contains)
    }

    public var installedVendors: Set<String> {
        Set(ids.map { Leftovers.vendor(of: $0) })
    }
}

/// The apps on this Mac: every app bundle in the usual folders, and whatever
/// Launch Services knows about by identifier — which includes apps on other
/// disks and apps run from a build folder.
public struct SystemAppRegistry: AppRegistry {
    private let ids: Set<String>
    /// Normalized names of every app found: file name, `CFBundleName`,
    /// `CFBundleDisplayName`, executable, and the words of its identifier.
    private let names: Set<String>
    private let binDirectories: [String]

    public init() {
        let found = Self.scanApplicationFolders()
        ids = found.ids
        names = Self.names(of: found.names, ids: Array(found.ids))
        binDirectories = Self.commandDirectories()
    }

    public func hasApp(named name: String) -> Bool {
        if Leftovers.nameMatches(name, anyOf: names) { return true }
        let command = name.lowercased()
        return binDirectories.contains { FileManager.default.isExecutableFile(atPath: $0 + "/" + command) }
    }

    /// Every name an app could give its folder, normalized. An Electron
    /// app's identifier often carries its old name (`com.electron.realtimeboard`
    /// is Miro), so the words of each identifier count as names too.
    static func names(of names: [String], ids: [String]) -> Set<String> {
        var all = Set(names.map(Leftovers.normalizedName))
        for id in ids {
            for word in Leftovers.commandNames(for: id) { all.insert(Leftovers.normalizedName(word)) }
        }
        all.remove("")
        return all
    }

    public func isInstalled(_ bundleID: String) -> Bool {
        if Self.related(bundleID, toAnyOf: ids) { return true }
        for name in Leftovers.commandNames(for: bundleID) {
            if binDirectories.contains(where: { FileManager.default.isExecutableFile(atPath: $0 + "/" + name) }) {
                return true
            }
        }
        if let urls = LSCopyApplicationURLsForBundleIdentifier(bundleID as CFString, nil)?.takeRetainedValue() as? [URL],
           !urls.isEmpty {
            return true
        }
        return false
    }

    public var installedVendors: Set<String> {
        Set(ids.map { Leftovers.vendor(of: $0) })
    }

    /// Where command-line tools live. An app started from the Dock gets a
    /// short PATH, so the usual install locations are added to it.
    static func commandDirectories() -> [String] {
        var directories = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init)
        directories += [
            "/opt/homebrew/bin", "/usr/local/bin",
            "~/.local/bin", "~/.bun/bin", "~/.cargo/bin", "~/.deno/bin",
            "~/.npm-global/bin", "~/.volta/bin", "~/Library/pnpm", "~/go/bin",
        ].map(ProtectedPaths.expand)
        // macOS's own commands are not what a third-party folder is named
        // after: /usr/sbin/chat would otherwise vouch for com.openai.chat.
        let system = ["/bin", "/sbin", "/usr/bin", "/usr/sbin", "/usr/libexec"]
        var seen: Set<String> = []
        return directories.filter { directory in
            !system.contains(directory) && !directory.hasPrefix("/System/")
                && !directory.hasPrefix("/Library/Apple/") && seen.insert(directory).inserted
        }
    }

    static let folders = [
        "/Applications",
        "~/Applications",
        "/System/Applications",
        "/Library/Application Support",
    ]

    /// Bundle identifiers of every `.app` up to three folders deep, and of the
    /// apps, extensions and helpers inside each one.
    static func scanApplicationFolders() -> (ids: Set<String>, names: [String]) {
        var found = Found()
        for folder in folders {
            collect(in: ProtectedPaths.expand(folder), depth: 0, into: &found)
        }
        return (found.ids, found.names)
    }

    private struct Found {
        var ids: Set<String> = []
        var names: [String] = []
    }

    private static func collect(in directory: String, depth: Int, into found: inout Found) {
        guard depth <= 3, let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return }
        for name in names where !name.hasPrefix(".") {
            let path = directory + "/" + name
            if name.hasSuffix(".app") || name.hasSuffix(".appex") {
                let bundle = Bundle(path: path)
                if let id = bundle?.bundleIdentifier { found.ids.insert(id.lowercased()) }
                found.names.append((name as NSString).deletingPathExtension)
                for key in ["CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"] {
                    if let value = bundle?.object(forInfoDictionaryKey: key) as? String { found.names.append(value) }
                }
                // Helpers and extensions often carry identifiers of their own.
                for inner in ["Contents/Library/LoginItems", "Contents/PlugIns", "Contents/Helpers", "Contents/Library/Helpers"] {
                    collect(in: path + "/" + inner, depth: 3, into: &found)
                }
                continue
            }
            var info = stat()
            if lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR {
                collect(in: path, depth: depth + 1, into: &found)
            }
        }
    }
}

/// Whether this process has Full Disk Access, judged by the one place that
/// always exists and always needs it.
public enum FullDiskAccess {
    public static var isProbablyGranted: Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/.Trash")) != nil
    }
}
