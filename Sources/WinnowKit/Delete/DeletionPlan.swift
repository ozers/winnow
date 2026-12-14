import CryptoKit
import Foundation

/// One removal, fixed at the moment the plan was built.
public struct PlannedRemoval: Sendable, Equatable {
    public var targetKey: String
    public var path: String
    /// What was at the path when it was measured. Rechecked before anything is
    /// touched; a mismatch cancels this removal rather than the whole plan.
    public var identity: Removal.Identity
    public var measured: ByteTotal
    public var mode: RemovalMode
    /// Empty the directory but put it back, for tools that assume theirs
    /// exists.
    public var preservesContainer: Bool

    /// The line this removal contributes to the plan's digest.
    var digestLine: String {
        [
            targetKey,
            path,
            String(identity.inode),
            String(identity.device),
            mode.rawValue,
            preservesContainer ? "keep" : "remove",
        ].joined(separator: "\u{1}")
    }
}

extension PlannedRemoval {
    /// Entries this removal will leave in place because other targets own
    /// them, so a front end can say so next to the figure.
    public func heldBack(in catalog: [Target] = Catalog.targets) -> Set<String> {
        CatalogAccess.heldBack(under: path, in: catalog, excluding: targetKey)
    }
}

/// A set of removals, and nothing else.
///
/// The plan is the only thing the engine will act on, and it is built here
/// rather than assembled by a caller, so there is one place where "may this be
/// deleted" is decided.
public struct DeletionPlan: Sendable {
    public var removals: [PlannedRemoval]
    public var createdAt: Date

    /// Fingerprint of exactly these removals.
    ///
    /// The engine will not run a plan unless the caller passes back the digest
    /// it saw. That makes "the user approved this" mean a specific list of
    /// paths, not a general intention — a UI cannot show one plan, rescan, and
    /// execute a different one against the same click.
    public let digest: String

    public init(removals: [PlannedRemoval], createdAt: Date = .now) {
        self.removals = removals
        self.createdAt = createdAt
        self.digest = Self.digest(of: removals)
    }

    static func digest(of removals: [PlannedRemoval]) -> String {
        let canonical = removals
            .map(\.digestLine)
            .sorted()
            .joined(separator: "\n")
        let hash = SHA256.hash(data: Data(canonical.utf8))
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    public var totalMeasured: Int64 {
        removals.reduce(0) { $0 + $1.measured.reclaimable }
    }

    public var isEmpty: Bool { removals.isEmpty }
}

extension DeletionPlan {

    /// Which findings a bulk clean-up is allowed to touch without being told
    /// individually.
    public enum Selection: Sendable {
        /// Only things their own tool rebuilds unprompted. The one set that is
        /// safe to offer as a single button.
        case selfRebuilding
        /// Also things that come back at the cost of a rebuild.
        case includingRebuilds
        /// Exactly these catalog keys, whatever their tier. The only way to
        /// reach ``Tier/explicit`` and ``Tier/userDecision`` items, because a
        /// clean must never quietly wipe simulator data or a set of Android
        /// virtual devices.
        case keys(Set<String>)

        /// The findings this selection would act on.
        ///
        /// A UI that offers checkboxes must build them from this and nothing
        /// wider. Built from the whole survey instead, a checkbox list reaches
        /// `.userDecision` items — simulator data, Android virtual devices —
        /// in one click, which is exactly what ``keys(_:)`` exists to make
        /// deliberate.
        public func offered(from findings: [Finding]) -> [Finding] {
            findings.filter { !$0.isAdviceOnly && $0.target.openApp == nil && admits($0) }
        }

        func admits(_ finding: Finding) -> Bool {
            switch self {
            case .selfRebuilding:
                // `.immediately` is excluded even though such targets are
                // almost always `.regenerating`. The report declines to count
                // bytes that return within minutes, so cleaning them by
                // default would have the tool contradict its own headline —
                // and spend the user's Trash doing it. `--only` still reaches
                // them.
                return finding.target.tier == .regenerating
                    && finding.target.refill.isWorthCounting
            case .includingRebuilds:
                return finding.target.tier <= .rebuildCost
                    && finding.target.refill.isWorthCounting
            case .keys(let keys):
                return keys.contains(finding.target.key)
            }
        }
    }

    /// Builds a plan from measured findings.
    ///
    /// Everything that could disqualify a path is checked here *and* again in
    /// the engine. Duplicated on purpose: this pass gives the user an honest
    /// list to look at, and the engine's pass is what actually protects them,
    /// because the disk can change in between.
    /// - Parameter includingEmpty: also plan places measured at zero.
    /// - Parameter excludedKeys: catalog keys to leave out, for a UI that lets
    ///   the user deselect rows. It can only narrow: `selection` stays the gate,
    ///   so deselecting cannot widen the clean-up past what that selection admits.
    public static func build(
        from findings: [Finding],
        selecting selection: Selection,
        mode: RemovalMode,
        excluding excludedKeys: Set<String> = [],
        includingEmpty: Bool = false
    ) -> DeletionPlan {
        var removals: [PlannedRemoval] = []

        for finding in findings {
            // Nothing Winnow can remove itself: these exist to hand the user a
            // command, and running tools' cleanup for them is out of scope.
            guard !finding.isAdviceOnly else { continue }
            guard selection.admits(finding) else { continue }
            guard !excludedKeys.contains(finding.target.key) else { continue }
            guard finding.target.openApp == nil else { continue }
            // The Trash cannot be moved to the Trash. Emptying it is a
            // permanent removal or it is nothing.
            if finding.target.key == Catalog.trashKey && mode == .trash { continue }

            for located in finding.located {
                // Normally an empty place contributes no removal. The one
                // caller that asks otherwise is emptying the Trash after
                // filling it in the same run, when "empty now" says nothing
                // about what will be there when its turn comes.
                guard includingEmpty || located.total.reclaimable > 0 else { continue }
                guard !ProtectedPaths.isDeletionBlocked(located.path)
                    || CatalogAccess.isPermittedException(located.path) else { continue }
                guard let identity = Removal.identity(of: located.path) else { continue }
                guard !identity.isSymlink else { continue }

                removals.append(PlannedRemoval(
                    targetKey: finding.target.key,
                    path: located.path,
                    identity: identity,
                    measured: located.total,
                    mode: mode,
                    preservesContainer: finding.target.preservesContainer && identity.isDirectory
                ))
            }
        }

        return DeletionPlan(removals: removals)
    }
}

/// Answers "is this path something the catalog actually covers".
///
/// The engine consults this rather than trusting the plan it was handed, so a
/// caller cannot smuggle in a path by constructing a `PlannedRemoval` itself.
enum CatalogAccess {

    static func isPermittedException(_ path: String) -> Bool {
        TargetSurvey.isCacheException(path)
            || Leftovers.isRemovableInProtectedFolder(path)
            || AppCaches.isRemovableInProtectedFolder(path)
            || DeviceBackups.isRemovableInProtectedFolder(path)
    }

    /// Names directly inside `container` that belong to some other target:
    /// the entry is that target's path, or holds it.
    ///
    /// Emptying a container used to take everything in it. `~/Library/Caches`
    /// holds fourteen other catalog targets — Chrome's cache, Homebrew's
    /// downloads, SwiftPM's — some of which cost a rebuild, so cleaning
    /// "Application caches" by name reached targets nobody named, at tiers
    /// nobody approved, while the plan showed a figure that left their bytes
    /// out. Holding these back means each target cleans its own bytes and
    /// nothing else, and the survey measures exactly what the clean-up will take.
    ///
    /// The whole top-level entry is held, not just the nested path inside it:
    /// `Google` stays because `Google/Chrome` is a target. What else `Google`
    /// holds is then cleaned by nobody, and counted by nobody either.
    static func heldBack(under container: String, in catalog: [Target], excluding key: String) -> Set<String> {
        let prefix = container + "/"
        var held: Set<String> = []
        for target in catalog where target.key != key {
            for pattern in target.paths {
                for path in TargetSurvey.expand(pattern) where path.hasPrefix(prefix) {
                    let rest = path.dropFirst(prefix.count)
                    guard let first = rest.split(separator: "/").first else { continue }
                    // Only what is there. A name that does not exist holds
                    // nothing back, and listing it would tell the user Winnow
                    // is leaving a Firefox cache alone on a Mac without one.
                    let entry = prefix + first
                    var info = stat()
                    if lstat(entry, &info) == 0 {
                        held.insert(String(first))
                    }
                }
            }
        }
        return held
    }

    /// Every path the given catalog can legitimately produce on this machine.
    static func permittedPaths(in catalog: [Target]) -> Set<String> {
        var paths: Set<String> = []
        for target in catalog {
            for pattern in target.paths {
                for expanded in TargetSurvey.expand(pattern) where !expanded.isEmpty {
                    paths.insert(expanded)
                }
            }
        }
        return paths
    }
}
