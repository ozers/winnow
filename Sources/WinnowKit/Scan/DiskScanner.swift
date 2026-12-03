import Foundation

/// Walks a directory tree and totals it honestly.
///
/// Strategy is a shared work queue of directories drained by a fixed pool of
/// workers. Each worker handles one directory without recursing, totals the
/// files directly inside it, and pushes the subdirectories back onto the queue.
/// Roll-up happens once at the end, single-threaded and cheap, because there
/// are orders of magnitude fewer directories than files.
///
/// The alternative — recursing in parallel — makes the tree shape decide the
/// parallelism, and on a Mac that means one thread gets `~/Library` and the
/// others finish early and idle.
public final class DiskScanner: Sendable {

    public struct Options: Sendable {
        /// How many levels of the tree to keep in the result. Totals are exact
        /// at every depth; this only controls how much detail survives for the
        /// UI, so a full-disk scan does not hand back a million nodes.
        public var retainDepth: Int
        public var workerCount: Int
        /// Directories not entered in this scan, on top of the ones no scan
        /// enters. Each is reported as a gap, so it is visibly unmeasured
        /// rather than silently zero.
        public var skipping: [String: String]

        public init(
            retainDepth: Int = 3,
            workerCount: Int = max(2, ProcessInfo.processInfo.activeProcessorCount),
            skipping: [String: String] = [:]
        ) {
            self.retainDepth = retainDepth
            self.workerCount = workerCount
            self.skipping = skipping
        }
    }

    public struct Progress: Sendable {
        public var directoriesScanned: Int
        public var filesScanned: Int
        public var currentPath: String
    }

    private let enumerator: BulkEnumerator

    /// A root that is a single file, such as a launch agent's property list,
    /// measured as one entry of its folder, the same way the walk measures a
    /// file inside a folder. nil when the root is not a regular file.
    private static func scanFile(_ path: String, started: Date) -> ScanResult? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        var total = ByteTotal()
        var found = false
        do {
            try BulkEnumerator().enumerate(path: parent) { facts in
                guard facts.name == name, facts.kind == .file else { return }
                found = true
                total.fileCount = 1
                total.logical = facts.logicalSize
                // Another hard link keeps the data: removing this one frees
                // nothing.
                guard facts.linkCount <= 1 else { return }
                total.reclaimable = facts.reclaimableSize
                total.allocated = facts.allocatedSize
                if !facts.bestOnDisk.exact { total.unverifiedBytes = facts.allocatedSize }
            }
        } catch {
            let gap = Gap(path: path, reason: (error as? BulkEnumerator.Failure).map(reason(for:)) ?? .other(errno: EIO))
            return ScanResult(root: ScanNode(path: path, name: name, total: ByteTotal()), gaps: [gap], duration: Date().timeIntervalSince(started))
        }
        guard found else {
            return ScanResult(root: ScanNode(path: path, name: name, total: ByteTotal()), gaps: [Gap(path: path, reason: .vanished)], duration: Date().timeIntervalSince(started))
        }
        return ScanResult(root: ScanNode(path: path, name: name, total: total), gaps: [], duration: Date().timeIntervalSince(started))
    }

    public init(enumerator: BulkEnumerator = BulkEnumerator()) {
        self.enumerator = enumerator
    }

    public func scan(
        root: String,
        options: Options = Options(),
        progress: (@Sendable (Progress) -> Void)? = nil
    ) -> ScanResult {
        let started = Date()
        let rootPath = (root as NSString).standardizingPath
        if let single = Self.scanFile(rootPath, started: started) { return single }
        let state = ScanState()
        state.push(rootPath)

        // Workers finish only when the queue is empty *and* nobody is still
        // producing work. A plain "queue is empty" check exits while another
        // worker is mid-directory, about to push its children.
        DispatchQueue.concurrentPerform(iterations: options.workerCount) { _ in
            while let path = state.claim() {
                self.process(path: path, state: state, skipping: options.skipping, progress: progress)
                state.release()
            }
        }

        let root = rollUp(path: rootPath, state: state, depth: 0, retainDepth: options.retainDepth)
        return ScanResult(
            root: root,
            gaps: state.takeGaps(),
            duration: Date().timeIntervalSince(started)
        )
    }

    private func process(
        path: String,
        state: ScanState,
        skipping: [String: String] = [:],
        progress: (@Sendable (Progress) -> Void)?
    ) {
        var own = ByteTotal()
        var children: [String] = []
        var hardLinkCandidates: [(inode: UInt64, bytes: Int64)] = []

        do {
            try enumerator.enumerate(path: path) { facts in
                let childPath = path == "/" ? "/" + facts.name : path + "/" + facts.name

                switch facts.kind {
                case .directory:
                    if ProtectedPaths.isTraversalBlocked(childPath) {
                        state.addGap(Gap(path: childPath, reason: .excluded("mount point or synthetic tree")))
                    } else if let why = skipping[childPath] {
                        state.addGap(Gap(path: childPath, reason: .excluded(why)))
                    } else {
                        children.append(childPath)
                    }
                    own.directoryCount += 1

                case .file:
                    own.fileCount += 1
                    let onDisk = facts.bestOnDisk

                    // A file with several hard links frees nothing when one
                    // link goes away, so its bytes are counted once across the
                    // whole scan — decided globally, below, not here.
                    if facts.linkCount > 1 {
                        hardLinkCandidates.append((facts.fileID, onDisk.bytes))
                        own.logical += facts.logicalSize
                        return
                    }

                    own.reclaimable += facts.reclaimableSize
                    own.allocated += facts.allocatedSize
                    own.logical += facts.logicalSize
                    if !onDisk.exact {
                        own.unverifiedBytes += facts.allocatedSize
                    }

                case .symlink, .other:
                    own.fileCount += 1
                }
            }
        } catch let failure as BulkEnumerator.Failure {
            state.addGap(Gap(path: path, reason: Self.reason(for: failure)))
        } catch {
            state.addGap(Gap(path: path, reason: .other(errno: 0)))
        }

        if !hardLinkCandidates.isEmpty {
            let counted = state.claimInodes(hardLinkCandidates)
            own.reclaimable += counted.counted
            own.allocated += counted.counted
            own.hardLinkedBytes += counted.skipped
        }

        state.record(path: path, own: own, children: children)
        for child in children { state.push(child) }

        if let progress {
            let snapshot = state.progressSnapshot(currentPath: path)
            progress(snapshot)
        }
    }

    private static func reason(for failure: BulkEnumerator.Failure) -> Gap.Reason {
        let code: Int32
        switch failure {
        case .cannotOpen(_, let e), .enumerationFailed(_, let e): code = e
        }
        switch code {
        case EACCES, EPERM: return .permissionDenied
        case ENOENT, ENOTDIR: return .vanished
        case ELOOP: return .excluded("symlink")
        default: return .other(errno: code)
        }
    }

    /// Folds per-directory totals up the tree. Nodes deeper than `retainDepth`
    /// still contribute their bytes; they just stop being kept as nodes.
    private func rollUp(
        path: String,
        state: ScanState,
        depth: Int,
        retainDepth: Int
    ) -> ScanNode {
        let entry = state.entry(for: path)
        var total = entry.own
        var kept: [ScanNode] = []

        for child in entry.children {
            let node = rollUp(path: child, state: state, depth: depth + 1, retainDepth: retainDepth)
            total += node.total
            if depth < retainDepth { kept.append(node) }
        }

        kept.sort { $0.total.reclaimable > $1.total.reclaimable }
        return ScanNode(
            path: path,
            name: (path as NSString).lastPathComponent,
            total: total,
            children: kept
        )
    }
}

/// Shared mutable scan state.
///
/// One lock guards everything. Finer-grained locking was measured against
/// nothing and would be guesswork; the workers spend their time in syscalls,
/// not here.
private final class ScanState: @unchecked Sendable {
    struct Entry {
        var own = ByteTotal()
        var children: [String] = []
    }

    private let condition = NSCondition()
    private var queue: [String] = []
    private var activeWorkers = 0
    private var entries: [String: Entry] = [:]
    private var gaps: [Gap] = []
    private var countedInodes: Set<UInt64> = []
    private var directoriesScanned = 0
    private var filesScanned = 0

    func push(_ path: String) {
        condition.lock()
        queue.append(path)
        condition.signal()
        condition.unlock()
    }

    /// Takes the next directory, or returns nil once the queue is drained and
    /// no worker is still able to add to it.
    func claim() -> String? {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if let path = queue.popLast() {
                activeWorkers += 1
                return path
            }
            if activeWorkers == 0 { return nil }
            condition.wait()
        }
    }

    func release() {
        condition.lock()
        activeWorkers -= 1
        if activeWorkers == 0 && queue.isEmpty {
            condition.broadcast()
        }
        condition.unlock()
    }

    func record(path: String, own: ByteTotal, children: [String]) {
        condition.lock()
        entries[path] = Entry(own: own, children: children)
        directoriesScanned += 1
        filesScanned += own.fileCount
        condition.unlock()
    }

    /// Decides, across the whole scan, which hard-linked inodes get their bytes
    /// counted. First directory to see an inode wins; later links contribute
    /// nothing, which matches what deleting them would actually free.
    func claimInodes(_ candidates: [(inode: UInt64, bytes: Int64)]) -> (counted: Int64, skipped: Int64) {
        condition.lock()
        defer { condition.unlock() }
        var counted: Int64 = 0
        var skipped: Int64 = 0
        for candidate in candidates {
            if countedInodes.insert(candidate.inode).inserted {
                counted += candidate.bytes
            } else {
                skipped += candidate.bytes
            }
        }
        return (counted, skipped)
    }

    func addGap(_ gap: Gap) {
        condition.lock()
        gaps.append(gap)
        condition.unlock()
    }

    func takeGaps() -> [Gap] {
        condition.lock()
        defer { condition.unlock() }
        return gaps
    }

    func entry(for path: String) -> Entry {
        condition.lock()
        defer { condition.unlock() }
        return entries[path] ?? Entry()
    }

    func progressSnapshot(currentPath: String) -> DiskScanner.Progress {
        condition.lock()
        defer { condition.unlock() }
        return DiskScanner.Progress(
            directoriesScanned: directoriesScanned,
            filesScanned: filesScanned,
            currentPath: currentPath
        )
    }
}
