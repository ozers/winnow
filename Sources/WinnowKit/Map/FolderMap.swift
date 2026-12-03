import Foundation

/// The big folders Winnow cannot explain.
///
/// Everything else Winnow shows is something it recognises: a cache, a build
/// product, a leftover, a backup. This is the rest of the home folder, drawn
/// so a person can see where the space went. Nothing here is offered for
/// removal, because Winnow does not know what these folders are, and a
/// cleaner that deletes what it does not understand is how people lose work.
///
/// The map walks the home folder, takes out every byte the catalog accounts
/// for, and then goes down from the top: a folder holding at least the
/// threshold of unexplained bytes is opened, and the folders inside it that
/// also hold that much are listed in its place. What is left in a folder
/// after its big subfolders, if that is itself over the threshold, is listed
/// as the rest of that folder. A package (a Photos library, an app) is listed
/// whole and never opened.
public struct FolderMap: Sendable {

    public struct Entry: Sendable, Identifiable, Equatable {
        public var id: String { kind == .rest ? path + "/…" : path }
        public var path: String
        /// Unexplained bytes: what deleting it would free, less anything in it
        /// the catalog already lists.
        public var bytes: Int64
        public var kind: Kind
        /// Who probably put it there, when the path says so: an app's
        /// support folder, a container, a well-known library. A hint read
        /// from the name, never a claim about the contents.
        public var hint: String?

        public enum Kind: Sendable, Equatable {
            case folder
            /// A package, such as a Photos library: one thing, not opened.
            case package
            /// Files spread across a folder after its big subfolders are
            /// listed on their own.
            case rest
        }
    }

    public var root: String
    public var threshold: Int64
    /// Largest first.
    public var entries: [Entry]
    /// Everything under the root that could be measured.
    public var total: Int64
    /// The part of ``total`` the catalog accounts for.
    public var explained: Int64
    /// Folders macOS would not let the walk into. Their size is unknown, not
    /// zero, and is in no figure here.
    public var unreadable: [String]
    /// Folders deliberately not walked, with why.
    public var skipped: [(path: String, reason: String)]
    public var duration: TimeInterval

    public var listed: Int64 { entries.reduce(0) { $0 + $1.bytes } }
}

public struct FolderMapper: Sendable {
    public static let defaultThreshold: Int64 = 1_000_000_000

    public var threshold: Int64
    /// Paths whose whole contents the catalog accounts for.
    public var known: Set<String>
    public var scanner: DiskScanner

    public init(known: Set<String>, threshold: Int64 = FolderMapper.defaultThreshold, scanner: DiskScanner = DiskScanner()) {
        self.known = known
        self.threshold = threshold
        self.scanner = scanner
    }

    /// A mapper that knows everything Winnow lists on this Mac.
    public static func forThisMac(threshold: Int64 = defaultThreshold) -> FolderMapper {
        FolderMapper(known: CatalogAccess.permittedPaths(in: Catalog.onThisMac()), threshold: threshold)
    }

    /// Folders not walked, and why. File Provider folders (Google Drive,
    /// Dropbox, OneDrive) can ask their provider to fetch a listing from the
    /// network when walked, and what is only in the cloud takes no space here.
    public static let notWalked: [String: String] = [
        "~/Library/CloudStorage": "cloud storage: walking it can make the provider fetch from the network",
    ]

    public func map(
        root: String = NSHomeDirectory(),
        progress: (@Sendable (DiskScanner.Progress) -> Void)? = nil
    ) -> FolderMap {
        let root = (root as NSString).standardizingPath
        var skipping: [String: String] = [:]
        for (pattern, reason) in Self.notWalked {
            skipping[ProtectedPaths.expand(pattern)] = reason
        }
        let options = DiskScanner.Options(retainDepth: Self.depthNeeded(for: known, under: root), skipping: skipping)
        let result = scanner.scan(root: root, options: options, progress: progress)

        let drawn = Self.draw(result.root, known: known, threshold: threshold, isPackage: Self.isPackage)
        var skipped: [(path: String, reason: String)] = []
        for gap in result.gaps {
            if case .excluded(let why) = gap.reason, skipping[gap.path] != nil {
                skipped.append((gap.path, why))
            }
        }
        return FolderMap(
            root: root,
            threshold: threshold,
            entries: drawn.entries,
            total: result.root.total.reclaimable,
            explained: drawn.explained,
            unreadable: result.gaps.filter { $0.reason == .permissionDenied }.map(\.path).sorted(),
            skipped: skipped,
            duration: result.duration
        )
    }

    // MARK: - Drawing

    /// The map of a scanned tree. Pure, so it can be tested on a tree built
    /// by hand.
    static func draw(
        _ root: ScanNode,
        known: Set<String>,
        threshold: Int64,
        isPackage: (String) -> Bool
    ) -> (entries: [FolderMap.Entry], explained: Int64) {
        var unexplained: [String: Int64] = [:]
        let rootUnexplained = measure(root, known: known, into: &unexplained)

        func drill(_ node: ScanNode) -> [FolderMap.Entry] {
            let bytes = unexplained[node.path] ?? 0
            guard bytes >= threshold else { return [] }
            let hint = Self.hint(for: node.path)
            if isPackage(node.path) {
                return [.init(path: node.path, bytes: bytes, kind: .package, hint: hint)]
            }
            let big = node.children.filter { (unexplained[$0.path] ?? 0) >= threshold }
            guard !big.isEmpty else {
                return [.init(path: node.path, bytes: bytes, kind: .folder, hint: hint)]
            }
            var entries = big.flatMap(drill)
            let rest = bytes - big.reduce(0) { $0 + (unexplained[$1.path] ?? 0) }
            if rest >= threshold {
                entries.append(.init(path: node.path, bytes: rest, kind: .rest, hint: hint))
            }
            return entries
        }

        let entries = drill(root).sorted { $0.bytes > $1.bytes }
        return (entries, root.total.reclaimable - rootUnexplained)
    }

    /// Fills `unexplained` for `node` and everything kept beneath it, and
    /// returns the node's own figure.
    private static func measure(_ node: ScanNode, known: Set<String>, into unexplained: inout [String: Int64]) -> Int64 {
        if known.contains(node.path) {
            unexplained[node.path] = 0
            return 0
        }
        var explainedInside: Int64 = 0
        for child in node.children {
            let childUnexplained = measure(child, known: known, into: &unexplained)
            explainedInside += child.total.reclaimable - childUnexplained
        }
        let bytes = max(0, node.total.reclaimable - explainedInside)
        unexplained[node.path] = bytes
        return bytes
    }

    /// Deep enough that every known path under `root` is kept as a node, so
    /// its bytes can be taken out, and at least deep enough to point at an
    /// app's folder inside `~/Library/Application Support`.
    static func depthNeeded(for known: Set<String>, under root: String) -> Int {
        let prefix = root + "/"
        let deepest = known
            .filter { $0.hasPrefix(prefix) }
            .map { $0.dropFirst(prefix.count).split(separator: "/").count }
            .max() ?? 0
        return min(12, max(6, deepest + 1))
    }

    static func isPackage(_ path: String) -> Bool {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isPackageKey])
        return values?.isPackage ?? false
    }

    // MARK: - Hints

    static let generatedFolderNames: Set<String> = [
        "build", ".build", "node_modules", "Pods", "DerivedData", ".gradle", ".dart_tool", ".next", "dist",
    ]

    /// Who a folder probably belongs to, read from where it sits.
    static func hint(for path: String, home: String = NSHomeDirectory()) -> String? {
        // Folders build tools make, by name, anywhere. A hint, not a verdict:
        // a folder called `build` can hold anything.
        let components = path.split(separator: "/").map(String.init)
        if let generated = components.last(where: { generatedFolderNames.contains($0) }) {
            return "Inside a \(generated) folder, usually made again by building the project"
        }
        guard path.hasPrefix(home + "/") else { return nil }
        let parts = path.dropFirst(home.count + 1).split(separator: "/").map(String.init)
        guard let first = parts.first else { return nil }

        if parts.last?.hasSuffix(".photoslibrary") == true { return "A Photos library" }
        if parts.last?.hasSuffix(".musiclibrary") == true { return "A Music library" }

        switch first {
        case "Downloads": return "Your downloads"
        case "Documents", "Desktop": return "Your files"
        case "Movies", "Music", "Pictures": return "Your \(first.lowercased())"
        case "Library": break
        default:
            // Where it sits, and no guess at whose: `~/.vscode` is an
            // editor's, `~/.npm` a command-line tool's.
            guard first.hasPrefix(".") else { return nil }
            return parts.count == 1 ? "A hidden folder" : "Inside the hidden folder ~/\(first)"
        }

        guard parts.count >= 2 else { return nil }
        let second = parts[1]
        let third = parts.count >= 3 ? parts[2] : nil
        switch second {
        case "Application Support", "Caches":
            return third.map { "Kept by \($0)" }
        case "Containers", "Group Containers":
            return third.map { "The container of \($0)" }
        case "Mobile Documents": return "iCloud Drive files downloaded to this Mac"
        case "Mail": return "Mail's messages and attachments"
        case "Messages": return "Messages' history and attachments"
        case "Developer": return "Xcode and other developer tools"
        case "Logs": return "Logs"
        default: return nil
        }
    }
}
