import Foundation

/// Caches that apps found on this Mac keep for themselves, beyond the ones the
/// catalog names by hand.
///
/// Two kinds:
///
/// - **Chromium caches.** Electron apps (Slack, Notion, Linear, VS Code,
///   Discord, the Claude app) and anything else built on Chromium keep their
///   HTTP, script and GPU caches in `~/Library/Application Support/<App>`,
///   next to the sign-in, settings and offline data that must not go. That
///   folder is on the floor, so a cache in it is let through only when it is
///   unmistakably Chromium's: the profile folder holds Chromium's
///   `Preferences` file, and the cache folder has Chromium's own layout
///   inside. Nothing is matched by name alone. What Chromium stores for a
///   web app's own use (`IndexedDB`, `Local Storage`, a service worker's
///   `CacheStorage`) is never included: that is what the app saved, not what
///   it can fetch again.
/// - **Sandboxed apps' caches.** An app from the App Store keeps its
///   `Library/Caches` inside its container. Reading another app's container
///   needs Full Disk Access, and without it macOS asks the user about every
///   one, so these are looked for only once access is granted.
public enum AppCaches {

    public static let keyPrefix = "appcache."
    public static let sandboxKey = "sandbox.caches"

    /// The cache folders Chromium makes that are worth clearing, with what
    /// must be inside one for it to count.
    ///
    /// The shader caches (`DawnGraphiteCache`, `DawnWebGPUCache`,
    /// `GrShaderCache`) are left out: each is a fixed 561 KB of preallocated
    /// files that Chromium writes back at launch, so clearing one frees
    /// nothing that stays freed.
    static let chromiumFolders: [(name: String, marker: String)] = [
        ("Cache", "Cache_Data"),
        ("Code Cache", "js"),
        ("GPUCache", "data_0"),
    ]

    /// Where Electron keeps a second Chromium profile per `<webview>` session.
    static let partitions = "Partitions"

    static let supportRoot = "~/Library/Application Support"
    static let containersRoot = "~/Library/Containers"

    // MARK: - This Mac

    /// This Mac's app caches as targets. Paths another target already owns
    /// are left to it; so is everything inside a folder that a target removes
    /// whole, such as a removed app's leftovers.
    public static func currentTargets(
        excludingPaths owned: Set<String> = [],
        excludingTrees removedWhole: Set<String> = []
    ) -> [Target] {
        var scanner = AppCacheScanner(
            supportRoot: ProtectedPaths.expand(supportRoot),
            containersRoot: FullDiskAccess.isProbablyGranted ? ProtectedPaths.expand(containersRoot) : nil
        )
        scanner.excludingPaths = owned
        scanner.excludingTrees = removedWhole
        return scanner.scan()
    }

    /// The floor's exception for these caches: `path` is a Chromium cache
    /// folder in an app's folder in `~/Library/Application Support`, checked
    /// again from the disk at every call.
    public static func isRemovableInProtectedFolder(_ path: String) -> Bool {
        isChromiumCache(path, under: ProtectedPaths.expand(supportRoot))
    }

    // MARK: - The rule

    /// True when `path` is `<root>/<App>/<cache>` or
    /// `<root>/<App>/Partitions/<name>/<cache>`, every folder on the way is a
    /// real folder rather than a link, the profile holds Chromium's
    /// `Preferences`, and the cache folder has Chromium's layout.
    static func isChromiumCache(_ path: String, under root: String) -> Bool {
        // Taken as written, not standardized: a `..` or `.` anywhere is
        // refused rather than resolved, and so is a doubled slash.
        guard path.hasPrefix(root + "/") else { return false }
        let rest = path.dropFirst(root.count + 1)
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !rest.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return false }

        let app: String
        let profileParts: [String]
        switch rest.count {
        case 2:
            app = rest[0]
            profileParts = [rest[0]]
        case 4 where rest[1] == partitions:
            app = rest[0]
            profileParts = [rest[0], rest[1], rest[2]]
        default:
            return false
        }
        guard isAppFolderName(app), !rest.contains(where: { $0.hasPrefix(".") }) else { return false }
        guard let marker = chromiumFolders.first(where: { $0.name == rest.last })?.marker else { return false }

        // Each folder on the way, the cache folder included: a link anywhere
        // could point the removal somewhere else.
        var walked = root
        for part in rest {
            walked += "/" + part
            guard isRealDirectory(walked) else { return false }
        }
        let profile = root + "/" + profileParts.joined(separator: "/")
        guard isRegularFile(profile + "/Preferences") else { return false }
        return exists(path + "/" + marker)
    }

    /// Apple's own folders and hidden ones are never an app's cache home.
    static func isAppFolderName(_ name: String) -> Bool {
        !name.hasPrefix(".") && !Leftovers.isApple(name)
    }

    /// `Wispr Flow` → `wispr-flow`, for a key typed on the command line.
    static func slug(_ name: String) -> String {
        let lowered = name.lowercased()
        var slug = ""
        for scalar in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII {
                slug.unicodeScalars.append(scalar)
            } else if !slug.hasSuffix("-") {
                slug += "-"
            }
        }
        return slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// The folder's own name, with a capital if it had none: `discord` →
    /// `Discord`, `RealtimeBoard` stays.
    static func displayName(_ name: String) -> String {
        // Folders whose name is not the app's.
        let known = ["RealtimeBoard": "Miro", "t3code-v2": "T3 Code"]
        if let real = known[name] { return real }
        guard let first = name.first, first.isLowercase else { return name }
        return first.uppercased() + name.dropFirst()
    }

    static func isRealDirectory(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    static func isRegularFile(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }
}

/// Finds app caches. Its roots are passed in, so tests can point it at a
/// scratch folder.
public struct AppCacheScanner: Sendable {
    let supportRoot: String
    /// `nil` when the containers may not be read.
    let containersRoot: String?
    var excludingPaths: Set<String> = []
    var excludingTrees: Set<String> = []

    public init(supportRoot: String, containersRoot: String?) {
        self.supportRoot = supportRoot
        self.containersRoot = containersRoot
    }

    public func scan() -> [Target] {
        chromiumTargets() + (sandboxTarget().map { [$0] } ?? []) + appleContainerTargets()
    }

    /// Caches inside Apple's own containers that are worth naming. Apple's
    /// containers are left out of ``sandboxTarget()`` as a whole; these are
    /// let in one by one, by exact path.
    static let appleContainerCaches: [(container: String, folder: String, target: @Sendable (String) -> Target)] = [
        ("com.apple.CoreDevice.CoreDeviceService", "AppInstallationBinaryDeltas", { path in
            Target(
                key: "xcode.install-deltas",
                title: "Device install deltas",
                producer: "Xcode, installing apps on devices through CoreDevice",
                paths: [path],
                tier: .rebuildCost,
                refill: .whenYouBuild,
                regeneration: .automatic(detail: "made again as you run apps on a device"),
                consequence: "The next time you run an app on an iPhone or iPad, Xcode copies the whole app instead of only what changed, which is slower once."
            )
        }),
    ]

    func appleContainerTargets() -> [Target] {
        guard let containersRoot else { return [] }
        return Self.appleContainerCaches.compactMap { entry in
            let container = containersRoot + "/" + entry.container
            let path = container + "/Data/Library/Caches/" + entry.folder
            guard !excludingPaths.contains(path),
                  [container, container + "/Data", container + "/Data/Library", container + "/Data/Library/Caches", path]
                    .allSatisfy(AppCaches.isRealDirectory) else { return nil }
            return entry.target(path)
        }
    }

    func chromiumTargets() -> [Target] {
        var targets: [Target] = []
        for app in entries(of: supportRoot) where AppCaches.isAppFolderName(app) {
            let appFolder = supportRoot + "/" + app
            guard AppCaches.isRealDirectory(appFolder), !isInsideRemovedTree(appFolder) else { continue }
            // An app the catalog already names (VS Code) is the catalog's:
            // two rows with one app's name would split one decision in two.
            guard !excludingPaths.contains(where: { $0.hasPrefix(appFolder + "/") }) else { continue }

            var profiles = [appFolder]
            let partitions = appFolder + "/" + AppCaches.partitions
            if AppCaches.isRealDirectory(partitions) {
                profiles += entries(of: partitions)
                    .filter { !$0.hasPrefix(".") }
                    .map { partitions + "/" + $0 }
            }

            var paths: [String] = []
            for profile in profiles {
                for folder in AppCaches.chromiumFolders {
                    let path = profile + "/" + folder.name
                    guard !excludingPaths.contains(path),
                          AppCaches.isChromiumCache(path, under: supportRoot) else { continue }
                    paths.append(path)
                }
            }
            guard !paths.isEmpty else { continue }
            targets.append(Self.chromiumTarget(app: app, paths: paths))
        }
        return targets
    }

    func sandboxTarget() -> Target? {
        guard let containersRoot else { return nil }
        var paths: [String] = []
        for name in entries(of: containersRoot) where !name.hasPrefix(".") && !Leftovers.isApple(name) {
            let container = containersRoot + "/" + name
            guard !isInsideRemovedTree(container) else { continue }
            let caches = container + "/Data/Library/Caches"
            guard !excludingPaths.contains(caches),
                  AppCaches.isRealDirectory(container),
                  AppCaches.isRealDirectory(container + "/Data"),
                  AppCaches.isRealDirectory(container + "/Data/Library"),
                  AppCaches.isRealDirectory(caches) else { continue }
            paths.append(caches)
        }
        guard !paths.isEmpty else { return nil }
        return Target(
            key: AppCaches.sandboxKey,
            title: "Sandboxed app caches",
            producer: "apps from the App Store, each in its own container",
            paths: paths,
            tier: .regenerating,
            refill: .immediately,
            regeneration: .automatic(detail: "each app rebuilds its own"),
            consequence: "The same kind of cache as Application caches, kept inside each app's container. Some apps are slower on first launch. Documents and settings in the container are not touched."
        )
    }

    static func chromiumTarget(app: String, paths: [String]) -> Target {
        Target(
            key: AppCaches.keyPrefix + AppCaches.slug(app),
            title: "\(AppCaches.displayName(app)) caches",
            producer: "\(AppCaches.displayName(app)), through the Chromium engine it is built on",
            paths: paths,
            tier: .regenerating,
            refill: .asYouWork,
            regeneration: .automatic(detail: "rebuilt as the app runs"),
            consequence: "The app is slower on its next launch while it fetches its pages and compiles its scripts again. Sign-in, messages, settings and what it keeps for offline use are in other folders and are not touched. An app that is open holds on to the files it has open, so part of the space comes back only when it quits.",
            preservesContainer: false
        )
    }

    private func isInsideRemovedTree(_ path: String) -> Bool {
        excludingTrees.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    private func entries(of directory: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []).sorted()
    }
}
