import Foundation

/// Reads a directory with `getattrlistbulk(2)`, pulling every size we need in
/// one syscall per batch instead of one `stat` per file.
///
/// The win is not only syscall count. `FSOPT_ATTR_CMN_EXTENDED` lets the bulk
/// call return `ATTR_CMNEXT_PRIVATESIZE`, so the clone-aware number arrives on
/// the same fast path as the name. Fetching it per file afterwards would cost
/// an extra syscall for every entry on the disk.
public struct BulkEnumerator: Sendable {

    /// `ATTR_BIT_MAP_COUNT`: the number of attribute groups in `attrlist`.
    private static let bitmapCount: UInt16 = 5

    /// Requested attributes. Order matters: the kernel packs values in
    /// ascending bit order within each group, groups in declaration order, so
    /// the decoder below walks them in exactly this sequence.
    private static let commonAttrs: attrgroup_t =
        attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        | attrgroup_t(ATTR_CMN_NAME)
        | attrgroup_t(ATTR_CMN_OBJTYPE)
        | attrgroup_t(ATTR_CMN_MODTIME)
        | attrgroup_t(ATTR_CMN_FILEID)

    private static let fileAttrs: attrgroup_t =
        attrgroup_t(ATTR_FILE_LINKCOUNT)
        | attrgroup_t(ATTR_FILE_ALLOCSIZE)
        | attrgroup_t(ATTR_FILE_DATALENGTH)

    /// Reinterpreted as extended common attributes by `FSOPT_ATTR_CMN_EXTENDED`.
    private static let forkAttrs: attrgroup_t = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)

    /// `FSOPT_PACK_INVAL_ATTRS` makes the layout fixed: attributes the object
    /// cannot answer (allocation size on a directory, private size on a volume
    /// without clone mapping) still occupy their slot, zero-filled. Without it
    /// the decoder would have to compute offsets from the returned-attrs mask
    /// on every entry, which is where hand-rolled attrlist parsers usually go
    /// wrong. The mask is still consulted — to mark those values untrustworthy
    /// rather than to find them.
    private static let options: UInt64 =
        UInt64(FSOPT_PACK_INVAL_ATTRS) | UInt64(FSOPT_ATTR_CMN_EXTENDED)

    private let bufferSize: Int

    public init(bufferSize: Int = 256 * 1024) {
        self.bufferSize = bufferSize
    }

    public enum Failure: Error, Sendable {
        /// The directory could not be opened. `errno` is kept so the caller can
        /// tell "permission denied, ask for Full Disk Access" apart from
        /// "vanished while we were walking".
        case cannotOpen(path: String, errno: Int32)
        case enumerationFailed(path: String, errno: Int32)
    }

    /// Calls `body` once per entry in `path`. Does not recurse and does not
    /// follow symlinks.
    public func enumerate(
        path: String,
        _ body: (EntryFacts) throws -> Void
    ) throws {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw Failure.cannotOpen(path: path, errno: errno)
        }
        defer { close(fd) }

        var request = attrlist()
        request.bitmapcount = Self.bitmapCount
        request.commonattr = Self.commonAttrs
        request.fileattr = Self.fileAttrs
        request.forkattr = Self.forkAttrs

        let buffer = UnsafeMutableRawPointer.allocate(
            byteCount: bufferSize,
            alignment: 8
        )
        defer { buffer.deallocate() }

        while true {
            let returned = withUnsafeMutablePointer(to: &request) { req in
                getattrlistbulk(fd, req, buffer, bufferSize, Self.options)
            }
            if returned == 0 { return }
            if returned < 0 {
                throw Failure.enumerationFailed(path: path, errno: errno)
            }

            var cursor = buffer
            for _ in 0..<returned {
                let entryLength = Int(cursor.loadUnaligned(as: UInt32.self))
                if let facts = Self.decode(entry: cursor) {
                    try body(facts)
                }
                cursor = cursor.advanced(by: entryLength)
            }
        }
    }

    /// Decodes one packed entry.
    ///
    /// Values are written back to back with no alignment padding, so every read
    /// goes through `loadUnaligned`. An aligned load here would be undefined
    /// behaviour that happens to work until a name length shifts the offsets.
    private static func decode(entry: UnsafeRawPointer) -> EntryFacts? {
        // Skip the leading u_int32_t entry length.
        var offset = 4

        func take<T>(_ type: T.Type) -> T {
            let value = entry.loadUnaligned(fromByteOffset: offset, as: type)
            offset += MemoryLayout<T>.size
            return value
        }

        let returnedAttrs = take(attribute_set_t.self)

        // ATTR_CMN_NAME: an attrreference_t whose data offset is relative to
        // the start of the reference itself, not to the entry.
        let nameReferenceOffset = offset
        let nameDataOffset = take(Int32.self)
        let nameLength = take(UInt32.self)
        guard nameLength > 0 else { return nil }
        let namePointer = entry
            .advanced(by: nameReferenceOffset + Int(nameDataOffset))
            .assumingMemoryBound(to: CChar.self)
        let name = String(cString: namePointer)
        guard name != "." && name != ".." else { return nil }

        let objType = take(fsobj_type_t.self)
        let modified = take(timespec.self)
        let fileID = take(UInt64.self)
        let linkCount = take(UInt32.self)
        let allocatedSize = take(Int64.self)
        let logicalSize = take(Int64.self)
        let reclaimableSize = take(Int64.self)

        var missing: EntryFacts.Missing = []
        if returnedAttrs.forkattr & attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) == 0 {
            missing.insert(.reclaimable)
        }
        if returnedAttrs.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) == 0 {
            missing.insert(.allocated)
        }
        if returnedAttrs.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) == 0 {
            missing.insert(.logical)
        }

        // `fsobj_type_t` is a bare UInt32; the VREG/VDIR/VLNK names import as
        // cases of the `vtype` enum, so the raw value has to be lifted first.
        let kind: EntryFacts.Kind
        switch vtype(rawValue: objType) {
        case VREG: kind = .file
        case VDIR: kind = .directory
        case VLNK: kind = .symlink
        default: kind = .other
        }

        return EntryFacts(
            name: name,
            kind: kind,
            fileID: fileID,
            linkCount: linkCount,
            logicalSize: logicalSize,
            allocatedSize: allocatedSize,
            reclaimableSize: reclaimableSize,
            modified: Date(timeIntervalSince1970: Double(modified.tv_sec)),
            missing: missing
        )
    }
}
