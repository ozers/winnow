import Foundation

/// Project files sitting directly in the home folder.
///
/// A `package.json` or a `node_modules` folder in `~` is almost always an
/// accident: a command meant for a project, run before `cd`-ing into it. It
/// is worth knowing about not for its size but for what it does next. npm
/// treats the nearest folder above with a `package.json` or a
/// `node_modules` as the project, so with one in `~`, `npm install` in any
/// folder under it that has no `package.json` of its own installs into
/// `~/node_modules` and edits `~/package.json`, without a word.
///
/// Read-only. Whether a file was put there on purpose is the person's call,
/// so this reports, explains, and prints what to run; it never moves
/// anything.
public struct HomeProjectDoctor: Sendable {

    /// A kind of project, by the files that mark it.
    public struct Ecosystem: Sendable, Equatable {
        public var name: String
        public var files: [String]
        public var folders: [String]
        /// The hazard in a few words, for a line that is glanced at. Written
        /// as it is shown: `npm` stays lowercase.
        public var summary: String
        /// What having these in the home folder does, beyond taking space.
        public var hazard: String
    }

    public static let ecosystems: [Ecosystem] = [
        Ecosystem(
            name: "Node.js",
            files: ["package.json", "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml", "bun.lockb", "bun.lock"],
            folders: ["node_modules"],
            summary: "npm can install into your home folder by mistake",
            hazard: "npm takes the nearest folder above with a package.json or node_modules as the project. With one in your home folder, `npm install` in any folder under it that has no package.json of its own installs into ~/node_modules and changes ~/package.json, instead of where you ran it."
        ),
        Ecosystem(
            name: "Python",
            files: ["requirements.txt", "pyproject.toml", "Pipfile", "Pipfile.lock", "poetry.lock", "uv.lock"],
            folders: ["venv", ".venv"],
            summary: "Tools can take your home folder for a project",
            hazard: "Tools that look upward for a project, such as uv and Poetry, can take your home folder for one, and a virtual environment here is usually one that was meant for a project."
        ),
        Ecosystem(
            name: "CocoaPods",
            files: ["Podfile", "Podfile.lock"],
            folders: ["Pods"],
            summary: "Probably run in the wrong folder",
            hazard: "Usually `pod init` or `pod install` run before changing into the Xcode project's folder."
        ),
    ]

    public struct Found: Sendable, Equatable {
        public var name: String
        public var path: String
        public var isFolder: Bool
        /// Size of a folder, when it could be measured. nil for a file, or
        /// when it could not be read; never a guessed zero.
        public var bytes: Int64?
        /// For a `package.json`: what it depends on, so the person can tell
        /// at a glance whether it is theirs.
        public var dependencies: [String]
        public var modified: Date?
    }

    public struct Group: Sendable, Equatable {
        public var ecosystem: Ecosystem
        public var found: [Found]
        public var remedies: [Remedy]
    }

    public let home: String
    let measure: @Sendable (String) -> Int64?

    public init(home: String = NSHomeDirectory(), measure: (@Sendable (String) -> Int64?)? = nil) {
        self.home = home
        self.measure = measure ?? { path in
            let result = DiskScanner().scan(root: path, options: .init(retainDepth: 0))
            // Part of it unreadable: the figure would be a floor, and a
            // floor printed as a size reads as the size.
            guard !result.gaps.contains(where: { $0.reason == .permissionDenied }) else { return nil }
            return result.root.total.reclaimable
        }
    }

    public func diagnose() -> [Group] {
        Self.ecosystems.compactMap { ecosystem in
            var found: [Found] = []
            for name in ecosystem.files {
                let path = home + "/" + name
                guard AppCaches.isRegularFile(path) else { continue }
                found.append(Found(
                    name: name, path: path, isFolder: false, bytes: nil,
                    dependencies: name == "package.json" ? Self.dependencies(ofPackage: path) : [],
                    modified: Self.modified(path)
                ))
            }
            for name in ecosystem.folders {
                let path = home + "/" + name
                guard AppCaches.isRealDirectory(path) else { continue }
                // A folder called `venv` is a virtual environment only if it
                // says so; anything else by that name is somebody's own.
                if ecosystem.name == "Python" && !AppCaches.isRegularFile(path + "/pyvenv.cfg") { continue }
                found.append(Found(
                    name: name, path: path, isFolder: true, bytes: measure(path),
                    dependencies: [], modified: Self.modified(path)
                ))
            }
            guard !found.isEmpty else { return nil }
            return Group(ecosystem: ecosystem, found: found, remedies: [Self.remedy(for: found)])
        }
    }

    /// Moving to the Trash, not deleting: if one was there on purpose, it
    /// comes straight back out.
    static func remedy(for found: [Found]) -> Remedy {
        let paths = found.map { "~/" + Self.shellQuoted($0.name) }.joined(separator: " ")
        return Remedy(
            command: "mv \(paths) ~/.Trash/",
            why: "Moves them to the Trash. Only if you did not put them there on purpose; look at what they hold first.",
            needsAdmin: false
        )
    }

    static func shellQuoted(_ name: String) -> String {
        let safe = name.allSatisfy { $0.isLetter || $0.isNumber || "._-".contains($0) }
        return safe ? name : "'" + name.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Names in `dependencies` and `devDependencies`, sorted.
    static func dependencies(ofPackage path: String) -> [String] {
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var names: Set<String> = []
        for key in ["dependencies", "devDependencies"] {
            if let table = json[key] as? [String: Any] { names.formUnion(table.keys) }
        }
        return names.sorted()
    }

    static func modified(_ path: String) -> Date? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
    }
}
