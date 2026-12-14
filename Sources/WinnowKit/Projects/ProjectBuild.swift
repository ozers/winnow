import Foundation

/// One build folder in one project, measured.
public struct ProjectBuild: Sendable, Identifiable {
    public var id: String { path }

    /// The build folder.
    public var path: String
    public var kind: BuildKind
    /// The folder it belongs to.
    public var project: String
    /// What goes, and what each part holds: the folder, or everything in it
    /// that does not lead to a release build.
    public var parts: [(path: String, total: ByteTotal)]
    /// Release builds inside, which stay.
    public var kept: [String]
    public var gaps: [Gap]
    /// The newest sign of work on the project: a build, a commit, a checkout.
    public var lastUsed: Date?
    /// The program at work in the project now, if any.
    public var usedBy: String?
    /// Why bringing it back may not give the same thing, when it may not.
    public var caveat: String?
    /// The disk it is on, as Finder names it, and whether that is the one the
    /// home folder is on.
    public var disk: String
    public var isOnHomeDisk: Bool

    public init(
        path: String, kind: BuildKind, parts: [(path: String, total: ByteTotal)], kept: [String] = [], gaps: [Gap] = [],
        lastUsed: Date?, usedBy: String? = nil, caveat: String? = nil, disk: String, isOnHomeDisk: Bool
    ) {
        self.path = path
        self.kind = kind
        self.project = (path as NSString).deletingLastPathComponent
        self.parts = parts
        self.kept = kept
        self.gaps = gaps
        self.lastUsed = lastUsed
        self.usedBy = usedBy
        self.caveat = caveat
        self.disk = disk
        self.isOnHomeDisk = isOnHomeDisk
    }

    /// What would go, all parts together.
    public var total: ByteTotal { parts.reduce(into: ByteTotal()) { $0 += $1.total } }

    /// Untouched for this long, a build is worth less than its space.
    public static let idleAfter: TimeInterval = 14 * 86_400

    /// Whether it is offered without being picked: nobody is using it, nobody
    /// has for a while, and it comes back as it was.
    public func isIdle(after age: TimeInterval = idleAfter, now: Date = .now) -> Bool {
        guard usedBy == nil, caveat == nil, let lastUsed else { return false }
        return now.timeIntervalSince(lastUsed) >= age
    }

    /// As a target, so it is planned, approved and removed by the same engine
    /// as everything else.
    var target: Target {
        Target(
            key: "project:" + path,
            title: kind.title,
            producer: (project as NSString).lastPathComponent,
            paths: parts.map(\.path),
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .command(kind.restore),
            consequence: "The next build of this project starts from nothing.",
            preservesContainer: false
        )
    }
}

/// Finds build folders under the folders that hold projects.
public struct ProjectScanner: Sendable {

    public struct Report: Sendable {
        /// Largest first.
        public var builds: [ProjectBuild]
        /// Looked like build folders and are not offered, with the reason.
        public var setAside: [(path: String, reason: String)]
        /// Folders asked for and not there: a disk that is not connected.
        public var missing: [String]

        public init(builds: [ProjectBuild], setAside: [(path: String, reason: String)] = [], missing: [String] = []) {
            self.builds = builds
            self.setAside = setAside
            self.missing = missing
        }
    }

    private let git: GitProbe
    private let running: RunningPrograms
    private let homeDevice: Int32?

    public init() {
        self.init(git: GitProbe(), running: .now(), homeDevice: Removal.identity(of: NSHomeDirectory())?.device)
    }

    init(git: GitProbe, running: RunningPrograms, homeDevice: Int32?) {
        self.git = git
        self.running = running
        self.homeDevice = homeDevice
    }

    // MARK: - Scanning

    public func scan(_ folders: [String], progress: (@Sendable (String) -> Void)? = nil) -> Report {
        var report = Report(builds: [], setAside: [], missing: [])
        var found: [(path: String, kind: BuildKind)] = []
        var seen: Set<String> = []
        for folder in folders {
            guard AppCaches.isRealDirectory(folder) else {
                report.missing.append(folder)
                continue
            }
            walk(folder, depth: 0) { path, kind in
                if seen.insert(path).inserted { found.append((path, kind)) }
            }
        }

        for (path, kind) in found {
            progress?((path as NSString).deletingLastPathComponent)
            switch examine(path, kind: kind) {
            case .success(let build):
                if build.total.reclaimable > 0 { report.builds.append(build) }
            case .failure(let reason):
                report.setAside.append((path, reason.text))
            }
        }
        report.builds.sort { $0.total.reclaimable > $1.total.reclaimable }
        return report
    }

    /// Never looked into: not projects, or someone else's.
    private static let notEntered: Set<String> = ["node_modules", "Library", "Applications", "Pods", "DerivedData"]
    private static let packages: Set<String> = [
        "app", "xcarchive", "framework", "xcframework", "bundle", "photoslibrary", "xcodeproj", "xcworkspace", "xcassets",
    ]
    /// Hidden folders where checkouts live.
    private static let hiddenHomes: Set<String> = [".worktrees", ".claude", ".codex", ".cursor", "worktrees"]
    private static let maximumDepth = 10

    private func walk(_ folder: String, depth: Int, found: (String, BuildKind) -> Void) {
        guard depth < Self.maximumDepth, let entries = DirectoryListing.read(folder) else { return }
        let names = Set(entries.map(\.name))
        for entry in entries where entry.isDirectory {
            let path = folder + "/" + entry.name
            if let kind = BuildKind.of(path, siblings: names) {
                found(path, kind)
                continue
            }
            guard !Self.notEntered.contains(entry.name),
                  !Self.packages.contains((entry.name as NSString).pathExtension.lowercased()),
                  !entry.name.hasPrefix(".") || Self.hiddenHomes.contains(entry.name) else { continue }
            walk(path, depth: depth + 1, found: found)
        }
    }

    // MARK: - One folder

    struct Refusal: Error { var text: String }

    /// Everything that decides whether a build folder may be offered, asked
    /// of the disk as it is now. Used for the list, and again at the moment
    /// of removal.
    ///
    /// - Parameter measuring: whether to add up sizes as well. The removal
    ///   itself only needs to know what may go.
    func examine(_ path: String, kind: BuildKind, measuring: Bool = true) -> Result<ProjectBuild, Refusal> {
        guard !ProtectedPaths.isDeletionBlocked(path) else {
            return .failure(Refusal(text: "in a folder Winnow never deletes from"))
        }
        guard let identity = Removal.identity(of: path), identity.isDirectory, !identity.isSymlink else {
            return .failure(Refusal(text: "no longer there"))
        }
        let project = (path as NSString).deletingLastPathComponent
        guard let siblings = DirectoryListing.read(project),
              BuildKind.of(path, siblings: Set(siblings.map(\.name)))?.id == kind.id else {
            return .failure(Refusal(text: "nothing beside it says it is build output any more"))
        }
        // Whatever the name says, a file someone committed is not output.
        switch git.tracksAnything(in: path) {
        case .yes: return .failure(Refusal(text: "has files committed to git"))
        case .unknown: return .failure(Refusal(text: "git could not say whether files in it are committed"))
        case .no, .noRepository: break
        }

        var removable = [path]
        var kept: [String] = []
        if kind.mayHoldReleases {
            guard let split = ReleaseProducts.split(path) else {
                return .failure(Refusal(text: "part of it could not be read"))
            }
            removable = split.removable
            kept = split.kept
        }

        var gaps: [Gap] = []
        let scanner = DiskScanner()
        let parts = removable.map { part -> (path: String, total: ByteTotal) in
            guard measuring else { return (part, ByteTotal()) }
            let result = scanner.scan(root: part, options: .init(retainDepth: 0))
            gaps += result.gaps
            return (part, result.total)
        }

        let volume = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeNameKey]).volumeName
        return .success(ProjectBuild(
            path: path,
            kind: kind,
            parts: parts,
            kept: kept,
            gaps: gaps,
            lastUsed: lastUsed(path, project: project),
            usedBy: running.user(of: project),
            caveat: caveat(for: kind, in: project),
            disk: volume ?? "this disk",
            isOnHomeDisk: homeDevice == nil || identity.device == homeDevice
        ))
    }

    /// A build writes near the top of its folder; a commit or a checkout
    /// writes git's log. Git's index is left out: any tool that asks for a
    /// status rewrites it.
    private func lastUsed(_ path: String, project: String) -> Date? {
        var candidates = [path, project]
        for entry in DirectoryListing.read(path) ?? [] {
            candidates.append(path + "/" + entry.name)
        }
        if let folder = git.gitFolder(for: project) {
            candidates += ["HEAD", "logs/HEAD"].map { folder + "/" + $0 }
        }
        return candidates.compactMap { candidate in
            var info = stat()
            guard lstat(candidate, &info) == 0 else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
        }.max()
    }

    /// Packages come back as they were only when a lockfile says which.
    private func caveat(for kind: BuildKind, in project: String) -> String? {
        let locks: [String]
        switch kind.id {
        case "node.modules": locks = ["package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml", "bun.lock", "bun.lockb"]
        case "cocoapods.pods": locks = ["Podfile.lock"]
        default: return nil
        }
        // A workspace keeps one lockfile at its root.
        var folder = project
        let stop = git.repository(containing: project) ?? project
        while true {
            if locks.contains(where: { AppCaches.exists(folder + "/" + $0) }) { return nil }
            guard folder != stop, folder.count > 1 else { break }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return "No lockfile: installing again may bring other versions"
    }

    // MARK: - Removing

    /// One build folder as it is now: measured again, or why it may no longer
    /// be offered.
    public func current(_ build: ProjectBuild) -> (build: ProjectBuild?, reason: String?) {
        switch examine(build.path, kind: build.kind) {
        case .success(let now): return (now, nil)
        case .failure(let refusal): return (nil, refusal.text)
        }
    }

    /// A plan for exactly these folders, deleted at once. Build output is
    /// made again by a command, and on an external disk the Trash would keep
    /// its space: that disk has a Trash of its own.
    ///
    /// Made from what was measured, so the sizes shown are the sizes planned.
    public static func plan(for builds: [ProjectBuild]) -> DeletionPlan {
        let findings = builds.map { Finding(target: $0.target, located: $0.parts, gaps: $0.gaps) }
        return DeletionPlan.build(from: findings, selecting: .keys(Set(findings.map(\.target.key))), mode: .permanent)
    }

    /// Carries out a plan made by ``plan(for:)``.
    ///
    /// Every folder is examined again first, and the engine is allowed only
    /// what passes now: one that a build has started in, or where a release
    /// has appeared, since it was listed is refused.
    public func remove(_ builds: [ProjectBuild], plan: DeletionPlan, approving digest: String, dryRun: Bool = true) throws -> DeletionReport {
        let allowed = builds.compactMap { build -> Target? in
            guard case .success(let now) = examine(build.path, kind: build.kind, measuring: false), now.usedBy == nil || build.usedBy != nil else { return nil }
            return now.target
        }
        return try DeletionEngine(catalog: allowed).execute(
            plan: plan,
            approving: digest,
            dryRun: dryRun,
            volumePath: builds.first?.path ?? "/"
        )
    }
}

/// The few questions asked of git. It is run rather than imitated: only git
/// knows its own index.
struct GitProbe: Sendable {
    enum Answer: Equatable { case yes, no, noRepository, unknown }

    private let executable: String?
    private let runner: any CommandRunner

    init(runner: any CommandRunner = SystemCommandRunner(), executable: String? = GitProbe.installed) {
        self.runner = runner
        self.executable = executable
    }

    /// A real git. `/usr/bin/git` is a stand-in that, on a Mac without the
    /// developer tools, answers by asking to install them.
    static let installed: String? = [
        "/Library/Developer/CommandLineTools/usr/bin/git",
        "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
        "/opt/homebrew/bin/git",
        "/usr/local/bin/git",
    ].first { FileManager.default.isExecutableFile(atPath: $0) }

    /// The checkout `folder` is in: the nearest folder above with a `.git`.
    func repository(containing folder: String) -> String? {
        var current = folder
        while current.count > 1 {
            if AppCaches.exists(current + "/.git") { return current }
            current = (current as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// Where a checkout keeps its records. A linked worktree has a file
    /// naming the place instead of a folder.
    func gitFolder(for folder: String) -> String? {
        guard let root = repository(containing: folder) else { return nil }
        let dot = root + "/.git"
        if AppCaches.isRealDirectory(dot) { return dot }
        guard let text = try? String(contentsOfFile: dot, encoding: .utf8), text.hasPrefix("gitdir:") else { return nil }
        let path = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.hasPrefix("/") ? path : root + "/" + path
    }

    func tracksAnything(in path: String) -> Answer {
        let parent = (path as NSString).deletingLastPathComponent
        guard repository(containing: parent) != nil else { return .noRepository }
        guard let executable else { return .unknown }
        // A repository can name a program for git to run when it lists files;
        // looking through someone's projects must not start one.
        let outcome = runner.run(
            executable,
            ["--no-optional-locks", "-c", "core.fsmonitor=false", "-C", parent, "ls-files", "-z", "--", ":(literal)" + (path as NSString).lastPathComponent],
            timeout: 20
        )
        guard case .finished(let status, let output) = outcome, status == 0 else { return .unknown }
        return output.isEmpty ? .no : .yes
    }
}
