import ArgumentParser
import Foundation
import WinnowKit

// MARK: - doctor

struct Doctor: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Checks free space, Spotlight, background items and project files in your home folder. Reads only; changes nothing.",
        discussion: """
        Anything that would change the system — rebuilding an index, thinning \
        snapshots — is printed as the command to run. Winnow does not run it. \
        Add --explain for why each finding matters and what each command does.
        """
    )

    @Flag(name: .long, help: "Say why each finding matters and what each command does.")
    var explain = false

    @Option(name: .long, help: "Free space below this many gigabytes counts as low.")
    var lowGB: Int = LowSpacePolicy.defaultLowGB

    @Option(name: .long, help: "Free space below this many gigabytes counts as critical.")
    var criticalGB: Int = LowSpacePolicy.defaultCriticalGB

    func validate() throws {
        guard lowGB > 0, criticalGB > 0 else {
            throw ValidationError("Thresholds must be positive.")
        }
        guard criticalGB <= lowGB else {
            throw ValidationError("--critical-gb cannot be above --low-gb.")
        }
    }

    func run() throws {
        FileHandle.standardError.write(Data("checking…\n".utf8))
        let spotlight = SpotlightDoctor().diagnose()
        let space = try SpaceDoctor(policy: LowSpacePolicy(lowGB: lowGB, criticalGB: criticalGB)).diagnose()

        let systemOrphans = LaunchItems.currentSystemOrphans()
        let userOrphans = LaunchItems.orphans(in: ProtectedPaths.expand(LaunchItems.userFolder))
        let homeProjects = HomeProjectDoctor().diagnose()

        print("")
        printSpace(space)
        print("")
        printSpotlight(spotlight)
        print("")
        printBackgroundItems(system: systemOrphans, user: userOrphans)
        print("")
        printHomeProjects(homeProjects)
        print("")
        if !explain {
            print(Format.styled("Winnow only reads; the fixes are yours to run. Why, and what each does: winnow doctor --explain", Format.dim))
        }
    }

    // MARK: Background items

    private func printBackgroundItems(system: [LaunchItems.Item], user: [LaunchItems.Item]) {
        print(Format.styled("Background items", Format.bold))
        if system.isEmpty && user.isEmpty {
            print("  None start a program that is gone.")
            return
        }
        if !user.isEmpty {
            print("  \(user.count) of yours in ~/Library/LaunchAgents start\(user.count == 1 ? "s" : "") a program that is gone:")
            for item in user {
                print("    \(item.label)")
                print(Format.styled("      \(item.program)", Format.dim))
            }
            print(Format.styled("    Listed with removed apps' leftovers: winnow leftovers", Format.dim))
        }
        if !system.isEmpty {
            if !user.isEmpty { print("") }
            print("  \(system.count) in /Library start\(system.count == 1 ? "s" : "") a program that is gone:")
            for item in system {
                print("    \(item.label)  \(Format.styled("(" + (item.isDaemon ? "daemon" : "agent") + ")", Format.dim))")
                print(Format.styled("      \(item.program)", Format.dim))
            }
            if explain {
                printWrapped(
                    "These belong to the system, so removing them needs an administrator. launchd tries them at every start and logs the failure; they take no real space.",
                    bullet: "  ", indent: "  ", dim: true
                )
            }
            printRemedies(system.flatMap(LaunchItems.remedies(for:)))
        }
    }

    // MARK: Project files in the home folder

    private func printHomeProjects(_ groups: [HomeProjectDoctor.Group]) {
        print(Format.styled("Project files in your home folder", Format.bold))
        if groups.isEmpty {
            print("  None.")
            return
        }
        for group in groups {
            print("  \(group.ecosystem.name):")
            for found in group.found {
                var line = "    ~/\(found.name)\(found.isFolder ? "/" : "")"
                if found.isFolder {
                    line += "  " + Format.styled(found.bytes.map(Format.bytes) ?? "size unknown", Format.dim)
                }
                if let modified = found.modified {
                    line += Format.styled("  changed " + RelativeDateTimeFormatter().localizedString(for: modified, relativeTo: .now), Format.dim)
                }
                print(line)
                if !found.dependencies.isEmpty {
                    let shown = found.dependencies.prefix(8).joined(separator: ", ")
                    let more = found.dependencies.count > 8 ? " and \(found.dependencies.count - 8) more" : ""
                    print(Format.styled("      depends on \(shown)\(more)", Format.dim))
                }
            }
            printWrapped(explain ? group.ecosystem.hazard : group.ecosystem.summary + ".", bullet: "    ", indent: "    ", dim: true)
            printRemedies(group.remedies, indent: "    ")
        }
    }

    // MARK: Space

    private func printSpace(_ report: SpaceReport) {
        let headline: String
        switch report.level {
        case .fine: headline = "Free space: fine"
        case .low: headline = "Free space: low"
        case .critical: headline = "Free space: critical"
        }
        print(Format.styled(headline, Format.bold))

        let space = report.space
        print("  \(Format.padLeft(Format.bytes(space.strictlyFree), 10))  free right now on \(space.volumeName)")
        if space.purgeable > 0 {
            print("  \(Format.padLeft(Format.bytes(space.purgeable), 10))  more is purgeable\(explain ? " — macOS releases it when it decides to, not on request" : "")")
        }
        if explain {
            print(Format.styled("  Low below \(lowGB) GB, critical below \(criticalGB) GB. Those lines are Winnow's, not Apple's.", Format.dim))
        }

        print("")
        if let swap = report.swap {
            print("  \(Format.padLeft(Format.bytes(swap.total), 10))  swap files on this disk (\(Format.bytes(swap.used)) in use)")
        } else {
            print("  \(Format.padLeft("unknown", 10))  swap — vm.swapusage could not be read")
        }
        if let snapshots = report.localSnapshots {
            let count = snapshots.count
            let text = count == 0 ? "none" : "\(count)"
            print("  \(Format.padLeft(text, 10))  local Time Machine snapshot\(count == 1 ? "" : "s")")
        } else {
            print("  \(Format.padLeft("unknown", 10))  local Time Machine snapshots — tmutil did not answer")
        }
        if let updates = report.stagedUpdates {
            let size = Format.bytes(updates.bytes) + (updates.isFloor ? "+" : "")
            print("  \(Format.padLeft(size, 10))  macOS update downloads in \(SpaceDoctor.updatesFolder)\(updates.isFloor ? " (some unreadable; a floor)" : "")")
            if updates.bytes > 0 && explain {
                print(Format.styled("              Software Update manages these. Winnow leaves them alone.", Format.dim))
            }
        } else {
            print("  \(Format.padLeft("unknown", 10))  macOS update downloads — \(SpaceDoctor.updatesFolder) could not be read")
        }

        if explain && !report.risks.isEmpty {
            print("")
            print("  What this much free space puts at risk:")
            for risk in report.risks {
                printWrapped(risk, bullet: "  - ", indent: "    ")
            }
        }
        printRemedies(report.remedies)
    }

    // MARK: Spotlight

    private func printSpotlight(_ report: SpotlightReport) {
        print(Format.styled("Spotlight", Format.bold))
        if let failure = report.failure {
            print("  Could not check.")
            printWrapped(failure, bullet: "  ", indent: "  ")
            return
        }

        for volume in report.volumes {
            let label = volume.holdsHome ? "\(volume.name) (your files)" : volume.name
            var verdict = verdictText(volume.verdict)
            if case .found(let item) = volume.probe {
                verdict += Format.styled(" — found \"\(item)\"", Format.dim)
            }
            print("  \(Format.pad(label, 34)) \(verdict)")
            if explain && volume.verdict != .working && volume.verdict != .expected {
                printWrapped(volume.explanation, bullet: "    ", indent: "    ", dim: true)
            }
            if volume.verdict == .off && !volume.holdsHome {
                // A disk image nobody searches is not a problem; one line
                // is enough for the case where it is.
                for remedy in volume.remedies {
                    print(Format.styled("    to index it anyway: \(remedy.command)", Format.dim))
                }
            } else {
                printRemedies(volume.remedies, indent: "    ")
            }
        }

        let troubled = report.volumes.contains { $0.verdict == .off || $0.verdict == .incomplete }
        if explain && troubled {
            print("")
            printWrapped(
                "Winnow's clean-ups do not reach the Spotlight index. ~/Library/Caches/com.apple.Spotlight holds a small model cache that macOS rebuilds by itself; the index lives in .Spotlight-V100 on each volume and in ~/Library/Metadata/CoreSpotlight, both outside every catalog target.",
                bullet: "  ", indent: "  ", dim: true
            )
        }
    }

    private func verdictText(_ verdict: SpotlightVolume.Verdict) -> String {
        switch verdict {
        case .working: return "working"
        case .expected: return "read-only, as designed"
        case .off: return Format.styled("not indexed", Format.bold)
        case .incomplete: return Format.styled("index is missing things", Format.bold)
        case .unknown: return "could not tell"
        }
    }

    // MARK: Shared

    private func printRemedies(_ remedies: [Remedy], indent: String = "  ") {
        guard !remedies.isEmpty else { return }
        guard explain else {
            // One line each, right under what they fix.
            for remedy in remedies {
                let admin = remedy.needsAdmin ? Format.styled("  (admin)", Format.dim) : ""
                print("\(indent)fix: \(Format.styled(remedy.command, Format.bold))\(admin)")
            }
            return
        }
        print("")
        print("\(indent)To fix it yourself (Winnow does not run these):")
        for remedy in remedies {
            let admin = remedy.needsAdmin ? Format.styled("  (admin)", Format.dim) : ""
            print("\(indent)  \(Format.styled(remedy.command, Format.bold))\(admin)")
            if explain {
                printWrapped(remedy.why, bullet: "\(indent)    ", indent: "\(indent)    ", dim: true)
            }
        }
    }

    private func printWrapped(_ text: String, bullet: String, indent: String, width: Int = 78, dim: Bool = false) {
        var lines: [String] = []
        var current = bullet
        var lineStart = true
        for word in text.split(separator: " ") {
            if !lineStart && current.count + 1 + word.count > width {
                lines.append(current)
                current = indent
                lineStart = true
            }
            current += (lineStart ? "" : " ") + word
            lineStart = false
        }
        lines.append(current)
        for line in lines {
            print(dim ? Format.styled(line, Format.dim) : line)
        }
    }
}
