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
    /// baseline it recorded after a sweep was a raw scan too, and two readings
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
            findings.append(measure(target))
        }
        return Self.removingOverlap(in: findings)
            .sorted { $0.total.reclaimable > $1.total.reclaimable }
    }

    /// Stops the same bytes being counted by two targets.
    ///
    /// The catalog overlaps on purpose: "Browser caches" and "Homebrew
    /// downloads" both live inside `~/Library/Caches`, which is itself a
    /// target. Summing all three reports roughly a gigabyte that only exists
    /// once. For a tool whose entire claim is that its numbers are honest,
    /// that is the worst possible bug, so the enclosing target gives up the
    /// bytes its nested siblings already account for.
    ///
    /// The specific target keeps them because it is the one that can explain
    /// what they are: "Chrome's cache, refilled as you browse" beats "some of
    /// your application caches".
    static func removingOverlap(in findings: [Finding]) -> [Finding] {
        // Every measured path, with where it came from.
        var measured: [(finding: Int, located: Int, path: String, total: ByteTotal)] = []
        for (f, finding) in findings.enumerated() {
            for (l, entry) in finding.located.enumerated() {
                measured.append((f, l, entry.path, entry.total))
            }
        }

        // Shortest paths first, so an enclosing path is always considered
        // before the things inside it.
        let byDepth = measured.sorted { $0.path.count < $1.path.count }

        var adjusted = findings
        var claimed: Set<String> = []

        for outer in byDepth {
            var deduction = ByteTotal()
            for inner in byDepth where inner.path != outer.path {
                guard inner.path.hasPrefix(outer.path + "/") else { continue }
                deduction += inner.total
            }
            // An exact duplicate path in a second target contributes nothing.
            let isDuplicate = !claimed.insert(outer.path).inserted
            if isDuplicate {
                adjusted[outer.finding].located[outer.located].total = ByteTotal()
            } else if deduction.reclaimable > 0 || deduction.allocated > 0 {
                adjusted[outer.finding].located[outer.located].total = outer.total - deduction
            }
        }

        return adjusted
    }

    public func measure(_ target: Target) -> Finding {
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
                if ProtectedPaths.isDeletionBlocked(path) && !Self.isCacheException(path) {
                    gaps.append(Gap(path: path, reason: .excluded("protected path")))
                    continue
                }
                let result = scanner.scan(root: path, options: .init(retainDepth: 1))
                located.append((path, result.total))
                gaps.append(contentsOf: result.gaps)
                if !result.rootWasUnreadable {
                    asScanned[path] = result.total
                }
            }
        }

        return Finding(target: target, located: located, gaps: gaps, asScanned: asScanned)
    }

    /// One path, measured the way ``measure(_:)`` measures it: zero when it is
    /// not there, `nil` when it could not be read.
    public static func scanAsSurveyed(_ path: String) -> ByteTotal? {
        guard FileManager.default.fileExists(atPath: path) else { return ByteTotal() }
        let result = DiskScanner().scan(root: path, options: .init(retainDepth: 1))
        return result.rootWasUnreadable ? nil : result.total
    }

    /// `~/Library/Application Support` is on the never-delete floor, but a few
    /// cache subfolders inside it are legitimately sweepable. Those are allowed
    /// through by exact prefix and nothing else — the exception list cannot be
    /// widened by a catalog entry.
    private static let cacheExceptions: [String] = [
        "~/Library/Application Support/Code/Cache",
        "~/Library/Application Support/Code/CachedData",
        "~/Library/Application Support/Code/CachedExtensionVSIXs",
    ]

    static func isCacheException(_ path: String) -> Bool {
        cacheExceptions.contains { ProtectedPaths.expand($0) == path }
    }

    /// Expands `~` and at most one `*` component. Anything beyond that is
    /// refused rather than interpreted, so no rule can broaden its own scope by
    /// getting clever with a pattern.
    static func expand(_ pattern: String) -> [String] {
        let full = ProtectedPaths.expand(pattern)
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
