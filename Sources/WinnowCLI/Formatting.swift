import Foundation
import WinnowKit

enum Format {
    /// Base-10 units, matching what Finder and About This Mac report. Using
    /// base-2 here would make Winnow's numbers disagree with the rest of macOS
    /// for no benefit.
    static func bytes(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        return formatter.string(fromByteCount: value)
    }

    static func pad(_ text: String, _ width: Int) -> String {
        text.count >= width
            ? text
            : text + String(repeating: " ", count: width - text.count)
    }

    static func padLeft(_ text: String, _ width: Int) -> String {
        text.count >= width
            ? text
            : String(repeating: " ", count: width - text.count) + text
    }

    static let bold = "\u{1B}[1m"
    static let dim = "\u{1B}[2m"
    static let reset = "\u{1B}[0m"

    static func styled(_ text: String, _ code: String) -> String {
        isatty(STDOUT_FILENO) == 1 ? code + text + reset : text
    }

    static func tierMark(_ tier: Tier) -> String {
        switch tier {
        case .regenerating: return "safe"
        case .rebuildCost: return "rebuild"
        case .explicit: return "command"
        case .userDecision: return "yours"
        }
    }

    /// Spells out the gap between the three size figures when they disagree
    /// enough to matter. Silent when they agree, so the normal case stays quiet.
    static func discrepancy(_ total: ByteTotal) -> String? {
        var notes: [String] = []
        let cloneGap = total.allocated - total.reclaimable
        if cloneGap > 100 * 1_000_000 {
            notes.append("\(bytes(cloneGap)) is shared with clones or snapshots and will not free up")
        }
        let sparseGap = total.logical - total.allocated
        if sparseGap > 1_000_000_000 {
            notes.append("\(bytes(sparseGap)) is sparse — claimed but never written")
        }
        if total.hardLinkedBytes > 100 * 1_000_000 {
            notes.append("\(bytes(total.hardLinkedBytes)) sits behind extra hard links and is counted once")
        }
        if total.unverifiedBytes > 0 {
            notes.append("\(bytes(total.unverifiedBytes)) could not be checked for clones, so the figure is a floor")
        }
        return notes.isEmpty ? nil : notes.joined(separator: "; ")
    }
}
