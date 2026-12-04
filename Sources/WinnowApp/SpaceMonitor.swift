import Foundation
import Observation
import WinnowKit

/// Keeps the menu bar number current.
///
/// Polling rather than watching: free space moves for reasons no single
/// FSEvents stream covers — another volume's snapshots, Spotlight reindexing,
/// a download finishing — and a cheap `statfs` every few seconds is far less
/// machinery than trying to observe all of them. Revisit if the cost ever
/// shows up in a profile; it does not today.
@Observable
@MainActor
final class SpaceMonitor {
    private(set) var space: VolumeSpace?
    private(set) var failure: String?

    /// Below this, the menu bar switches to a warning glyph.
    var lowSpaceThreshold: Int64 {
        get { Int64(UserDefaults.standard.integer(forKey: Self.thresholdKey).nonZero ?? LowSpacePolicy.defaultLowGB) * 1_000_000_000 }
        set { UserDefaults.standard.set(Int(newValue / 1_000_000_000), forKey: Self.thresholdKey) }
    }

    private static let thresholdKey = "lowSpaceThresholdGB"
    private let path: String

    init(path: String = "/") {
        self.path = path
    }

    var isLow: Bool {
        guard let space else { return false }
        return space.strictlyFree < lowSpaceThreshold
    }

    func refresh() {
        do {
            let fresh = try VolumeSpace.of(path: path)
            // Assigning an unchanged value would still invalidate every view
            // observing it, several times a minute, for nothing.
            if fresh != space { space = fresh }
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }

    /// Shows a fixed reading instead of the volume's. Only the snapshot
    /// harness's demo mode calls this.
    func show(_ fixed: VolumeSpace) {
        space = fixed
        failure = nil
    }

    /// Drives ``refresh()`` until the surrounding view goes away.
    func monitor(interval: Duration = .seconds(10)) async {
        while !Task.isCancelled {
            refresh()
            try? await Task.sleep(for: interval)
        }
    }
}

private extension Int {
    var nonZero: Int? { self == 0 ? nil : self }
}
