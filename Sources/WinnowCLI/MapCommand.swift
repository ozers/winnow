import ArgumentParser
import Foundation
import WinnowKit

struct Map: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Shows the big folders Winnow can't explain.",
        discussion: """
        Walks the folder (your home folder by default), takes out everything \
        Winnow already lists (caches, build products, app caches, leftovers, \
        backups), and shows the most specific folders that still hold at \
        least --min-gb each.

        Nothing here is offered for removal: Winnow does not know what these \
        folders are. Walking your home folder makes macOS ask this terminal \
        for access to Desktop, Documents and Downloads unless it already has \
        Full Disk Access.
        """
    )

    @Argument(help: "The folder to map. Defaults to your home folder.")
    var path: String?

    @Option(name: .long, help: "Smallest folder to show, in gigabytes.")
    var minGb: Double = 1

    func run() throws {
        let root = path.map { ($0 as NSString).expandingTildeInPath } ?? NSHomeDirectory()
        let threshold = Int64(minGb * 1_000_000_000)
        guard threshold > 0 else { throw ValidationError("--min-gb must be above zero.") }

        FileHandle.standardError.write(Data("working out what Winnow already lists…\n".utf8))
        let mapper = FolderMapper.forThisMac(threshold: threshold)
        FileHandle.standardError.write(Data("walking \((root as NSString).abbreviatingWithTildeInPath)…\n".utf8))
        let map = mapper.map(root: root)

        print("")
        if map.entries.isEmpty {
            print("Nothing over \(Format.bytes(threshold)) that Winnow can't explain.")
        }
        for entry in map.entries {
            let size = Format.padLeft(Format.bytes(entry.bytes), 9)
            var name = (entry.path as NSString).abbreviatingWithTildeInPath
            if entry.kind == .rest { name += "  (the rest of this folder)" }
            let hint = entry.hint.map { "  " + Format.styled($0, Format.dim) } ?? ""
            print("\(Format.styled(size, Format.bold))  \(name)\(hint)")
        }

        print("")
        var summary = "\(Format.bytes(map.total)) under \((map.root as NSString).abbreviatingWithTildeInPath)"
        if map.explained > 0 { summary += ", of which Winnow already lists \(Format.bytes(map.explained))" }
        summary += ". \(Format.bytes(map.listed)) is in the folders above."
        print(summary)
        print(Format.styled("Walked in \(Int(map.duration.rounded())) s. Nothing here is offered for removal.", Format.dim))
        if !map.unreadable.isEmpty {
            print("")
            print("Couldn't look in \(map.unreadable.count) folder\(map.unreadable.count == 1 ? "" : "s"); their size is unknown and in no figure above:")
            for path in map.unreadable.prefix(8) {
                print("  " + (path as NSString).abbreviatingWithTildeInPath)
            }
            if map.unreadable.count > 8 { print("  …and \(map.unreadable.count - 8) more") }
        }
        for skipped in map.skipped {
            print(Format.styled("Not walked: \((skipped.path as NSString).abbreviatingWithTildeInPath) (\(skipped.reason))", Format.dim))
        }
    }
}
