import Foundation

/// Free space as macOS actually means it.
///
/// "Free space" is three different numbers on APFS and the gap between them is
/// the single most common source of "I deleted 20 GB and nothing happened":
///
/// - ``strictlyFree`` is space available right now, today, with no help.
/// - ``availableForImportantUsage`` is what Finder shows. It includes space
///   macOS believes it could purge on demand — local Time Machine snapshots,
///   cached iCloud files — and is therefore larger, sometimes by a lot.
/// - ``purgeable`` is the difference, i.e. space that exists only if macOS
///   agrees to let go of it. Deleting files does not shrink this; it is
///   reported so the user can see why their math did not work.
public struct VolumeSpace: Sendable, Equatable {
    public var total: Int64
    public var strictlyFree: Int64
    public var availableForImportantUsage: Int64
    public var volumeName: String
    public var isAPFS: Bool

    /// Whether the volume advertises `VOL_CAP_FMT_CLONE_MAPPING`, i.e. full
    /// clone tracking via `ATTR_CMNEXT_CLONEID` and `ATTR_CMNEXT_CLONE_REFCNT`.
    ///
    /// Measured on a stock macOS 26 boot volume this bit is *valid but not
    /// active*, while `ATTR_CMNEXT_PRIVATESIZE` still answers correctly. The
    /// two are separate features, so this must never be used to decide whether
    /// the reclaim figure is trustworthy — that is decided per entry, from the
    /// returned-attributes mask, in ``EntryFacts/missing``.
    ///
    /// What it does affect: without clone tracking, Winnow cannot tell that two
    /// files are clones *of each other*, and so cannot work out that deleting
    /// both of them together frees the shared blocks. See ``ByteTotal`` for why
    /// that makes every total a floor.
    public var tracksClones: Bool

    public var used: Int64 { total - strictlyFree }
    public var purgeable: Int64 { max(0, availableForImportantUsage - strictlyFree) }

    public static func of(path: String) throws -> VolumeSpace {
        let url = URL(fileURLWithPath: path)
        let values = try url.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeNameKey,
        ])

        var fsStats = statfs()
        let isAPFS: Bool
        if statfs(path, &fsStats) == 0 {
            let name = withUnsafeBytes(of: fsStats.f_fstypename) { raw in
                String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
            }
            isAPFS = name == "apfs"
        } else {
            isAPFS = false
        }

        return VolumeSpace(
            total: Int64(values.volumeTotalCapacity ?? 0),
            strictlyFree: Int64(values.volumeAvailableCapacity ?? 0),
            availableForImportantUsage: values.volumeAvailableCapacityForImportantUsage ?? 0,
            volumeName: values.volumeName ?? "(unnamed)",
            isAPFS: isAPFS,
            tracksClones: cloneTrackingActive(path: path)
        )
    }

    /// Asks the volume whether full clone tracking is active.
    private static func cloneTrackingActive(path: String) -> Bool {
        var request = attrlist()
        request.bitmapcount = 5
        request.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_CAPABILITIES)

        struct CapabilitiesBuffer {
            var length: UInt32 = 0
            var capabilities: vol_capabilities_attr_t = vol_capabilities_attr_t()
        }
        var buffer = CapabilitiesBuffer()

        let result = withUnsafeMutablePointer(to: &request) { req in
            withUnsafeMutablePointer(to: &buffer) { buf in
                getattrlist(path, req, buf, MemoryLayout<CapabilitiesBuffer>.size, 0)
            }
        }
        guard result == 0 else { return false }

        // vol_capabilities_set_t imports as a 4-tuple, so the format slot
        // (VOL_CAPABILITIES_FORMAT, which is index 0) is reached with .0
        // rather than a subscript.
        let valid = buffer.capabilities.valid.0
        let active = buffer.capabilities.capabilities.0
        let bit = attrgroup_t(VOL_CAP_FMT_CLONE_MAPPING)
        return (valid & bit) != 0 && (active & bit) != 0
    }
}
