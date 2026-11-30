import Foundation

/// One place that turns bytes into text, so the CLI and the app can never
/// disagree about the size of the same thing.
public enum ByteFormat {
    /// Base-10 units, matching Finder and About This Mac. Base-2 would make
    /// Winnow's numbers argue with the rest of macOS for no gain.
    public static func string(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        return formatter.string(fromByteCount: value)
    }
}
