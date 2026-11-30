import SwiftUI
import WinnowKit

/// What sits in the menu bar: free space, and a glyph that changes when it runs
/// short.
///
/// Deliberately the *strict* free figure rather than Finder's. Finder's number
/// includes space macOS merely hopes to purge, which is exactly the optimism
/// that leaves people surprised by a full disk.
struct MenuBarLabelView: View {
    let monitor: SpaceMonitor

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
            if let space = monitor.space {
                Text(ByteFormat.string(space.strictlyFree))
            }
        }
        .accessibilityLabel(accessibilityText)
    }

    private var symbol: String {
        monitor.failure != nil
            ? "externaldrive.trianglebadge.exclamationmark"
            : (monitor.isLow ? "externaldrive.badge.exclamationmark" : "externaldrive")
    }

    private var accessibilityText: String {
        guard let space = monitor.space else { return "Winnow, measuring free space" }
        let amount = ByteFormat.string(space.strictlyFree)
        return monitor.isLow
            ? "Winnow, \(amount) free, running low"
            : "Winnow, \(amount) free"
    }
}
