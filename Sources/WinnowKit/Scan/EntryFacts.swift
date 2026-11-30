import Foundation

/// What the file system tells us about one directory entry.
///
/// Three different sizes live here on purpose, because on APFS they routinely
/// disagree and every tool that reports only one of them is lying to the user:
///
/// - ``logicalSize`` is what the file claims to be. A sparse 64 GB `Docker.raw`
///   reports 64 GB here while occupying 3 GB on disk.
/// - ``allocatedSize`` is what the file occupies on disk. Still misleading,
///   because a clone (a Finder duplicate, `cp -c`, an APFS snapshot) reports the
///   full allocation in *every* copy, so summing it double-counts shared blocks.
/// - ``reclaimableSize`` is what you actually get back. Sourced from
///   `ATTR_CMNEXT_PRIVATESIZE`, documented by `getattrlist(2)` as "the number of
///   bytes that are not trapped inside a clone or snapshot, and which would be
///   freed immediately if the file were deleted."
///
/// Winnow reports ``reclaimableSize`` as the headline number. The other two are
/// kept so the UI can explain a gap instead of hiding it.
public struct EntryFacts: Sendable {
    public var name: String
    public var kind: Kind
    public var fileID: UInt64
    public var linkCount: UInt32
    public var logicalSize: Int64
    public var allocatedSize: Int64
    public var reclaimableSize: Int64
    public var modified: Date

    /// Attributes the volume refused to supply. A volume without
    /// `VOL_CAP_FMT_CLONE_MAPPING` cannot answer `PRIVATESIZE`, and pretending
    /// otherwise would turn a zero into a confident lie.
    public var missing: Missing

    public enum Kind: Sendable, Equatable {
        case file
        case directory
        case symlink
        case other
    }

    public struct Missing: OptionSet, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let reclaimable = Missing(rawValue: 1 << 0)
        public static let allocated = Missing(rawValue: 1 << 1)
        public static let logical = Missing(rawValue: 1 << 2)
    }

    /// The most trustworthy on-disk figure available for this entry.
    ///
    /// Prefers the clone-aware number; falls back to allocation, then to the
    /// logical length. `exact` says whether the caller is getting the real
    /// answer or the best guess, so a total built from these can be labelled
    /// honestly.
    public var bestOnDisk: (bytes: Int64, exact: Bool) {
        if !missing.contains(.reclaimable) { return (reclaimableSize, true) }
        if !missing.contains(.allocated) { return (allocatedSize, false) }
        return (logicalSize, false)
    }
}
