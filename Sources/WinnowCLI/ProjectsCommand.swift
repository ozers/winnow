import ArgumentParser
import Foundation
import WinnowKit

struct Projects: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Finds build output in your projects, and deletes what is idle if told to.",
        discussion: """
        Looks for what build tools leave in a project: Flutter's and Gradle's \
        build, node_modules, .next, .build, target, Pods, virtual \
        environments. Each is recognised by the project file next to it, not \
        by its name, and one holding files committed to git is left out.

        Release builds inside (.xcarchive, .ipa, .aab, dSYMs, mapping.txt) \
        are kept: they are what makes a shipped version's crash reports \
        readable.

        Looks in the usual places in your home folder and in the folders you \
        add with --add, which can be on another disk. By default this only \
        lists. With --apply it deletes the idle ones, marked ●: not built, \
        committed to or in use for --idle-days. They are deleted at once, not \
        moved to the Trash.
        """
    )

    @Option(name: .customLong("in"), help: "Look in this folder only. Can be repeated.")
    var folders: [String] = []

    @Option(name: .long, help: "Days without a build or a commit before one counts as idle.")
    var idleDays: Int = 14

    @Option(name: .long, help: "Delete this build folder, idle or not. Can be repeated.")
    var only: [String] = []

    @Flag(name: .long, help: "Actually delete. Without this nothing is touched.")
    var apply = false

    @Flag(name: .long, help: "List every one, and what was set aside and why.")
    var all = false

    @Option(name: .long, help: "Remember a folder that holds projects, then exit.")
    var add: String?

    @Option(name: .long, help: "Forget a folder added before, then exit.")
    var forget: String?

    func validate() throws {
        guard idleDays >= 0 else { throw ValidationError("--idle-days cannot be negative.") }
    }

    func run() throws {
        var remembered = ProjectFolders()
        if let add {
            try remembered.add(add)
            print("Looking for projects in: \(remembered.all.map(tilde).joined(separator: ", "))")
            return
        }
        if let forget {
            try remembered.remove(forget)
            print("Looking for projects in: \(remembered.all.map(tilde).joined(separator: ", "))")
            return
        }

        let places = folders.isEmpty ? remembered.all : folders.map(absolute)
        guard !places.isEmpty else {
            print("No folder with projects found. Name one:  winnow projects --add ~/path/to/projects")
            suggest(remembered)
            return
        }

        FileHandle.standardError.write(Data("looking in \(places.map(tilde).joined(separator: ", "))…\n".utf8))
        let scanner = ProjectScanner()
        let report = scanner.scan(places)
        let wanted = Set(only.map(absolute))
        let age = TimeInterval(idleDays) * 86_400
        let chosen = report.builds.filter { wanted.isEmpty ? $0.isIdle(after: age) : wanted.contains($0.path) }
        let chosenPaths = Set(chosen.map(\.path))

        print("")
        if report.builds.isEmpty { print("No build output found.") }
        let shown = all ? report.builds : report.builds.filter { $0.total.reclaimable >= 10_000_000 || chosenPaths.contains($0.path) && !wanted.isEmpty }
        for build in shown {
            let mark = chosenPaths.contains(build.path) ? "●" : " "
            let size = Format.styled(Format.padLeft(Format.bytes(build.total.reclaimable), 9), Format.bold)
            print("\(mark) \(size)  \(tilde(build.path))  \(Format.styled(note(on: build), Format.dim))")
        }
        let hidden = report.builds.count - shown.count
        if hidden > 0 {
            print(Format.styled("            and \(hidden) under \(Format.bytes(10_000_000)) (--all lists them)", Format.dim))
        }
        if all {
            for (path, reason) in report.setAside {
                print(Format.styled("  left out  \(tilde(path)): \(reason)", Format.dim))
            }
        }
        for folder in report.missing { print("  Not there now: \(tilde(folder))") }
        for path in wanted.subtracting(report.builds.map(\.path)).sorted() {
            print("  Not a build folder Winnow recognises: \(tilde(path))")
        }

        print("")
        for disk in Set(report.builds.map(\.disk)).sorted() {
            let here = report.builds.filter { $0.disk == disk }
            let idle = here.filter { chosenPaths.contains($0.path) }
            print("\(Format.styled(Format.bytes(sum(here)), Format.bold)) of build output on \(disk); \(Format.bytes(sum(idle))) \(wanted.isEmpty ? "untouched for \(idleDays) days" : "chosen").")
        }
        if folders.isEmpty { suggest(remembered) }
        guard !chosen.isEmpty else { return }

        guard apply else {
            print("")
            print(Format.styled("This was a preview. Nothing was touched.", Format.bold))
            var command = "winnow projects"
            for folder in folders { command += " --in '\(folder)'" }
            if idleDays != 14 { command += " --idle-days \(idleDays)" }
            for path in only { command += " --only '\(path)'" }
            print("To delete the ones marked ●:  \(command) --apply")
            return
        }
        try remove(chosen, with: scanner)
    }

    /// One run per disk: each reports what its own disk gave back.
    private func remove(_ builds: [ProjectBuild], with scanner: ProjectScanner) throws {
        for (disk, builds) in Dictionary(grouping: builds, by: \.disk).sorted(by: { $0.key < $1.key }) {
            let plan = ProjectScanner.plan(for: builds)
            let report = try scanner.remove(builds, plan: plan, approving: plan.digest, dryRun: false)
            print("")
            print("\(disk): deleted \(Format.bytes(report.removed.reduce(0) { $0 + $1.movedBytes })) in \(report.removed.count) place\(report.removed.count == 1 ? "" : "s").")
            if let observed = report.observedFreeChange {
                print("Free space changed by \(Format.styled(Format.bytes(observed), Format.bold)).")
            }
            for outcome in report.refused {
                guard case .refused(let reason) = outcome.result else { continue }
                print("  skipped  \(tilde(outcome.path)): \(reason.explanation)")
            }
            for leftover in report.leftovers { print("  Needs your attention: \(leftover)") }
        }
    }

    // MARK: - Wording

    private func note(on build: ProjectBuild) -> String {
        var parts = [build.kind.title]
        if let program = build.usedBy {
            parts.append("in use by \(program)")
        } else if let used = build.lastUsed {
            parts.append(RelativeDateTimeFormatter().localizedString(for: used, relativeTo: .now))
        }
        if !build.kept.isEmpty { parts.append("keeps \(build.kept.count) release file\(build.kept.count == 1 ? "" : "s")") }
        if let caveat = build.caveat { parts.append(caveat.lowercased()) }
        return parts.joined(separator: " · ")
    }

    private func suggest(_ remembered: ProjectFolders) {
        for folder in remembered.suggestions() {
            print("\(tilde(folder)) holds projects too. Include it:  winnow projects --add '\(folder)'")
        }
    }

    private func sum(_ builds: [ProjectBuild]) -> Int64 { builds.reduce(0) { $0 + $1.total.reclaimable } }
    private func tilde(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
    private func absolute(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
    }
}
