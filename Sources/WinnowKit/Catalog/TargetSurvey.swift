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
    /// let the scan open is absent, because its size is unknown.
    ///
    /// ``RefillLedger`` compares against this rather than ``located``: the
    /// baseline it recorded after a clean-up was a raw scan too, and two readings
    /// only mean something side by side if they came from the same instrument.
    public var asScanned: [String: ByteTotal] = [:]

    public var total: ByteTotal {
        located.reduce(into: ByteTotal()) { $0 += $1.total }
    }

    /// True when the target describes something only a tool's own command can
    /// safely remove, so there is nothing for Winnow to delete.
    public var isAdviceOnly: Bool { target.paths.isEmpty }
}

/// Measures the catalog against this machine.
public struct TargetSurvey: Sendable {
    private let scanner: DiskScanner

    public init(scanner: DiskScanner = DiskScanner()) {
        self.scanner = scanner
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
        }
        return adjusted
    }

    /// Measures `target`'s own bytes: each path, less the entries in it that
    /// other targets in `catalog` own. See ``CatalogAccess/heldBack(under:in:excluding:)``.
    public func measure(_ target: Target, among catalog: [Target] = Catalog.targets) -> Finding {
        var located: [(path: String, total: ByteTotal)] = []
        var gaps: [Gap] = []
        var asScanned: [String: ByteTotal] = [:]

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
                located.append((path, own.total))
                gaps.append(contentsOf: own.gaps)
                if !own.unreadable {
                    asScanned[path] = own.total
                }
            }
        }

        return Finding(target: target, located: located, gaps: gaps, asScanned: asScanned)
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
        "~/Library/Application Support/Code/Cache",
        "~/Library/Application Support/Code/CachedData",
        "~/Library/Application Support/Code/CachedExtensionVSIXs",
        "~/Library/Application Support/Code/Code Cache",
        "~/Library/Application Support/Code/GPUCache",
        "~/Library/Application Support/Adobe/Common/Media Cache Files",
        "~/Library/Application Support/Adobe/Common/Media Cache",
    ]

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
