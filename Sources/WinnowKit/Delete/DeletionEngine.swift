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

    public var didRemove: Bool {
        if case .removed = result { return true }
        return false
    }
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
                return partial + outcome.measured.reclaimable
            }
            return partial
        }
    }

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
            let result = perform(
                removal,
                permitted: permitted,
                dryRun: dryRun,
                leftovers: &leftovers
            )
            outcomes.append(RemovalOutcome(
                targetKey: removal.targetKey,
                path: removal.path,
                measured: removal.measured,
                result: result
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

    private func perform(
        _ removal: PlannedRemoval,
        permitted: Set<String>,
        dryRun: Bool,
        leftovers: inout [String]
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
        let staging: String
        switch Removal.detach(path: removal.path, expecting: removal.identity) {
        case .success(let path): staging = path
        case .failure(let reason): return .refused(reason)
        }

        // Put the directory back before doing the slow part, so the owning tool
        // finds it there even while the contents are still being deleted.
        if removal.preservesContainer {
            if let failure = Removal.recreateDirectory(at: removal.path, mode: current.mode) {
                // The contents are already detached; losing the container is
                // worth reporting but not worth abandoning the removal.
                leftovers.append("could not recreate \(removal.path): \(failure.explanation)")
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
