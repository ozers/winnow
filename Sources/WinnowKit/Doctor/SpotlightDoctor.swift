import Foundation

/// What `mdutil -s` says about a volume, in its own words.
///
/// The cases are the status strings `mdutil` itself prints; anything else is
/// kept verbatim as ``unrecognised`` rather than guessed at.
public enum IndexingState: Sendable, Equatable {
    case enabled
    case disabled
    /// The sealed system volume. Normal on every Mac since Catalina.
    case readOnly
    case indexingAndSearchingDisabled
    /// Someone put a `.metadata_never_index` file at the volume's root.
    case neverIndexFile
    case noIndex
    case serverDisabled
    case unrecognised(String)

    init(mdutilLine line: String) {
        let text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("Indexing enabled") { self = .enabled }
        else if text.hasPrefix("Indexing disabled") { self = .disabled }
        else if text.hasPrefix("Index is read-only") { self = .readOnly }
        else if text.contains(".metadata_never_index") { self = .neverIndexFile }
        else if text.hasPrefix("Indexing and searching disabled") { self = .indexingAndSearchingDisabled }
        else if text.hasPrefix("No index") { self = .noIndex }
        else if text.hasPrefix("Spotlight server is disabled") { self = .serverDisabled }
        else { self = .unrecognised(text) }
    }

    /// Whether the state leaves open if search works, so it has to be tried.
    var needsProbe: Bool {
        switch self {
        case .enabled, .unrecognised: true
        default: false
        }
    }
}

public struct MdutilStatus: Sendable, Equatable {
    public var path: String
    public var state: IndexingState
}

public enum MdutilParser {
    /// Parses `mdutil -s -a`, which prints each volume as `path:` followed
    /// by one or more tab-indented status lines. The first status line is
    /// the state; later ones are qualifiers `mdutil` sometimes appends.
    public static func parse(_ output: String) -> [MdutilStatus] {
        var result: [MdutilStatus] = []
        var pendingPath: String?
        for raw in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            if line.hasPrefix("\t") || line.hasPrefix(" ") {
                guard let path = pendingPath else { continue }
                result.append(MdutilStatus(path: path, state: IndexingState(mdutilLine: line)))
                pendingPath = nil
            } else if line.hasSuffix(":") {
                pendingPath = String(line.dropLast())
            }
        }
        return result
    }
}

/// Whether Spotlight could find things that are known to be there.
///
/// `mdutil` reports what the volume is *configured* to do. An index can be
/// switched on and still be empty or stale — that is the state people mean
/// by "Spotlight is broken" — so for an enabled volume the doctor also asks
/// for a few items it can see on disk, by exact name, in their own folder.
/// That costs tens of milliseconds; a whole-volume count takes seconds.
public enum SpotlightProbe: Sendable, Equatable {
    case found(String)
    /// None of these, all present on disk for over an hour, came back.
    case missing([String])
    /// No item suitable for asking about, so no conclusion either way.
    case nothingToAsk
    /// `mdfind` did not answer in time, or could not run. Not a pass.
    case unanswered
    /// Not asked, because the state already says the volume is not indexed.
    case notAsked
}

public struct SpotlightVolume: Sendable, Equatable {
    public enum Verdict: Sendable, Equatable {
        /// Indexing is on and found what it was asked for.
        case working
        /// The sealed system volume; read-only is how it is meant to be.
        case expected
        /// Not indexed. On your own files that means search finds nothing.
        case off
        /// Indexing is on, but items that exist were not found.
        case incomplete
        /// The doctor could not tell. Reported as such, never as working.
        case unknown
    }

    public var path: String
    public var name: String
    /// The volume your home folder lives on — where "Spotlight cannot find
    /// my files" actually hurts.
    public var holdsHome: Bool
    public var state: IndexingState
    public var probe: SpotlightProbe
    public var verdict: Verdict
    public var explanation: String
    public var remedies: [Remedy]
}

public struct SpotlightReport: Sendable, Equatable {
    public var volumes: [SpotlightVolume]
    /// Set when `mdutil` itself could not be asked, in which case
    /// ``volumes`` is empty and must not be read as "nothing wrong".
    public var failure: String?
}

/// Diagnoses Spotlight without root, and without changing anything.
public struct SpotlightDoctor: Sendable {
    public static let dataVolume = "/System/Volumes/Data"

    var runner: CommandRunner
    var home: String
    var now: Date
    /// Items younger than this are not used as probes: the indexer may not
    /// have reached them yet, and that is not a fault.
    var settleTime: TimeInterval = 3600

    public init(runner: CommandRunner = SystemCommandRunner(),
                home: String = NSHomeDirectory(),
                now: Date = Date()) {
        self.runner = runner
        self.home = home
        self.now = now
    }

    public func diagnose() -> SpotlightReport {
        let outcome = runner.run("/usr/bin/mdutil", ["-s", "-a"], timeout: 15)
        guard let output = outcome.output else {
            let why: String
            switch outcome {
            case .timedOut: why = "mdutil did not answer within 15 seconds, which itself suggests the Spotlight server is stuck."
            case .failedToLaunch(let error): why = "mdutil could not be started: \(error)"
            case .finished: why = "mdutil gave no output."
            }
            return SpotlightReport(volumes: [], failure: why)
        }
        // mdutil can print a volume twice (the data volume, on macOS 26),
        // and one volume is one row.
        var seen: Set<String> = []
        let statuses = MdutilParser.parse(output)
            .filter { Self.isWorthReporting($0.path) && seen.insert($0.path).inserted }
        if statuses.isEmpty {
            return SpotlightReport(volumes: [], failure: "mdutil answered, but in a form Winnow does not recognise:\n\(output)")
        }
        return SpotlightReport(volumes: statuses.map(examine), failure: nil)
    }

    /// The volumes a person would recognise: their own files, and disks they
    /// attached. Preboot, VM, Recovery and the sealed system volume are
    /// Apple's plumbing; reporting on them only adds noise.
    static func isWorthReporting(_ path: String) -> Bool {
        if path == dataVolume { return true }
        if path == "/" || path.hasPrefix("/System/Volumes/") { return false }
        return true
    }

    func examine(_ status: MdutilStatus) -> SpotlightVolume {
        let holdsHome = status.path == Self.dataVolume
        let probe: SpotlightProbe
        if status.state.needsProbe {
            let scope = holdsHome ? home : status.path
            probe = ask(in: scope)
        } else {
            probe = .notAsked
        }
        let name = Self.volumeName(status.path)
        return Self.judge(path: status.path, name: name, holdsHome: holdsHome,
                          state: status.state, probe: probe)
    }

    // MARK: - Probing

    func ask(in scope: String) -> SpotlightProbe {
        let candidates = Self.probeCandidates(in: scope, now: now, settleTime: settleTime)
        guard !candidates.isEmpty else { return .nothingToAsk }
        var answeredAny = false
        for name in candidates {
            let outcome = runner.run(
                "/usr/bin/mdfind",
                ["-count", "-onlyin", scope, "kMDItemFSName == \"\(name)\""],
                timeout: 10
            )
            guard let output = outcome.output else { continue }
            answeredAny = true
            if let count = Int(output.trimmingCharacters(in: .whitespacesAndNewlines)), count > 0 {
                return .found(name)
            }
        }
        return answeredAny ? .missing(candidates) : .unanswered
    }

    /// Up to three visible items directly inside `scope`, settled long
    /// enough that the indexer should know them.
    static func probeCandidates(in scope: String, now: Date, settleTime: TimeInterval) -> [String] {
        let url = URL(fileURLWithPath: scope)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.creationDateKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let usable = entries.compactMap { entry -> (String, Date)? in
            let values = try? entry.resourceValues(forKeys: [.creationDateKey, .isHiddenKey])
            guard values?.isHidden != true, let created = values?.creationDate else { return nil }
            return (entry.lastPathComponent, created)
        }
        return pickProbes(usable, now: now, settleTime: settleTime)
    }

    /// Pure so the selection rules can be tested without a filesystem.
    static func pickProbes(_ entries: [(name: String, created: Date)], now: Date,
                           settleTime: TimeInterval, limit: Int = 3) -> [String] {
        entries
            .filter { now.timeIntervalSince($0.created) >= settleTime }
            .map(\.name)
            // ~/Library is kept out of the index by design; asking for it
            // would report a working index as broken.
            .filter { $0 != "Library" }
            // Characters that mean something inside an mdfind query.
            .filter { name in !name.contains { "\"\\*?".contains($0) } }
            .sorted()
            .prefix(limit)
            .map { $0 }
    }

    // MARK: - Judgement

    static func judge(path: String, name: String, holdsHome: Bool,
                      state: IndexingState, probe: SpotlightProbe) -> SpotlightVolume {
        let quoted = shellQuoted(path)
        let turnOn = Remedy(
            command: "sudo mdutil -i on \(quoted)",
            why: "turns indexing back on; Spotlight then builds the index in the background, and search stays incomplete until it finishes",
            needsAdmin: true
        )
        let rebuild = Remedy(
            command: "sudo mdutil -E \(quoted)",
            why: "erases this volume's index and rebuilds it from scratch; search is incomplete until the rebuild finishes",
            needsAdmin: true
        )

        var verdict: SpotlightVolume.Verdict
        var explanation: String
        var remedies: [Remedy] = []

        switch state {
        case .readOnly:
            verdict = .expected
            explanation = "The sealed system volume. Its index is read-only by design."
        case .disabled, .indexingAndSearchingDisabled, .noIndex:
            verdict = .off
            explanation = holdsHome
                ? "Spotlight is not indexing the volume your files are on, so searching for your own documents finds nothing. Winnow cannot tell whether this was turned off on purpose."
                : "Not indexed. Normal for disk images and backup disks; a problem only if you expect to search this disk."
            remedies = [turnOn]
        case .neverIndexFile:
            verdict = .off
            explanation = "A .metadata_never_index file at the root of this volume tells Spotlight to stay out. Someone put it there deliberately; delete it only if you want this disk searchable."
            remedies = [Remedy(
                command: "rm \(shellQuoted(path + "/.metadata_never_index"))",
                why: "removes the opt-out file; indexing starts when the volume is next mounted",
                needsAdmin: false
            )]
        case .serverDisabled:
            verdict = .off
            explanation = "The Spotlight server itself is switched off. Winnow does not know a safe single command to undo every way that can happen, so it is reporting rather than guessing."
        case .unrecognised(let text):
            // "Error: unknown indexing state." is one mdutil really prints,
            // for a volume it has no answer about. So search is tried, and
            // what that shows is the answer.
            let said = "macOS gives no indexing state for this disk (mdutil said \"\(text.trimmingCharacters(in: CharacterSet(charactersIn: ".")))\")"
            switch probe {
            case .found(let item):
                verdict = .working
                explanation = "\(said), but Spotlight found \"\(item)\" where it is, so search works."
            case .missing(let items):
                verdict = .incomplete
                let list = items.map { "\"\($0)\"" }.joined(separator: ", ")
                explanation = "\(said), and Spotlight did not find \(list), which exist and are over an hour old. Restart the Mac first: that starts Spotlight afresh and erases nothing. If this is still here an hour later, run these in order."
                remedies = [turnOn, rebuild]
            case .unanswered, .nothingToAsk, .notAsked:
                verdict = .unknown
                explanation = "\(said), and Winnow could not try a search here, so it makes no claim either way."
            }
        case .enabled:
            switch probe {
            case .found(let item):
                verdict = .working
                explanation = "Indexing is on, and Spotlight found \"\(item)\" where it is."
            case .missing(let items):
                verdict = .incomplete
                let list = items.map { "\"\($0)\"" }.joined(separator: ", ")
                explanation = "Indexing is on, but Spotlight did not find \(list), which exist and are over an hour old. Either the index is damaged or stale, it is still being rebuilt, or that folder is excluded under System Settings → Spotlight → Search Privacy. Check the last one first; it is not a fault."
                remedies = [rebuild]
            case .unanswered:
                verdict = .unknown
                explanation = "Indexing is on, but mdfind did not answer in time, so Winnow cannot say whether the index works."
            case .nothingToAsk:
                verdict = .unknown
                explanation = "Indexing is on. Nothing here was old enough to ask Spotlight about, so Winnow has not checked that the index answers."
            case .notAsked:
                verdict = .unknown
                explanation = "Indexing is on; the index was not checked."
            }
        }
        return SpotlightVolume(path: path, name: name, holdsHome: holdsHome, state: state,
                               probe: probe, verdict: verdict, explanation: explanation,
                               remedies: remedies)
    }

    static func volumeName(_ path: String) -> String {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeNameKey])
        return values?.volumeName ?? (path as NSString).lastPathComponent
    }

    /// Quotes a path for pasting into a shell, only when it needs it.
    static func shellQuoted(_ path: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-+"))
        if path.unicodeScalars.allSatisfy(safe.contains) { return path }
        return "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
