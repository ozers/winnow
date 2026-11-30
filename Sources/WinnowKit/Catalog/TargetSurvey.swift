import Foundation

/// A measured target: what it is, what it costs you, and what it would free.
public struct Finding: Sendable {
    public var target: Target
    /// Paths that exist, each with its own total, so the UI can show a target
    /// that lives in several places without collapsing it to one line.
    public var located: [(path: String, total: ByteTotal)]
    public var gaps: [Gap]

    public var total: ByteTotal {
        located.reduce(into: ByteTotal()) { $0 += $1.total }
    }

    /// True when the target describes something only a tool's own command can
    /// safely remove, so there is nothing for Winnow to delete.
    public var isAdviceOnly: Bool { target.paths.isEmpty }
}

/// Measures the catalog against this machine.
public struct TargetSurvey {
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
        return findings.sorted { $0.total.reclaimable > $1.total.reclaimable }
    }

    public func measure(_ target: Target) -> Finding {
        var located: [(path: String, total: ByteTotal)] = []
        var gaps: [Gap] = []

        for pattern in target.paths {
            for path in Self.expand(pattern) {
                guard FileManager.default.fileExists(atPath: path) else { continue }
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
            }
        }

        return Finding(target: target, located: located, gaps: gaps)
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

    private static func isCacheException(_ path: String) -> Bool {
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
