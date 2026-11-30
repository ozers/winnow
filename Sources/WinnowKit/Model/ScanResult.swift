import Foundation

/// A size total that remembers how much of itself it is sure about.
///
/// A scan of a real Mac always hits places it cannot read: TCC-protected
/// folders, another user's home, a volume that cannot answer clone questions.
/// Reporting a single number in that situation invites the complaint every disk
/// tool collects — "it says 40 GB but I only got 3 GB back". Carrying the
/// uncertainty alongside the total lets the UI say which part it stands behind.
public struct ByteTotal: Sendable, Equatable {
    /// Bytes that would be freed immediately, summed from
    /// `ATTR_CMNEXT_PRIVATESIZE`.
    ///
    /// This is a **floor**, and deliberately so. `PRIVATESIZE` answers "what
    /// frees if *this one file* goes away", so two clones of the same 8 MB
    /// both report zero: deleting either alone frees nothing. Deleting both
    /// does free the 8 MB, but the sum still reads zero.
    ///
    /// Resolving that would need `ATTR_CMNEXT_CLONEID` to pair the clones up,
    /// and clone tracking is not active on a stock boot volume — see
    /// ``VolumeSpace/tracksClones``. Given the choice between understating and
    /// overstating, Winnow understates: a tool that promises 40 GB and
    /// delivers 3 GB is the thing this project exists to avoid.
    public var reclaimable: Int64 = 0
    /// Bytes occupied on disk, counting shared blocks once per file. Sums of
    /// this across clones overstate the truth; kept to explain the gap.
    public var allocated: Int64 = 0
    /// Bytes the files claim to be. Overstates sparse files wildly.
    public var logical: Int64 = 0

    /// Bytes inside ``allocated`` whose clone-aware figure the volume refused
    /// to supply, so ``reclaimable`` is an underestimate by up to this much.
    public var unverifiedBytes: Int64 = 0

    public var fileCount: Int = 0
    public var directoryCount: Int = 0

    /// Bytes skipped because another hard link to the same inode was already
    /// counted. Deleting one of several links frees nothing, so these bytes are
    /// deliberately absent from the totals.
    public var hardLinkedBytes: Int64 = 0

    public init() {}

    public static func + (lhs: ByteTotal, rhs: ByteTotal) -> ByteTotal {
        var out = lhs
        out.reclaimable += rhs.reclaimable
        out.allocated += rhs.allocated
        out.logical += rhs.logical
        out.unverifiedBytes += rhs.unverifiedBytes
        out.fileCount += rhs.fileCount
        out.directoryCount += rhs.directoryCount
        out.hardLinkedBytes += rhs.hardLinkedBytes
        return out
    }

    public static func += (lhs: inout ByteTotal, rhs: ByteTotal) {
        lhs = lhs + rhs
    }

    /// Removes `rhs` from `lhs`, clamped at zero.
    ///
    /// Used to take a nested target's bytes out of the enclosing one, so the
    /// same bytes are not reported twice. Clamping matters because the two
    /// measurements are taken moments apart and a cache can grow in between;
    /// a negative total would be worse than a slightly stale one.
    public static func - (lhs: ByteTotal, rhs: ByteTotal) -> ByteTotal {
        var out = lhs
        out.reclaimable = max(0, out.reclaimable - rhs.reclaimable)
        out.allocated = max(0, out.allocated - rhs.allocated)
        out.logical = max(0, out.logical - rhs.logical)
        out.unverifiedBytes = max(0, out.unverifiedBytes - rhs.unverifiedBytes)
        out.fileCount = max(0, out.fileCount - rhs.fileCount)
        out.directoryCount = max(0, out.directoryCount - rhs.directoryCount)
        out.hardLinkedBytes = max(0, out.hardLinkedBytes - rhs.hardLinkedBytes)
        return out
    }

    /// True when every byte counted came with a clone-aware figure. Note that
    /// even then ``reclaimable`` is a floor, for the reason documented on it.
    public var hasCompleteCloneData: Bool { unverifiedBytes == 0 }
}

/// A place the scan could not look into, and why.
///
/// Surfaced rather than swallowed: an unreadable folder is the difference
/// between "you have 12 GB of junk" and "you have at least 12 GB of junk".
public struct Gap: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        /// Needs Full Disk Access, or belongs to another user.
        case permissionDenied
        /// Deleted or unmounted while the scan was running.
        case vanished
        /// Deliberately not entered — see ``ProtectedPaths``.
        case excluded(String)
        case other(errno: Int32)
    }

    public var path: String
    public var reason: Reason

    public init(path: String, reason: Reason) {
        self.path = path
        self.reason = reason
    }
}

/// One directory in the scanned tree, with its subtree total.
public struct ScanNode: Sendable {
    public var path: String
    public var name: String
    /// Total for this directory and everything beneath it.
    public var total: ByteTotal
    /// Immediate children, present only down to the scanner's retained depth.
    public var children: [ScanNode]

    public init(path: String, name: String, total: ByteTotal, children: [ScanNode] = []) {
        self.path = path
        self.name = name
        self.total = total
        self.children = children
    }
}

public struct ScanResult: Sendable {
    public var root: ScanNode
    public var gaps: [Gap]
    public var duration: TimeInterval

    public init(root: ScanNode, gaps: [Gap], duration: TimeInterval) {
        self.root = root
        self.gaps = gaps
        self.duration = duration
    }

    public var total: ByteTotal { root.total }

    /// Gaps that the user can actually fix, which is the only kind worth
    /// nagging them about.
    public var actionableGaps: [Gap] {
        gaps.filter { $0.reason == .permissionDenied }
    }

    /// True when the scan could not get into the directory it was pointed at.
    ///
    /// Worth its own flag because the totals are then zero, and a zero is the
    /// most confidently wrong thing a disk tool can print. "Nothing here" and
    /// "I was not allowed to look" have to read differently.
    public var rootWasUnreadable: Bool {
        gaps.contains { $0.path == root.path && $0.reason == .permissionDenied }
    }
}
