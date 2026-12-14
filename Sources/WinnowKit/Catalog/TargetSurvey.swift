import Foundation

/// A measured target: what it is, what it costs you, and what it would free.
public struct Finding: Sendable, Identifiable {
    public var id: String { target.key }

    public var target: Target
    /// Paths that exist, each with its own total, so the UI can show a target
    /// that lives in several places without collapsing it to one line.
    public var located: [(path: String, total: ByteTotal)]
    public var gaps: [Gap]
    /// Each path's total exactly as scanned, before ``TargetSurvey`` takes out
    /// the bytes a nested target already accounts for. A path that does not
    /// exist is here at zero, which is a true reading; a path macOS would not
    /// let the scan open is absent, because its size is unknown, and so is one
    /// on another disk, because nothing here cleans it.
    ///
    /// ``RefillLedger`` compares against this rather than ``located``: the
    /// baseline it recorded after a clean-up was a raw scan too, and two readings
    /// only mean something side by side if they came from the same instrument.
    public var asScanned: [String: ByteTotal] = [:]
    /// Paths that exist on a disk other than the home folder's.
    ///
    /// Kept out of ``located``, and so out of every total and every plan: the
    /// free space Winnow reports is this Mac's, and something trashed on an
    /// external disk goes to that disk's own Trash, which Winnow does not
    /// empty. Counting it promised space that no clean-up here could free.
    public var elsewhere: [ElsewhereLocation] = []

    public var total: ByteTotal {
        located.reduce(into: ByteTotal()) { $0 += $1.total }
    }

    /// True when the target describes something only a tool's own command can
    /// safely remove, so there is nothing for Winnow to delete.
    public var isAdviceOnly: Bool { target.paths.isEmpty }
}

/// A catalog path that lives on another disk: measured, shown, never offered.
public struct ElsewhereLocation: Sendable, Equatable {
    public var path: String
    public var total: ByteTotal
    /// The disk's name, as Finder shows it.
    public var disk: String
}

extension Collection where Element == Finding {
    /// What sits on other disks, as one sentence fragment: "1,79 GB on
    /// KIOXIA". `nil` when there is nothing worth saying.
    public func elsewhereSummary(atLeast floor: Int64 = 0) -> String? {
        let locations = flatMap(\.elsewhere)
        let bytes = locations.reduce(0) { $0 + $1.total.reclaimable }
        guard bytes > 0, bytes >= floor else { return nil }
        let disks = Set(locations.filter { $0.total.reclaimable > 0 }.map(\.disk)).sorted()
        return "\(ByteFormat.string(bytes)) on \(disks.joined(separator: ", "))"
    }
}

/// Measures the catalog against this machine.
public struct TargetSurvey: Sendable {
    private let scanner: DiskScanner
    /// The device the home folder is on, whose Trash is the one Winnow
    /// empties. `nil` if it could not be read; then nothing is set aside.
    private let homeDevice: Int32?

    public init(scanner: DiskScanner = DiskScanner()) {
        self.init(scanner: scanner, homeDevice: Self.device(of: NSHomeDirectory()))
    }

    /// For tests, which have no second disk to put a fixture on.
    init(scanner: DiskScanner = DiskScanner(), homeDevice: Int32?) {
        self.scanner = scanner
        self.homeDevice = homeDevice
    }

    /// Compared by device rather than by a `/Volumes` prefix: a folder linked
    /// from the home folder to an external disk has a home path and is not there.
    private static func device(of path: String) -> Int32? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_dev : nil
    }

    private static func diskName(of path: String) -> String {
        let name = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeNameKey]).volumeName
        return name ?? "another disk"
    }

    public func run(
        targets: [Target] = Catalog.targets,
        progress: (@Sendable (Target) -> Void)? = nil
    ) -> [Finding] {
        var findings: [Finding] = []
        for target in targets {
            progress?(target)
            findings.append(measure(target, among: targets))
        }
        return Self.removingOverlap(in: findings)
            .sorted { $0.total.reclaimable > $1.total.reclaimable }
    }

    /// Stops one path listed by two targets being counted twice.
    ///
    /// Nesting is handled earlier, in ``measure(_:among:)``: a container is
    /// measured without the entries that belong to other targets, because
    /// that is exactly what cleaning it takes. What is left here is the exact
    /// duplicate — the same path named by two targets — which keeps its bytes
    /// in the first and contributes nothing to the second.
    static func removingOverlap(in findings: [Finding]) -> [Finding] {
        var adjusted = findings
        var claimed: Set<String> = []
        for (f, finding) in findings.enumerated() {
            for (l, entry) in finding.located.enumerated() where !claimed.insert(entry.path).inserted {
                adjusted[f].located[l].total = ByteTotal()
            }
            for (e, entry) in finding.elsewhere.enumerated() where !claimed.insert(entry.path).inserted {
                adjusted[f].elsewhere[e].total = ByteTotal()
            }
        }
        return adjusted
    }

    /// Measures `target`'s own bytes: each path, less the entries in it that
    /// other targets in `catalog` own. See ``CatalogAccess/heldBack(under:in:excluding:)``.
    public func measure(_ target: Target, among catalog: [Target] = Catalog.targets) -> Finding {
        var located: [(path: String, total: ByteTotal)] = []
        var gaps: [Gap] = []
        var asScanned: [String: ByteTotal] = [:]
        var elsewhere: [ElsewhereLocation] = []

        for pattern in target.paths {
            for path in Self.expand(pattern) {
                guard FileManager.default.fileExists(atPath: path) else {
                    asScanned[path] = ByteTotal()
                    continue
                }
                // Belt and braces: a catalog entry is not permitted to point at
                // something the floor protects, and we check here rather than
                // trusting the table to stay correct.
                if ProtectedPaths.isDeletionBlocked(path) && !CatalogAccess.isPermittedException(path) {
                    gaps.append(Gap(path: path, reason: .excluded("protected path")))
                    continue
                }
                let held = target.preservesContainer
                    ? CatalogAccess.heldBack(under: path, in: catalog, excluding: target.key)
                    : []
                let own = Self.ownShare(of: scanner.scan(root: path, options: .init(retainDepth: 1)), holdingBack: held)
                gaps.append(contentsOf: own.gaps)
                if let homeDevice, let device = Self.device(of: path), device != homeDevice {
                    elsewhere.append(ElsewhereLocation(path: path, total: own.total, disk: Self.diskName(of: path)))
                    continue
                }
                located.append((path, own.total))
                if !own.unreadable {
                    asScanned[path] = own.total
                }
            }
        }

        return Finding(target: target, located: located, gaps: gaps, asScanned: asScanned, elsewhere: elsewhere)
    }

    /// One path of one target, measured the way ``measure(_:among:)``
    /// measures it: zero when it is not there, `nil` when it could not be read.
    public static func scanAsSurveyed(
        _ path: String,
        for key: String,
        in catalog: [Target] = Catalog.targets
    ) -> ByteTotal? {
        guard FileManager.default.fileExists(atPath: path) else { return ByteTotal() }
        let preserves = catalog.first { $0.key == key }?.preservesContainer ?? true
        let held = preserves ? CatalogAccess.heldBack(under: path, in: catalog, excluding: key) : []
        let own = ownShare(of: DiskScanner().scan(root: path, options: .init(retainDepth: 1)), holdingBack: held)
        return own.unreadable ? nil : own.total
    }

    /// A scan's total less the top-level entries another target owns, and its
    /// gaps less the ones inside them: those are the other target's to report.
    ///
    /// The scanner keeps directories as children and folds files into the
    /// parent, so a held name that is a file would not be subtracted, and the
    /// figure would overstate. Every nested path in today's catalog names a
    /// tool's cache directory.
    static func ownShare(of result: ScanResult, holdingBack held: Set<String>) -> (total: ByteTotal, gaps: [Gap], unreadable: Bool) {
        guard !held.isEmpty else { return (result.total, result.gaps, result.rootWasUnreadable) }
        var total = result.total
        var heldPaths: [String] = []
        for child in result.root.children where held.contains(child.name) {
            total = total - child.total
            heldPaths.append(child.path)
        }
        let gaps = result.gaps.filter { gap in
            !heldPaths.contains { gap.path == $0 || gap.path.hasPrefix($0 + "/") }
        }
        return (total, gaps, result.rootWasUnreadable)
    }

    /// `~/Library/Application Support` is on the never-delete floor, but a few
    /// cache subfolders inside it are legitimately cleanable. Those are allowed
    /// through by exact prefix and nothing else — the exception list cannot be
    /// widened by a catalog entry.
    private static let cacheExceptions: [String] = [
        "~/Library/Application Support/Adobe/Common/Media Cache Files",
        "~/Library/Application Support/Adobe/Common/Media Cache",
        "~/Library/Application Support/Google/Chrome/OptGuideOnDeviceModel",
        "~/Library/Application Support/Google/GoogleUpdater/crx_cache",
        "~/Library/Application Support/Claude/vm_bundles",
    ] + Catalog.editorsBuiltOnVSCode.flatMap { editor in
        Catalog.editorCacheFolders.map { "~/Library/Application Support/\(editor)/\($0)" }
    }

    static func isCacheException(_ path: String) -> Bool {
        cacheExceptions.contains { ProtectedPaths.expand($0) == path }
    }

    /// Expands `~` and at most one `*` component. Anything beyond that is
    /// refused rather than interpreted, so no rule can broaden its own scope by
    /// getting clever with a pattern.
    static func expand(_ pattern: String) -> [String] {
        let full = ProtectedPaths.expand(pattern)
        // An unresolvable pattern ($FLUTTER_ROOT with no Flutter installed)
        // names nothing, not the empty path.
        guard !full.isEmpty else { return [] }
        let components = full.split(separator: "/", omittingEmptySubsequences: false)
        let starCount = components.filter { $0 == "*" }.count
        guard starCount > 0 else { return [full] }
        guard starCount == 1, let starIndex = components.firstIndex(of: "*") else { return [] }

        let prefix = components[..<starIndex].joined(separator: "/")
        let suffix = components[(starIndex + 1)...].joined(separator: "/")
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: prefix) else {
            return []
        }
        return entries.sorted().map { entry in
            suffix.isEmpty ? "\(prefix)/\(entry)" : "\(prefix)/\(entry)/\(suffix)"
        }
    }
}
