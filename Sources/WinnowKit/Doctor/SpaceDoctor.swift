import Foundation

/// Where "low" and "critical" start.
///
/// These are Winnow's thresholds, not Apple's — Apple does not publish one —
/// and every report that uses them says so. The low figure is the same
/// default the menu-bar app turns its icon into a warning at.
public struct LowSpacePolicy: Sendable, Equatable {
    public static let defaultLowGB = 15
    public static let defaultCriticalGB = 5

    public var low: Int64
    public var critical: Int64

    public init(lowGB: Int = defaultLowGB, criticalGB: Int = defaultCriticalGB) {
        low = Int64(lowGB) * 1_000_000_000
        critical = Int64(min(criticalGB, lowGB)) * 1_000_000_000
    }
}

/// Swap in use, read from `vm.swapusage`. macOS keeps swap files on the
/// startup disk's container, so they compete with your files for the same
/// free space.
public struct SwapUsage: Sendable, Equatable {
    public var total: Int64
    public var used: Int64

    public init(total: Int64, used: Int64) {
        self.total = total
        self.used = used
    }

    public static func current() -> SwapUsage? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return SwapUsage(total: Int64(usage.xsu_total), used: Int64(usage.xsu_used))
    }
}

/// Something only a measurement of size can say, with how sure it is.
public struct MeasuredSize: Sendable, Equatable {
    public var bytes: Int64
    /// Parts could not be read, so ``bytes`` is a floor.
    public var isFloor: Bool

    public init(bytes: Int64, isFloor: Bool) {
        self.bytes = bytes
        self.isFloor = isFloor
    }
}

public struct SpaceReport: Sendable, Equatable {
    public enum Level: Sendable, Equatable { case fine, low, critical }

    public var space: VolumeSpace
    public var policy: LowSpacePolicy
    public var level: Level
    /// nil when it could not be read — not zero.
    public var swap: SwapUsage?
    /// Local Time Machine snapshot names; nil when `tmutil` could not answer.
    public var localSnapshots: [String]?
    /// What `/Library/Updates` occupies; nil when it could not be read.
    public var stagedUpdates: MeasuredSize?
    /// Plain statements of what this level of free space puts at risk.
    public var risks: [String]
    public var remedies: [Remedy]
}

/// Diagnoses what a nearly full startup disk is doing to the Mac. Reads only.
public struct SpaceDoctor: Sendable {
    public static let updatesFolder = "/Library/Updates"

    var runner: CommandRunner
    var policy: LowSpacePolicy

    public init(runner: CommandRunner = SystemCommandRunner(), policy: LowSpacePolicy = LowSpacePolicy()) {
        self.runner = runner
        self.policy = policy
    }

    public func diagnose(path: String = "/") throws -> SpaceReport {
        let space = try VolumeSpace.of(path: path)
        return Self.judge(
            space: space,
            policy: policy,
            swap: SwapUsage.current(),
            localSnapshots: localSnapshots(path: path),
            stagedUpdates: Self.measureUpdates()
        )
    }

    func localSnapshots(path: String) -> [String]? {
        guard let output = runner.run("/usr/bin/tmutil", ["listlocalsnapshots", path], timeout: 15).output else {
            return nil
        }
        return Self.parseSnapshots(output)
    }

    /// `tmutil listlocalsnapshots` prints a header line and then one
    /// snapshot name per line.
    static func parseSnapshots(_ output: String) -> [String] {
        output.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("com.apple.TimeMachine.") }
    }

    static func measureUpdates() -> MeasuredSize? {
        guard FileManager.default.fileExists(atPath: updatesFolder) else {
            return MeasuredSize(bytes: 0, isFloor: false)
        }
        let result = DiskScanner().scan(root: updatesFolder)
        if result.rootWasUnreadable { return nil }
        return MeasuredSize(bytes: result.total.allocated, isFloor: !result.actionableGaps.isEmpty)
    }

    static func level(of space: VolumeSpace, policy: LowSpacePolicy) -> SpaceReport.Level {
        // Strict free space, not Finder's figure: purgeable space is released
        // only when macOS decides to, and a write that needs room now does
        // not wait for that.
        if space.strictlyFree < policy.critical { return .critical }
        if space.strictlyFree < policy.low { return .low }
        return .fine
    }

    static func judge(space: VolumeSpace, policy: LowSpacePolicy, swap: SwapUsage?,
                      localSnapshots: [String]?, stagedUpdates: MeasuredSize?) -> SpaceReport {
        let level = level(of: space, policy: policy)
        var risks: [String] = []
        var remedies: [Remedy] = []

        if level != .fine {
            risks.append("macOS updates need free space to download and install. With this little, an update can refuse to start or fail partway.")
            if let swap, swap.total > 0 {
                risks.append("Swap already takes \(ByteFormat.string(swap.total)) on this disk. When memory runs short macOS grows swap into free space; when it cannot, apps slow down and macOS starts asking you to quit them.")
            } else {
                risks.append("When memory runs short macOS grows swap into free space on this disk; when it cannot, apps slow down and macOS starts asking you to quit them.")
            }
            if level == .critical {
                risks.append("This close to empty, a large download, an Xcode build or a growing swap file can use up the rest, and then apps fail to save.")
            }
            remedies.append(Remedy(
                command: "winnow sweep",
                why: "previews what Winnow can move to the Trash; add --apply to do it, then empty the Trash for the space to come back",
                needsAdmin: false
            ))
        }

        if let snapshots = localSnapshots, !snapshots.isEmpty {
            remedies.append(Remedy(
                command: "tmutil thinlocalsnapshots / 999999999999 4",
                why: "asks macOS to thin local Time Machine snapshots now instead of waiting until it needs the space. Copies on your backup disk are not affected",
                // tmutil(8) marks the verbs that need root; this one is not
                // among them.
                needsAdmin: false
            ))
        }

        return SpaceReport(space: space, policy: policy, level: level, swap: swap,
                           localSnapshots: localSnapshots, stagedUpdates: stagedUpdates,
                           risks: risks, remedies: remedies)
    }
}
