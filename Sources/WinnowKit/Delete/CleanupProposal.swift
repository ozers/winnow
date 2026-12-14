import Foundation

/// What a one-click clean-up would do, decided by kind rather than by row.
///
/// The app used to offer a tick box per item, which asks the user to make the
/// judgement the catalog already made. This groups the measured findings into
/// the three things a person actually decides between, with the defaults a
/// careful person would pick, and leaves everything that needs real judgement
/// out entirely.
public struct CleanupProposal: Sendable {

    public enum Group: String, Sendable, CaseIterable {
        /// Caches their own tool refills unprompted. Nothing is asked of the
        /// user afterwards.
        case caches
        /// What is already in the Trash. The user threw these away once
        /// already — and it is the one group that cannot be undone.
        case trash
        /// Caches that come back at the cost of a download or a rebuild. The
        /// cost is time on the next build, never data.
        case rebuilds
        /// Versions of a tool that a newer one has replaced, with nothing
        /// running them. They do not come back, and nothing is lost: what
        /// they were for is still installed. See ``Target/isSuperseded``.
        case superseded
        /// Folders left by apps that are no longer installed. Off unless
        /// switched on: what is in them does not come back. Only leftovers
        /// nothing by the same maker could still be using are grouped; the
        /// rest are offered one by one.
        case leftovers
    }

    public struct Bucket: Sendable, Identifiable {
        public var id: Group { group }
        public var group: Group
        public var findings: [Finding]
        public var bytes: Int64 {
            findings.reduce(0) { $0 + $1.total.reclaimable }
        }
    }

    /// Everything, by default. A clean-up that leaves the rebuildable caches
    /// behind frees a couple of hundred megabytes on a disk holding gigabytes
    /// of them, and a cleaning tool that does that is not doing its job. What
    /// these groups have in common is that nothing in them is lost: caches
    /// come back, a replaced version has its replacement, and the Trash holds
    /// only what was already thrown away. Anything that could lose data is in no group at all.
    public static let defaultGroups: Set<Group> = [.caches, .trash, .rebuilds, .superseded]

    /// Groups with something in them, in the order they are shown.
    public let buckets: [Bucket]

    /// Measured items that stay freed but belong to no group: simulator
    /// data, virtual devices, anything only the user can judge, largest
    /// first. Each can be added to a clean-up by name and is never added
    /// otherwise — these are the ones where something is actually lost.
    public let optional: [Finding]

    /// What ``optional`` holds between them, so the headline is not mistaken
    /// for the whole.
    public let undecidedBytes: Int64

    /// The Trash was there but could not be read. Distinct from no Trash
    /// bucket at all: a missing Trash folder has no bucket either, and asking
    /// for access would not fix that.
    public let trashIsUnreadable: Bool

    private let findings: [Finding]

    public init(findings: [Finding]) {
        self.findings = findings

        func measured(_ list: [Finding]) -> [Finding] {
            list.filter { $0.total.reclaimable > 0 }
        }
        let caches = measured(DeletionPlan.Selection.selfRebuilding.offered(from: findings))
        let cacheKeys = Set(caches.map(\.target.key))
        let rebuilds = measured(DeletionPlan.Selection.includingRebuilds.offered(from: findings))
            .filter { !cacheKeys.contains($0.target.key) }
        // The Trash is offered whenever it can be read, even when it is
        // empty: caches are moved into it by this same clean-up, and without
        // the switch there would be no way to say "and then free the space".
        let trash = findings.filter { finding in
            guard finding.target.key == Catalog.trashKey, !finding.located.isEmpty else { return false }
            let paths = Set(finding.located.map(\.path))
            return !finding.gaps.contains { $0.reason == .permissionDenied && paths.contains($0.path) }
        }

        let leftovers = findings.filter { finding in
            guard case .leftover(_, let confidence, _, _) = finding.target.origin else { return false }
            return confidence == .likely && finding.total.reclaimable > 0
        }

        let superseded = measured(findings.filter { $0.target.isSuperseded && $0.target.openApp == nil })

        let all = [
            Bucket(group: .trash, findings: trash),
            Bucket(group: .caches, findings: caches),
            Bucket(group: .rebuilds, findings: rebuilds),
            Bucket(group: .superseded, findings: superseded),
            Bucket(group: .leftovers, findings: leftovers),
        ]
        self.buckets = all.filter { !$0.findings.isEmpty }
        self.trashIsUnreadable = findings.contains { finding in
            finding.target.key == Catalog.trashKey
                && finding.gaps.contains { $0.reason == .permissionDenied }
        }

        let grouped = Set(all.flatMap { $0.findings.map(\.target.key) })
        self.optional = findings
            .filter { finding in
                !finding.isAdviceOnly
                    && finding.total.reclaimable > 0
                    // Not a choice until its app is quit.
                    && finding.target.openApp == nil
                    // Bytes that return within minutes are not offered as a
                    // gain anywhere, and not here either.
                    && finding.target.refill.isWorthCounting
                    && finding.target.key != Catalog.trashKey
                    && !grouped.contains(finding.target.key)
            }
            .sorted { $0.total.reclaimable > $1.total.reclaimable }
        // Everything off by default: the items offered one by one, and the
        // leftovers group.
        self.undecidedBytes = optional.reduce(0) { $0 + $1.total.reclaimable }
            + leftovers.reduce(0) { $0 + $1.total.reclaimable }
    }

    /// Nothing to clean: no group holds anything. An empty Trash on its own
    /// is not something to offer.
    public var isEmpty: Bool { buckets.allSatisfy { $0.bytes == 0 } }

    public func bucket(_ group: Group) -> Bucket? {
        buckets.first { $0.group == group }
    }

    /// What the given groups, and the named optional items, hold between them.
    public func bytes(enabling groups: Set<Group>, including keys: Set<String> = []) -> Int64 {
        buckets.filter { groups.contains($0.group) }.reduce(0) { $0 + $1.bytes }
            + optional.filter { keys.contains($0.target.key) }.reduce(0) { $0 + $1.total.reclaimable }
    }

    // MARK: - Plans

    /// The two things a clean-up can do, kept as two plans because they are
    /// two different promises: one can be undone and one cannot.
    public struct Plans: Sendable {
        /// Caches, moved to the Trash.
        public var toTrash: DeletionPlan
        /// The Trash, emptied. `nil` when that group is off.
        public var emptyTrash: DeletionPlan?

        public init(toTrash: DeletionPlan, emptyTrash: DeletionPlan?) {
            self.toTrash = toTrash
            self.emptyTrash = emptyTrash
        }

        public var isEmpty: Bool {
            toTrash.isEmpty && (emptyTrash?.isEmpty ?? true)
        }

        public var emptiesTrash: Bool {
            !(emptyTrash?.isEmpty ?? true)
        }
    }

    /// Builds the plans for the given groups.
    ///
    /// The tier gate stays ``DeletionPlan/Selection``: groups can only narrow
    /// what a selection admits, so no switch here can reach an item a bulk
    /// clean-up is not allowed to touch. The Trash is the single exception, named
    /// by key, because emptying it is the one explicit request this makes.
    ///
    /// - Parameter keys: optional items to add, by catalog key. Only keys of
    ///   ``optional`` count: anything else is dropped, so this cannot be used
    ///   to reach a cache that refills in minutes, an advice-only item, or
    ///   the Trash.
    public func plans(enabling groups: Set<Group>, including keys: Set<String> = []) -> Plans {
        let cacheKeys = Set(bucket(.caches)?.findings.map(\.target.key) ?? [])

        var toTrash: DeletionPlan
        switch (groups.contains(.caches), groups.contains(.rebuilds)) {
        case (true, true):
            toTrash = DeletionPlan.build(from: findings, selecting: .includingRebuilds, mode: .trash)
        case (false, true):
            toTrash = DeletionPlan.build(from: findings, selecting: .includingRebuilds, mode: .trash, excluding: cacheKeys)
        case (true, false):
            toTrash = DeletionPlan.build(from: findings, selecting: .selfRebuilding, mode: .trash)
        case (false, false):
            toTrash = DeletionPlan(removals: [])
        }

        for group in [Group.superseded, .leftovers] where groups.contains(group) {
            guard let found = bucket(group) else { continue }
            let keys = Set(found.findings.map(\.target.key))
            let extra = DeletionPlan.build(from: findings, selecting: .keys(keys), mode: .trash)
            toTrash = DeletionPlan(removals: toTrash.removals + extra.removals)
        }

        let named = keys.intersection(optional.map(\.target.key))
        if !named.isEmpty {
            let extra = DeletionPlan.build(from: findings, selecting: .keys(named), mode: .trash)
            toTrash = DeletionPlan(removals: toTrash.removals + extra.removals)
        }

        // Planned even when the Trash is empty now, provided this run is
        // about to put something in it.
        let trashHoldsSomething = (bucket(.trash)?.bytes ?? 0) > 0
        let emptyTrash = groups.contains(.trash) && bucket(.trash) != nil && (trashHoldsSomething || !toTrash.isEmpty)
            ? DeletionPlan.build(
                from: findings,
                selecting: .keys([Catalog.trashKey]),
                mode: .permanent,
                includingEmpty: true
            )
            : nil

        return Plans(toTrash: toTrash, emptyTrash: emptyTrash)
    }
}
