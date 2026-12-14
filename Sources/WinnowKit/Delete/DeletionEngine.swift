import Foundation

/// What became of one planned removal.
public struct RemovalOutcome: Sendable {
    public enum Result: Sendable {
        /// Removed. `trashedAt` is set when it went to the Trash, which means
        /// the bytes are still on disk until the Trash is emptied.
        case removed(mode: RemovalMode, trashedAt: URL?)
        case refused(RefusalReason)
        /// Would have been removed; nothing was touched.
        case simulated(mode: RemovalMode)
    }

    public var targetKey: String
    public var path: String
    public var measured: ByteTotal
    public var result: Result
    /// Entries inside `path` that stayed behind. Non-empty means this removal
    /// did what it could rather than all of what was planned.
    public var skipped: [SkippedEntry] = []

    public var didRemove: Bool {
        if case .removed = result { return true }
        return false
    }

    /// Bytes still sitting in `path` that Winnow was able to measure.
    public var skippedBytes: Int64 {
        skipped.compactMap(\.measured).reduce(0) { $0 + $1.reclaimable }
    }

    /// Entries that stayed and could not be measured at all. These are counted,
    /// never weighed: calling them zero is the one thing this tool must not do.
    public var unmeasuredSkipped: [SkippedEntry] {
        skipped.filter { $0.measured == nil }
    }

    /// What this removal actually shifted.
    public var movedBytes: Int64 {
        max(0, measured.reclaimable - skippedBytes)
    }

    public var wasPartial: Bool { didRemove && !skipped.isEmpty }
}

/// What a run of the engine did.
public struct DeletionReport: Sendable {
    public var outcomes: [RemovalOutcome]
    public var spaceBefore: VolumeSpace?
    public var spaceAfter: VolumeSpace?
    /// Staging directories the engine could not clean up. Named so the user can
    /// deal with them rather than finding them later and wondering.
    public var leftovers: [String]
    public var wasDryRun: Bool

    public var removed: [RemovalOutcome] { outcomes.filter(\.didRemove) }
    public var refused: [RemovalOutcome] {
        outcomes.filter { if case .refused = $0.result { return true } else { return false } }
    }

    /// Bytes the plan expected to free.
    public var measuredTotal: Int64 {
        outcomes.reduce(0) { $0 + $1.measured.reclaimable }
    }

    /// Bytes that moved to the Trash, and so are not free yet.
    public var trashedBytes: Int64 {
        outcomes.reduce(0) { partial, outcome in
            if case .removed(.trash, _) = outcome.result {
                return partial + outcome.movedBytes
            }
            return partial
        }
    }

    /// Removals that moved some of what was planned and left the rest.
    public var partial: [RemovalOutcome] { outcomes.filter(\.wasPartial) }

    /// What the volume says actually changed. The only figure here that is not
    /// an estimate, and the one worth printing when it disagrees with the rest.
    public var observedFreeChange: Int64? {
        guard let before = spaceBefore, let after = spaceAfter else { return nil }
        return after.strictlyFree - before.strictlyFree
    }
}

/// Executes a plan, or says why it will not.
public struct DeletionEngine: Sendable {

    public enum Rejection: Error, Sendable, Equatable {
        /// The digest the caller approved is not this plan's digest. The plan
        /// changed between being shown and being run.
        case approvalMismatch(approved: String, actual: String)
    }

    /// The catalog that defines what may be deleted at all.
    ///
    /// Injectable so tests can exercise the engine against a scratch
    /// directory, and so a future user-defined catalog has somewhere to go.
    /// It is the engine's own copy: the allowlist is derived from this, never
    /// from the plan, so a hand-built `PlannedRemoval` cannot widen it.
    private let catalog: [Target]

    public init(catalog: [Target] = Catalog.targets) {
        self.catalog = catalog
    }

    /// Runs `plan`, having been told which digest the user approved.
    ///
    /// `dryRun` defaults to true. A deletion engine whose default is to delete
    /// is one typo away from being the worst day in a user's week, and every
    /// caller that really means it can say so.
    public func execute(
        plan: DeletionPlan,
        approving approvedDigest: String,
        dryRun: Bool = true,
        volumePath: String = "/"
    ) throws -> DeletionReport {
        guard approvedDigest == plan.digest else {
            throw Rejection.approvalMismatch(approved: approvedDigest, actual: plan.digest)
        }

        let before = try? VolumeSpace.of(path: volumePath)
        // Recomputed now, not taken from the plan: the engine must not trust a
        // PlannedRemoval it did not build.
        let permitted = CatalogAccess.permittedPaths(in: catalog)

        var outcomes: [RemovalOutcome] = []
        var leftovers: [String] = []

        // Deepest paths first. The catalog overlaps — Chrome's cache lives
        // inside ~/Library/Caches, and both can be in one plan — and removing
        // the enclosing directory first would leave the specific entry
        // reporting "already gone", which reads like a failure when it is
        // simply the parent having taken it. Handling the specific one first
        // keeps the report truthful about what each entry accounted for.
        let ordered = plan.removals.sorted {
            $0.path.components(separatedBy: "/").count > $1.path.components(separatedBy: "/").count
        }

        for removal in ordered {
            var skipped: [SkippedEntry] = []
            let result = perform(
                removal,
                permitted: permitted,
                dryRun: dryRun,
                leftovers: &leftovers,
                skipped: &skipped
            )
            outcomes.append(RemovalOutcome(
                targetKey: removal.targetKey,
                path: removal.path,
                measured: removal.measured,
                result: result,
                skipped: Self.measuring(skipped, under: removal.path)
            ))
        }

        let after = dryRun ? before : try? VolumeSpace.of(path: volumePath)

        return DeletionReport(
            outcomes: outcomes,
            spaceBefore: before,
            spaceAfter: after,
            leftovers: leftovers,
            wasDryRun: dryRun
        )
    }

    /// Measures what stayed behind, so the report can subtract it — and says
    /// so when it cannot.
    ///
    /// Only runs when something was skipped, which is rare, and then over a
    /// handful of paths rather than the whole tree.
    private static func measuring(_ skipped: [SkippedEntry], under container: String) -> [SkippedEntry] {
        guard !skipped.isEmpty else { return skipped }
        let scanner = DiskScanner()
        return skipped.map { entry in
            var entry = entry
            let result = scanner.scan(root: container + "/" + entry.name)
            // An entry that would not let us in is left unmeasured rather than
            // measured at zero. The two read identically in a total, which is
            // how a cleaner ends up claiming it accounted for a directory it
            // never opened.
            entry.measured = result.rootWasUnreadable ? nil : result.total
            return entry
        }
    }

    private func perform(
        _ removal: PlannedRemoval,
        permitted: Set<String>,
        dryRun: Bool,
        leftovers: inout [String],
        skipped: inout [SkippedEntry]
    ) -> RemovalOutcome.Result {
        // The floor, checked here and not only when the plan was built,
        // because `~/Documents` could have become the target of this path in
        // between.
        if ProtectedPaths.isDeletionBlocked(removal.path),
           !CatalogAccess.isPermittedException(removal.path) {
            return .refused(.protectedPath)
        }
        guard permitted.contains(removal.path) else {
            return .refused(.notInCatalog)
        }
        // Opened since the plan was made. The engine's catalog was looked up
        // for this run, so this is about now.
        if let app = catalog.first(where: { $0.key == removal.targetKey })?.openApp {
            return .refused(.appIsOpen(app))
        }
        guard let current = Removal.identity(of: removal.path) else {
            return .refused(.alreadyGone)
        }
        guard !current.isSymlink else {
            return .refused(.isSymlink)
        }
        guard current.inode == removal.identity.inode,
              current.device == removal.identity.device else {
            return .refused(.changedSincePlanned(
                expectedInode: removal.identity.inode,
                foundInode: current.inode
            ))
        }
        if removal.preservesContainer && !current.isDirectory {
            return .refused(.notADirectory)
        }

        if dryRun {
            return .simulated(mode: removal.mode)
        }

        // Detach first, whatever the mode. After this the object is reachable
        // only through the staging name, so nothing that happens at the
        // original path afterwards can redirect the deletion.
        //
        // A container we mean to keep is emptied entry by entry and never
        // renamed itself. That is not a refinement: macOS carries an
        // `everyone deny delete` ACL on `~/Library/Caches` and friends, so
        // renaming those directories cannot succeed at any privilege level.
        // Entries that belong to another target stay put, whether or not that
        // target is in this plan. Derived from the engine's own catalog, like
        // the allowlist, and by the same rule the survey measured with, so the
        // figure the user approved is the one that moves.
        let held = CatalogAccess.heldBack(under: removal.path, in: catalog, excluding: removal.targetKey)

        let staging: String
        if removal.preservesContainer {
            switch Removal.detachContents(of: removal.path, expecting: removal.identity, holdingBack: held) {
            case .success(let detachment):
                staging = detachment.stagingPath
                skipped = detachment.skipped
                guard detachment.movedCount > 0 else {
                    // Nothing came out. Take the empty holder away again and
                    // report the reason rather than claiming a removal.
                    _ = Removal.discard(stagingPath: detachment.stagingPath)
                    return .refused(detachment.skipped.first?.reason ?? .nothingToRemove)
                }
            case .failure(let reason):
                return .refused(reason)
            }
        } else {
            // A whole-directory removal cannot leave a child behind, so it
            // does not happen at all. The catalog has no such target today,
            // and a test keeps it that way; this is the engine not relying on
            // the test.
            guard held.isEmpty else {
                return .refused(.holdsOtherTargets(Array(held)))
            }
            switch Removal.detach(path: removal.path, expecting: removal.identity) {
            case .success(let path): staging = path
            case .failure(let reason): return .refused(reason)
            }
        }

        switch removal.mode {
        case .permanent:
            if let failure = Removal.discard(stagingPath: staging) {
                leftovers.append(staging)
                return .refused(failure)
            }
            return .removed(mode: .permanent, trashedAt: nil)

        case .trash:
            let name = (removal.path as NSString).lastPathComponent
            switch Removal.trash(stagingPath: staging, originalName: name) {
            case .success(let url):
                return .removed(mode: .trash, trashedAt: url)
            case .failure(let reason):
                leftovers.append(staging)
                return .refused(reason)
            }
        }
    }
}
