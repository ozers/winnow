import SwiftUI
import WinnowKit

/// The cost-of-recovery tier, as a small coloured capsule.
///
/// Colour is a hint, never the message: the row always carries the words too,
/// because a colour alone is unreadable to a chunk of users and meaningless to
/// anyone seeing the app for the first time.
struct TierBadge: View {
    let tier: Tier

    var body: some View {
        Text(tier.label)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.15), in: .rect(cornerRadius: 4))
            .foregroundStyle(tint)
    }

    private var tint: Color {
        switch tier {
        case .regenerating: return .green
        case .rebuildCost: return .blue
        case .explicit: return .orange
        case .userDecision: return .secondary
        }
    }
}

extension Tier {
    /// Longer form, for the expanded row.
    var explanation: String {
        switch self {
        case .regenerating:
            return "The tool that made this rebuilds it on its own."
        case .rebuildCost:
            return "This comes back, but you pay for it in time or bandwidth."
        case .explicit:
            return "Restoring this takes a deliberate command."
        case .userDecision:
            return "Only you can judge this one. Winnow will not preselect it."
        }
    }
}
