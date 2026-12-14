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
    /// The directory was there and readable, and had nothing in it to remove.
    case nothingToRemove
    /// Removing this directory whole would take another catalog target with
    /// it, and that target was not what the user approved.
    case holdsOtherTargets([String])
    /// The app that uses it is running.
    case appIsOpen(String)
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
        case .nothingToRemove:
            return "nothing inside to remove"
        case .holdsOtherTargets(let names):
            return "holds other items (\(names.sorted().joined(separator: ", "))), so it is not removed whole"
        case .appIsOpen(let app):
            return "\(app) is open; quit it first"
        case .failed(let code):
            return "failed: \(String(cString: strerror(code)))"
        }
    }
}

/// One entry inside a directory that stayed behind, and why.
///
/// Emptying a directory is not all-or-nothing on macOS: a single entry the
/// system protects used to abort the other fifty. Naming the survivors is the
/// difference between "this failed" and "this did what it could, and here is
/// what it could not touch".
public struct SkippedEntry: Sendable, Equatable {
    public var name: String
    public var reason: RefusalReason
    /// What this entry holds, or `nil` when Winnow was not allowed to read it
    /// and so does not know.
    ///
    /// `nil` is not zero. The directories macOS protects most tightly —
    /// `CloudKit`, `com.apple.Safari` — are exactly the ones a scan cannot
    /// open, so treating an unreadable entry as an empty one prints
    /// "Zero KB stayed" about a directory that is holding plenty.
    public var measured: ByteTotal?

    public init(name: String, reason: RefusalReason, measured: ByteTotal? = nil) {
        self.name = name
        self.reason = reason
        self.measured = measured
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

    /// Everything that was moved out of a container, and everything that would
    /// not go.
    struct ContentsDetachment: Sendable {
        /// Holder directory, inside the container, now holding what was moved.
        var stagingPath: String
        /// Entries the container kept, with the reason each one stayed.
        var skipped: [SkippedEntry]
        var movedCount: Int
    }

    /// Empties `path` without renaming `path` itself.
    ///
    /// macOS puts an `everyone deny delete` ACL on the directories it blesses —
    /// `~/Library`, `~/Library/Caches`, `~/Library/Logs` — and that ACL makes
    /// renaming *those directories* impossible whatever the process holds.
    /// Full Disk Access does not lift it, because an ACL is not a TCC check:
    /// granting FDA and trying again fails in exactly the same way. The only
    /// route into such a directory is through its entries, which the ACL says
    /// nothing about.
    ///
    /// Detaching entry by entry also means one protected entry no longer takes
    /// the other fifty down with it, and the container never blinks out of
    /// existence for the tool that owns it.
    static func detachContents(
        of path: String,
        expecting identity: Identity,
        holdingBack held: Set<String> = []
    ) -> Result<ContentsDetachment, RefusalReason> {
        let containerFD = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard containerFD >= 0 else {
            return .failure(errno == ENOENT ? .alreadyGone : .failed(errno: errno))
        }
        defer { close(containerFD) }

        var current = stat()
        guard fstat(containerFD, &current) == 0 else {
            return .failure(.failed(errno: errno))
        }
        guard (current.st_mode & S_IFMT) == S_IFDIR else {
            return .failure(.notADirectory)
        }
        guard current.st_ino == identity.inode, current.st_dev == identity.device else {
            return .failure(.changedSincePlanned(
                expectedInode: identity.inode,
                foundInode: current.st_ino
            ))
        }

        let holderName = ".winnow-pending-\(UUID().uuidString)"
        guard mkdirat(containerFD, holderName, 0o700) == 0 else {
            return .failure(.failed(errno: errno))
        }
        let holderPath = path + "/" + holderName

        // `fdopendir` takes ownership of the descriptor it is handed, and this
        // one is still needed for the renames, so it gets a duplicate.
        let listingFD = dup(containerFD)
        guard listingFD >= 0, let listing = fdopendir(listingFD) else {
            let failure = errno
            if listingFD >= 0 { close(listingFD) }
            unlinkat(containerFD, holderName, AT_REMOVEDIR)
            return .failure(.failed(errno: failure))
        }

        var names: [String] = []
        while let entry = readdir(listing) {
            let name = withUnsafePointer(to: entry.pointee.d_name) {
                String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
            }
            if name == "." || name == ".." { continue }
            // Our own holders, from this run or from one that was interrupted.
            if name.hasPrefix(".winnow-") { continue }
            // Another target's. Not skipped — skipped means "tried and
            // failed" — but never ours to take, so never attempted.
            if held.contains(name) { continue }
            names.append(name)
        }
        closedir(listing)

        var skipped: [SkippedEntry] = []
        var moved = 0
        for name in names {
            if renameat(containerFD, name, containerFD, holderName + "/" + name) == 0 {
                moved += 1
            } else {
                skipped.append(SkippedEntry(name: name, reason: .failed(errno: errno)))
            }
        }

        return .success(ContentsDetachment(
            stagingPath: holderPath,
            skipped: skipped,
            movedCount: moved
        ))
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
