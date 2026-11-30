import Foundation

/// What came back after a clean-up, measured on this Mac.
///
/// ``Refill`` is a judgement written into the catalog. This is the reading
/// that checks it: how many bytes were in a cleaned path the last time it was
/// surveyed, against how many were there straight after the clean-up.
public struct RefillObservation: Sendable, Equatable {
    public var cleanedAt: Date
    public var elapsed: TimeInterval
    /// What the clean-up moved out.
    public var moved: Int64
    /// What has accumulated since, over the baseline the clean-up left.
    public var returned: Int64

    /// Share of what was moved that is back. Above 1 when the place now holds
    /// more than was ever taken out of it.
    public var fraction: Double {
        moved > 0 ? Double(returned) / Double(moved) : 0
    }

    /// One sentence, shared by the CLI and the app so they word the same
    /// reading the same way.
    ///
    /// It says what was seen and when, and stops there. It does not turn one
    /// reading into a rate: a Mac that slept through most of the interval
    /// refilled nothing while asleep, and "per hour" would hide that.
    public var summary: String {
        let after = "\(Self.duration(elapsed)) after the last clean-up"
        guard returned > 0 else {
            return "nothing back \(after)"
        }
        // "300 MB of 7 MB back" reads as nonsense, and a percentage past 100
        // makes it look like an error. More than was taken out is not a return,
        // it is accumulation, and the sentence says that instead.
        guard returned <= moved else {
            return "\(ByteFormat.string(returned)) built up \(after), which moved \(ByteFormat.string(moved))"
        }
        let percent = Int((fraction * 100).rounded())
        return "\(ByteFormat.string(returned)) of \(ByteFormat.string(moved)) back \(after) (\(percent)%)"
    }

    /// The same reading in a few words, for a row that also draws it.
    public var shortSummary: String {
        let after = "after \(Self.duration(elapsed))"
        if returned <= 0 { return "Nothing back \(after)" }
        if returned > moved { return "\(ByteFormat.string(returned)) built up \(after)" }
        return "\(Int((fraction * 100).rounded()))% back \(after)"
    }

    /// Coarse on purpose. "2 minutes" and "3 days" are what a reader needs;
    /// "2 minutes 14 seconds" claims a precision one reading does not have.
    static func duration(_ seconds: TimeInterval) -> String {
        func unit(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return unit(max(1, minutes), "minute") }
        let hours = minutes / 60
        if hours < 48 { return unit(hours, "hour") }
        return unit(hours / 24, "day")
    }
}

/// A record of what each clean-up left behind, so a later survey can say how much
/// came back.
///
/// One entry per cleaned path, replaced by the next clean-up of that path. It holds
/// catalog keys, paths under the user's home and byte counts, stays on this
/// Mac, and is never sent anywhere.
public struct RefillLedger: Sendable, Equatable, Codable {

    public struct Entry: Sendable, Equatable, Codable {
        public var targetKey: String
        public var path: String
        public var cleanedAt: Date
        /// What the clean-up moved out of ``path``.
        public var moved: Int64
        /// What a scan found in ``path`` straight after the clean-up: entries
        /// macOS would not let go of, and whatever refilled while the clean-up
        /// was still running.
        ///
        /// Measured, not assumed to be zero. `~/Library/Caches` keeps a dozen
        /// protected entries through every clean-up, and a baseline of zero would
        /// report those as refill the first time anyone looked.
        public var residual: Int64

        public init(targetKey: String, path: String, cleanedAt: Date, moved: Int64, residual: Int64) {
            self.targetKey = targetKey
            self.path = path
            self.cleanedAt = cleanedAt
            self.moved = moved
            self.residual = residual
        }
    }

    /// Keyed by path.
    public private(set) var entries: [String: Entry]

    /// How baselines were measured. A baseline only compares with a reading
    /// taken the same way, so when the measure changes, older entries are
    /// dropped on load rather than compared across it.
    ///
    /// 2: a container's own bytes, without entries other targets own.
    public private(set) var schema: Int = Self.currentSchema
    static let currentSchema = 2

    /// Readings younger than this say nothing. A survey that runs straight
    /// after a clean-up — the app refreshes its list the moment one finishes —
    /// would otherwise report "nothing back after 1 minute" for every cache
    /// that genuinely refills in five.
    public static let minimumElapsed: TimeInterval = 60

    public init(entries: [Entry] = []) {
        self.entries = Dictionary(entries.map { ($0.path, $0) }, uniquingKeysWith: { $1 })
    }

    // MARK: - Recording

    /// Notes what `report` removed, with a baseline scanned now.
    ///
    /// - Parameter scan: measures one path the way a survey will measure it
    ///   later. Injectable for tests; the default is the survey's own.
    public mutating func record(
        _ report: DeletionReport,
        at date: Date = .now,
        scan: (_ path: String, _ targetKey: String) -> ByteTotal? = { TargetSurvey.scanAsSurveyed($0, for: $1) }
    ) {
        guard !report.wasDryRun else { return }
        for outcome in report.removed {
            // The path was emptied again, so any older baseline for it is
            // stale whatever happens next.
            entries[outcome.path] = nil
            // Nothing moved means no "of N" to measure a return against.
            guard outcome.movedBytes > 0 else { continue }
            // No baseline we could read means no reading later, rather than a
            // reading against an assumed zero.
            guard let residual = scan(outcome.path, outcome.targetKey) else { continue }
            entries[outcome.path] = Entry(
                targetKey: outcome.targetKey,
                path: outcome.path,
                cleanedAt: date,
                moved: outcome.movedBytes,
                residual: residual.reclaimable
            )
        }
    }

    // MARK: - Reading

    /// How much of the last clean-up of this finding's target is back, or `nil`
    /// when that cannot be said honestly.
    ///
    /// A target can span several paths. Only the most recent clean counts, and
    /// only if every path it touched was readable this time: summing the paths
    /// that could be read would report a partial return as the whole of it.
    public func observation(for finding: Finding, now: Date = .now) -> RefillObservation? {
        let mine = entries.values.filter { $0.targetKey == finding.target.key }
        guard let latest = mine.map(\.cleanedAt).max() else { return nil }

        let elapsed = now.timeIntervalSince(latest)
        // Negative when the clock was moved back; tiny when nothing has had a
        // chance to happen. Neither is a reading.
        guard elapsed >= Self.minimumElapsed else { return nil }

        var moved: Int64 = 0
        var returned: Int64 = 0
        for entry in mine where entry.cleanedAt == latest {
            guard let now = finding.asScanned[entry.path] else { return nil }
            moved += entry.moved
            // Per path, so a folder the user emptied by hand cannot cancel out
            // one that refilled.
            returned += max(0, now.reclaimable - entry.residual)
        }
        return RefillObservation(cleanedAt: latest, elapsed: elapsed, moved: moved, returned: returned)
    }

    // MARK: - Storage

    /// `~/Library/Application Support/Winnow/refill-ledger.json`.
    ///
    /// Application Support is on the never-delete floor, so no catalog entry
    /// can clean the ledger away along with the caches it describes.
    public static var defaultURL: URL {
        URL(fileURLWithPath: ProtectedPaths.expand("~/Library/Application Support/Winnow/refill-ledger.json"))
    }

    /// The ledger at `url`, or an empty one. A missing or unreadable file
    /// costs the readings it held and nothing else: no observation is better
    /// than one against a baseline that could not be read back.
    public static func load(from url: URL = defaultURL) -> RefillLedger {
        guard let data = try? Data(contentsOf: url),
              let ledger = try? decoder.decode(RefillLedger.self, from: data),
              ledger.schema == currentSchema
        else { return RefillLedger() }
        return ledger
    }

    public func save(to url: URL = defaultURL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Self.encoder.encode(self).write(to: url, options: .atomic)
    }

    /// Load, record, save — what both front ends do after a clean-up.
    public static func recordClean(_ report: DeletionReport, at url: URL = defaultURL) throws {
        var ledger = load(from: url)
        ledger.record(report)
        try ledger.save(to: url)
    }

    /// Readable by a person who opens the file to see what Winnow keeps.
    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
