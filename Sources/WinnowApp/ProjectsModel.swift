import Foundation
import Observation
import WinnowKit

/// Build output in the user's projects: found, chosen, and deleted after one
/// question that says it is for good.
///
/// Kept apart from ``CleanupModel`` because the promise is a different one.
/// What that moves can be put back from the Trash; this deletes at once,
/// which is right for something a command makes again and wrong for anything
/// else. Two promises, two questions.
@Observable
@MainActor
final class ProjectsModel {

    enum Phase {
        case idle
        /// With the project being measured, once there is one.
        case looking(String?)
        case listed(ProjectScanner.Report)
    }

    /// The question and what follows it, shown as a sheet.
    enum Removal {
        /// Measuring the chosen ones again, so the question is about now.
        case checking(project: String, done: Int, total: Int)
        case confirming([Planned], skipped: [String])
        case running(project: String, done: Int, total: Int)
        case finished(Outcome)
    }

    /// One build folder and the plan the user is asked about.
    struct Planned: Sendable {
        var build: ProjectBuild
        var plan: DeletionPlan
    }

    struct Outcome: Sendable {
        struct Disk: Sendable, Identifiable {
            var id: String { name }
            var name: String
            /// What the volume says came back. `nil` when it could not be asked.
            var freed: Int64?
        }
        var disks: [Disk] = []
        var removedCount = 0
        var removedBytes: Int64 = 0
        var keptReleases = 0
        /// What was left alone, or left behind, in sentences.
        var notes: [String] = []
    }

    private(set) var phase: Phase
    private(set) var removal: Removal?
    private(set) var chosen: Set<String> = []
    private(set) var folders: ProjectFolders
    /// Folders on other disks that hold projects and are not looked in.
    private(set) var suggestions: [String] = []
    /// Why a folder could not be added.
    private(set) var problem: String?

    /// Called when a removal ends, however it ends. See
    /// ``CleanupModel/whenRunEnds``.
    var whenRunEnds: (@MainActor () -> Void)?

    /// The parameters are for the snapshot harness, which stands the pane up
    /// with a given list.
    init(report: ProjectScanner.Report? = nil, folders: ProjectFolders = ProjectFolders(), suggestions: [String] = [], removal: Removal? = nil) {
        self.folders = folders
        phase = report.map(Phase.listed) ?? .idle
        self.suggestions = suggestions
        self.removal = removal
        if let report { chosen = Self.idle(in: report) }
    }

    var report: ProjectScanner.Report? {
        if case .listed(let report) = phase { return report }
        return nil
    }

    var isLooking: Bool {
        if case .looking = phase { return true }
        return false
    }

    /// Nothing is being asked or deleted.
    var isIdle: Bool { removal == nil }

    var isRunning: Bool {
        if case .running = removal { return true }
        return false
    }

    var isBusy: Bool {
        switch removal {
        case .checking, .running: return true
        case .confirming, .finished, nil: return false
        }
    }

    var chosenBuilds: [ProjectBuild] {
        report?.builds.filter { chosen.contains($0.path) } ?? []
    }

    private static func idle(in report: ProjectScanner.Report) -> Set<String> {
        Set(report.builds.filter { $0.isIdle() }.map(\.path))
    }

    // MARK: - Looking

    func startIfNeeded() {
        if case .idle = phase { look() }
    }

    func look() {
        guard !isLooking, isIdle else { return }
        phase = .looking(nil)
        let places = folders.all
        let remembered = folders
        let (progress, continuation) = AsyncStream<String>.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(1))
        let work = Task.detached(priority: .userInitiated) { () -> (ProjectScanner.Report, [String]) in
            defer { continuation.finish() }
            let report = ProjectScanner().scan(places) { continuation.yield(($0 as NSString).lastPathComponent) }
            return (report, remembered.suggestions())
        }
        Task {
            for await project in progress where isLooking {
                phase = .looking(project)
            }
            let (report, suggestions) = await work.value
            self.suggestions = suggestions
            chosen = Self.idle(in: report)
            phase = .listed(report)
        }
    }

    func toggle(_ build: ProjectBuild) {
        guard build.usedBy == nil else { return }
        if chosen.remove(build.path) == nil { chosen.insert(build.path) }
    }

    // MARK: - Where to look

    func add(_ folder: String) {
        do {
            try folders.add(folder)
            problem = nil
            look()
        } catch {
            problem = error.localizedDescription
        }
    }

    func forget(_ folder: String) {
        do {
            try folders.remove(folder)
            problem = nil
            look()
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: - Deleting

    /// Measures what is chosen again and asks. Nothing is deleted by this.
    func askToDelete() {
        let builds = chosenBuilds
        guard isIdle, !isLooking, !builds.isEmpty else { return }
        removal = .checking(project: "", done: 0, total: builds.count)
        Task {
            let scanner = await Task.detached { ProjectScanner() }.value
            var planned: [Planned] = []
            var skipped: [String] = []
            for (index, build) in builds.enumerated() {
                removal = .checking(project: build.name, done: index, total: builds.count)
                let (now, reason) = await Task.detached(priority: .userInitiated) { scanner.current(build) }.value
                if let now, now.usedBy == nil {
                    let plan = ProjectScanner.plan(for: [now])
                    if !plan.isEmpty { planned.append(Planned(build: now, plan: plan)) }
                } else {
                    skipped.append("\(build.name): \(reason ?? now?.usedBy.map { "in use by \($0)" } ?? "in use")")
                }
            }
            if planned.isEmpty {
                removal = .finished(Outcome(notes: skipped))
            } else {
                removal = .confirming(planned, skipped: skipped)
            }
        }
    }

    /// Deletes what the question listed, and nothing else.
    func delete() {
        guard case .confirming(let planned, let skipped) = removal else { return }
        removal = .running(project: planned[0].build.name, done: 0, total: planned.count)
        Task {
            var outcome = Outcome(notes: skipped)
            var done = 0
            let byDisk = Dictionary(grouping: planned, by: \.build.disk).sorted { $0.key < $1.key }
            for (disk, planned) in byDisk {
                let place = planned[0].build.project
                let before = await Self.free(at: place)
                for item in planned {
                    removal = .running(project: item.build.name, done: done, total: byDisk.reduce(0) { $0 + $1.value.count })
                    let result = await Task.detached(priority: .userInitiated) { Self.carryOut(item) }.value
                    outcome.removedBytes += result.removedBytes
                    outcome.removedCount += result.removedCount
                    outcome.keptReleases += result.keptReleases
                    outcome.notes += result.notes
                    done += 1
                }
                let after = await Self.free(at: place)
                let freed = before.flatMap { before in after.map { $0 - before } }
                outcome.disks.append(.init(name: disk, freed: freed))
            }
            removal = .finished(outcome)
            let ended = whenRunEnds
            whenRunEnds = nil
            ended?()
        }
    }

    /// Closes the question or its result. Refused while something is running.
    func dismiss() {
        guard !isBusy, let removal else { return }
        self.removal = nil
        // What was deleted is still in the list; look again.
        if case .finished = removal { look() }
    }

    private nonisolated static func free(at path: String) async -> Int64? {
        await Task.detached { (try? VolumeSpace.of(path: path))?.strictlyFree }.value
    }

    /// One folder, with who is running looked up for it alone: the others in
    /// front of it can have taken a while.
    private nonisolated static func carryOut(_ item: Planned) -> Outcome {
        var outcome = Outcome()
        do {
            let report = try ProjectScanner().remove([item.build], plan: item.plan, approving: item.plan.digest, dryRun: false)
            outcome.removedBytes = report.removed.reduce(0) { $0 + $1.movedBytes }
            if !report.removed.isEmpty {
                outcome.removedCount = 1
                outcome.keptReleases = item.build.kept.count
            }
            let reasons = Set(report.refused.compactMap { outcome -> String? in
                guard case .refused(let reason) = outcome.result else { return nil }
                return reason.explanation
            })
            outcome.notes = report.removed.isEmpty
                ? ["\(item.build.name): left alone, in use or changed since the question"]
                : reasons.sorted().map { "\(item.build.name): \($0)" }
            outcome.notes += report.leftovers
        } catch {
            outcome.notes = ["\(item.build.name): \(error.localizedDescription)"]
        }
        return outcome
    }
}

extension ProjectBuild {
    /// The project's folder name. Names like `ios` and `web` say nothing
    /// alone, so those bring the folder above along.
    var name: String {
        let parts = project.split(separator: "/").map(String.init)
        guard let last = parts.last else { return project }
        let vague: Set<String> = ["ios", "macos", "android", "web", "app", "api", "admin", "frontend", "backend", "server", "client", "landing", "site", "docs", "worker", "build"]
        guard parts.count > 1, vague.contains(last.lowercased()) else { return last }
        return "\(parts[parts.count - 2])/\(last)"
    }
}
