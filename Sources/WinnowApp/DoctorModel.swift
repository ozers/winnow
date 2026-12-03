import Foundation
import Observation
import WinnowKit

/// The same checks as `winnow doctor`, run when the pane is opened and kept
/// until asked again. Every one of them only reads.
@Observable
@MainActor
final class DoctorModel {
    /// Everything the checks found, at one moment.
    struct Report: Sendable {
        /// nil with ``spaceFailure`` set when the volume could not be asked.
        var space: SpaceReport?
        var spaceFailure: String?
        var spotlight: SpotlightReport
        var systemOrphans: [LaunchItems.Item]
        var userOrphans: [LaunchItems.Item]
        var homeProjects: [HomeProjectDoctor.Group]
        var checkedAt: Date
    }

    enum Phase {
        case idle
        case checking
        case done(Report)
    }

    private(set) var phase: Phase = .idle

    var isChecking: Bool {
        if case .checking = phase { return true }
        return false
    }

    /// Runs the checks the first time the pane is shown.
    func startIfNeeded(lowGB: Int) {
        if case .idle = phase { start(lowGB: lowGB) }
    }

    func start(lowGB: Int) {
        guard !isChecking else { return }
        phase = .checking
        // The same lines as the menu bar icon, so the two never disagree
        // about whether space is low.
        let policy = LowSpacePolicy(lowGB: lowGB, criticalGB: min(LowSpacePolicy.defaultCriticalGB, lowGB))
        let work = Task.detached(priority: .userInitiated) { () -> Report in
            // Spotlight's probe and tmutil can each take a few seconds; they
            // run side by side.
            async let spotlight = SpotlightDoctor().diagnose()
            async let space = Result { try SpaceDoctor(policy: policy).diagnose() }
            async let homeProjects = HomeProjectDoctor().diagnose()
            let systemOrphans = LaunchItems.currentSystemOrphans()
            let userOrphans = LaunchItems.orphans(in: ProtectedPaths.expand(LaunchItems.userFolder))

            let spaceResult = await space
            return Report(
                space: try? spaceResult.get(),
                spaceFailure: spaceResult.failureDescription,
                spotlight: await spotlight,
                systemOrphans: systemOrphans,
                userOrphans: userOrphans,
                homeProjects: await homeProjects,
                checkedAt: .now
            )
        }
        Task {
            phase = .done(await work.value)
        }
    }
}

private extension Result where Failure == any Error {
    var failureDescription: String? {
        if case .failure(let error) = self { return error.localizedDescription }
        return nil
    }
}
