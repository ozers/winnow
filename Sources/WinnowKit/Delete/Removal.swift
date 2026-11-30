import Foundation

/// How a thing is removed.
public enum RemovalMode: String, Sendable, CaseIterable {
    /// Moved to the Trash. Recoverable, and frees nothing until the Trash is
    /// emptied — Winnow says so rather than letting the user wonder why their
    /// free space did not move.
    case trash
    /// Unlinked. Frees the space at once and cannot be undone.
    case permanent
}

/// Why a removal did not happen.
public enum RefusalReason: Error, Sendable, Equatable {
    /// Sits on, or inside, the never-deleted floor.
    case protectedPath
    /// Not reachable from any catalog target. The engine will not remove an
    /// arbitrary path just because a caller asked.
    case notInCatalog
    /// The path is a symlink. Removing it would either delete the link and
    /// surprise the user, or follow it somewhere unintended.
    case isSymlink
    /// What is at the path now is not what was measured when the plan was
    /// built. Something replaced it in between.
    case changedSincePlanned(expectedInode: UInt64, foundInode: UInt64)
    /// Gone before we got to it; nothing to do and nothing wrong.
    case alreadyGone
    case notADirectory
    case failed(errno: Int32)

    public var explanation: String {
        switch self {
        case .protectedPath:
            return "protected path"
        case .notInCatalog:
            return "not covered by any catalog entry"
        case .isSymlink:
            return "the path is a symbolic link"
        case .changedSincePlanned(let expected, let found):
            return "changed since it was measured (inode \(expected) → \(found))"
        case .alreadyGone:
            return "already gone"
        case .notADirectory:
            return "expected a directory"
        case .failed(let code):
            return "failed: \(String(cString: strerror(code)))"
        }
    }
}

/// Low-level removal, written to be hard to misuse.
///
/// The threat this guards against is not a malicious user — it is the ordinary
/// race between measuring a path and deleting it. Scans take seconds, and in
/// that window a build can finish, a tool can recreate a directory, or a path
/// can be replaced by a symlink pointing somewhere that matters. A cleaner that
/// resolves paths twice and trusts the second answer is one unlucky moment away
/// from deleting the wrong tree.
public enum Removal {

    /// Identity of a filesystem object, captured so it can be rechecked.
    public struct Identity: Sendable, Equatable {
        public var inode: UInt64
        public var device: Int32
        public var isDirectory: Bool
        public var isSymlink: Bool
        public var mode: mode_t

        public init(inode: UInt64, device: Int32, isDirectory: Bool, isSymlink: Bool, mode: mode_t) {
            self.inode = inode
            self.device = device
            self.isDirectory = isDirectory
            self.isSymlink = isSymlink
            self.mode = mode
        }
    }

    /// Reads a path's identity without following a final symlink.
    public static func identity(of path: String) -> Identity? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Identity(
            inode: info.st_ino,
            device: info.st_dev,
            isDirectory: (info.st_mode & S_IFMT) == S_IFDIR,
            isSymlink: (info.st_mode & S_IFMT) == S_IFLNK,
            mode: info.st_mode & 0o7777
        )
    }

    /// Detaches `path` from its parent directory by renaming it aside, then
    /// hands back the staging path.
    ///
    /// This is the step that closes the race. The parent is opened with
    /// `O_NOFOLLOW`, the entry's identity is rechecked through that descriptor,
    /// and the rename is performed with `renameat` against the same descriptor.
    /// After it returns, whatever is at the staging path is provably the object
    /// that was checked — a later swap at the original path cannot reach it.
    ///
    /// The staging name is created in the same directory so the rename stays
    /// within one filesystem and therefore stays atomic.
    static func detach(path: String, expecting identity: Identity) -> Result<String, RefusalReason> {
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != "/", name != "." , name != ".." else {
            return .failure(.failed(errno: EINVAL))
        }

        let parentFD = open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parentFD >= 0 else {
            return .failure(errno == ENOENT ? .alreadyGone : .failed(errno: errno))
        }
        defer { close(parentFD) }

        var current = stat()
        guard fstatat(parentFD, name, &current, AT_SYMLINK_NOFOLLOW) == 0 else {
            return .failure(errno == ENOENT ? .alreadyGone : .failed(errno: errno))
        }
        if (current.st_mode & S_IFMT) == S_IFLNK {
            return .failure(.isSymlink)
        }
        guard current.st_ino == identity.inode, current.st_dev == identity.device else {
            return .failure(.changedSincePlanned(
                expectedInode: identity.inode,
                foundInode: current.st_ino
            ))
        }

        let stagingName = ".winnow-pending-\(UUID().uuidString)"
        guard renameat(parentFD, name, parentFD, stagingName) == 0 else {
            return .failure(.failed(errno: errno))
        }
        return .success(parent + "/" + stagingName)
    }

    /// Recreates a directory that was just detached, so the tool that owns it
    /// does not have to notice anything happened.
    ///
    /// Several tools assume their cache directory exists and fail oddly rather
    /// than recreating it. Restoring it with the original permissions keeps the
    /// cleanup invisible to them.
    static func recreateDirectory(at path: String, mode: mode_t) -> RefusalReason? {
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        let parentFD = open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parentFD >= 0 else { return .failed(errno: errno) }
        defer { close(parentFD) }
        guard mkdirat(parentFD, name, mode) == 0 else {
            // Already there means the owning tool beat us to it, which is the
            // outcome we wanted anyway.
            return errno == EEXIST ? nil : .failed(errno: errno)
        }
        return nil
    }

    /// Deletes a detached staging path. Safe to do without further checks:
    /// nothing else can reach it under that name.
    static func discard(stagingPath: String) -> RefusalReason? {
        do {
            try FileManager.default.removeItem(atPath: stagingPath)
            return nil
        } catch {
            return .failed(errno: (error as NSError).code == NSFileNoSuchFileError ? ENOENT : EIO)
        }
    }

    /// Moves a detached staging path to the Trash, restoring its original name
    /// first so the user recognises it there.
    static func trash(stagingPath: String, originalName: String) -> Result<URL?, RefusalReason> {
        let parent = (stagingPath as NSString).deletingLastPathComponent
        var itemToTrash = stagingPath

        // Give it back its name, in a private directory, so the Trash shows
        // "DerivedData" rather than ".winnow-pending-<uuid>".
        let holder = parent + "/.winnow-trash-\(UUID().uuidString)"
        if mkdir(holder, 0o700) == 0 {
            let renamed = holder + "/" + originalName
            if rename(stagingPath, renamed) == 0 {
                itemToTrash = renamed
            } else {
                rmdir(holder)
            }
        }

        var trashedAt: NSURL?
        do {
            try FileManager.default.trashItem(
                at: URL(fileURLWithPath: itemToTrash),
                resultingItemURL: &trashedAt
            )
            if itemToTrash != stagingPath { rmdir(holder) }
            return .success(trashedAt as URL?)
        } catch {
            return .failure(.failed(errno: EIO))
        }
    }
}
