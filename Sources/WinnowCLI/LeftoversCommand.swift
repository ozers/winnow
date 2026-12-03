import ArgumentParser
import Foundation
import WinnowKit

struct Leftovers: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Lists what apps that are no longer installed left in ~/Library.",
        discussion: """
        Folders named after a bundle identifier count when no app with that \
        identifier is installed, it is not Apple's, and nothing has written to \
        it for two weeks. A folder in Application Support named like an app \
        counts when it holds a Chromium profile, as Electron apps' do, and no \
        installed app has that name. Launch agents in ~/Library/LaunchAgents \
        count when the program they start is gone. "possible" means the match \
        is weaker, and the item is never removed in bulk.

        Nothing is removed here. To remove one:  winnow clean --only KEY --apply
        """
    )

    @Flag(name: .long, help: "Show every path for each app.")
    var explain = false

    func run() throws {
        FileHandle.standardError.write(Data("looking for leftovers…\n".utf8))
        let scan = WinnowKit.Leftovers.currentScan()
        let findings = TargetSurvey().run(targets: Catalog.targets + scan.leftovers.map(\.target) + LaunchItems.currentTargets())
            .filter { $0.target.isLeftover && $0.total.reclaimable > 0 }

        print("")
        if findings.isEmpty {
            print("No leftovers found.")
        }
        var total: Int64 = 0
        for finding in findings {
            guard case .leftover(let id, let confidence, let modified, let match) = finding.target.origin else { continue }
            total += finding.total.reclaimable
            let size = Format.padLeft(Format.bytes(finding.total.reclaimable), 9)
            let mark = Format.pad("[\(confidence.rawValue)]", 11)
            let age = RelativeDateTimeFormatter().localizedString(for: modified, relativeTo: .now)
            // The key, so the line says what to pass to `clean --only`.
            let shown = finding.target.key
            let name: String
            switch match {
            case .bundleID: name = shown
            case .folderName: name = "\(shown)  (folder \"\(id)\", matched by name only)"
            case .launchAgent: name = "\(id)  (launch agent whose program is gone)"
            }
            print("\(Format.styled(size, Format.bold))  \(Format.styled(mark, Format.dim))\(name)  \(Format.styled("last changed " + age, Format.dim))")
            if explain {
                for located in finding.located {
                    print("           \(Format.styled(located.path, Format.dim))")
                }
            }
        }
        if !findings.isEmpty {
            print("")
            print("\(Format.bytes(total)) across \(findings.count) app\(findings.count == 1 ? "" : "s") no longer installed.")
            print(Format.styled("Remove one:  winnow clean --only <key> --apply   (to the Trash)", Format.dim))
        }
        if !scan.skippedRoots.isEmpty {
            print("")
            print("Not looked in without Full Disk Access:")
            for root in scan.skippedRoots { print("  \(root)") }
        }
    }
}
