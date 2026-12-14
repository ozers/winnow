import Foundation

/// Where this person keeps their projects: the usual places, and the folders
/// they added. One file, read by the app and the command line alike.
public struct ProjectFolders: Sendable {

    private struct Stored: Codable {
        var schema = 1
        var folders: [String]
    }

    /// Folders added by hand.
    public private(set) var added: [String]
    private let url: URL
    private let home: String

    public static var defaultURL: URL {
        URL(fileURLWithPath: ProtectedPaths.expand("~/Library/Application Support/Winnow/projects.json"))
    }

    public init(url: URL = defaultURL, home: String = NSHomeDirectory()) {
        self.url = url
        self.home = home
        let stored = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        self.added = stored?.folders ?? []
    }

    /// What people call the folder their projects are in.
    private static let usual = [
        "Developer", "Projects", "projects", "repos", "Repos", "code", "Code", "src", "dev", "git", "GitHub",
        "work", "workspace", "Sites", "conductor", ".claude/worktrees", ".codex/worktrees", ".cursor/worktrees",
    ]

    /// The usual places that exist, and projects kept directly in the home
    /// folder. Documents and Desktop are not looked in: Winnow never deletes
    /// from them.
    public var found: [String] {
        let entries = DirectoryListing.read(home) ?? []
        let names = Set(entries.filter(\.isDirectory).map(\.name))
        // Compared with the names on disk: macOS answers "yes" to both
        // `repos` and `Repos`, and the same folder would be listed twice.
        let places = Self.usual
            .filter { names.contains(String($0.split(separator: "/")[0])) }
            .map { home + "/" + $0 }
            .filter(AppCaches.isRealDirectory)
        let loose = entries
            .filter { $0.isDirectory && !$0.name.hasPrefix(".") && !Self.usual.contains($0.name) }
            .map { home + "/" + $0.name }
            .filter { AppCaches.exists($0 + "/.git") && !ProtectedPaths.isDeletionBlocked($0) }
        return places + loose
    }

    /// Everything to look through, none of it twice.
    public var all: [String] {
        let candidates = found + added
        return candidates.enumerated().filter { index, folder in
            !candidates.enumerated().contains { other, outer in
                other != index && (folder.hasPrefix(outer + "/") || (folder == outer && other < index))
            }
        }.map(\.element)
    }

    public enum Problem: Error, LocalizedError {
        case notAFolder(String)
        case isProtected(String)
        case tooWide(String)

        public var errorDescription: String? {
            switch self {
            case .notAFolder(let path): return "\(path) is not a folder."
            case .isProtected(let path): return "Winnow never deletes from \(path), so there is nothing to look for there."
            case .tooWide(let path): return "\(path) is too much to look through. Add the folder your projects are in."
            }
        }
    }

    public mutating func add(_ folder: String) throws {
        let asked = (folder as NSString).expandingTildeInPath
        // The real place, so one folder reached two ways is one folder.
        guard let resolved = realpath(asked, nil) else { throw Problem.notAFolder(asked) }
        defer { free(resolved) }
        let path = String(cString: resolved)
        guard AppCaches.isRealDirectory(path) else { throw Problem.notAFolder(path) }
        guard !ProtectedPaths.isDeletionBlocked(path) else { throw Problem.isProtected(path) }
        guard path != home, path.split(separator: "/").count > 1 else { throw Problem.tooWide(path) }
        guard !added.contains(path) else { return }
        added.append(path)
        try save()
    }

    public mutating func remove(_ folder: String) throws {
        added.removeAll { $0 == folder || $0 == (folder as NSString).expandingTildeInPath }
        try save()
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(Stored(folders: added)).write(to: url, options: .atomic)
    }

    // MARK: - Suggestions

    /// Folders on other connected disks that hold git checkouts and are not
    /// looked through yet. Only offered: nothing on another disk is read
    /// further until it is added.
    public func suggestions() -> [String] {
        let keys: [URLResourceKey] = [.volumeIsLocalKey, .volumeIsReadOnlyKey, .volumeIsRootFileSystemKey, .volumeIsBrowsableKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? []
        let covered = all
        return volumes.flatMap { volume -> [String] in
            guard volume.path.hasPrefix("/Volumes/"),
                  let values = try? volume.resourceValues(forKeys: Set(keys)),
                  values.volumeIsLocal == true, values.volumeIsReadOnly != true else { return [] }
            return (DirectoryListing.read(volume.path) ?? [])
                .filter { $0.isDirectory && !$0.name.hasPrefix(".") }
                .map { volume.path + "/" + $0.name }
                .filter { folder in
                    !covered.contains { $0 == folder || folder.hasPrefix($0 + "/") }
                        // A tool installed from git is one checkout; a folder
                        // of projects is several.
                        && Self.checkouts(in: folder, depth: 3) >= 3
                }
        }
    }

    static func checkouts(in folder: String, depth: Int) -> Int {
        guard let entries = DirectoryListing.read(folder) else { return 0 }
        if entries.contains(where: { $0.name == ".git" }) { return 1 }
        guard depth > 0 else { return 0 }
        return entries.reduce(0) { count, entry in
            guard entry.isDirectory, !entry.name.hasPrefix("."), entry.name != "node_modules" else { return count }
            return count + checkouts(in: folder + "/" + entry.name, depth: depth - 1)
        }
    }
}
