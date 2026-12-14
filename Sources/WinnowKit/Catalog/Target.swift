import Foundation

/// How much it costs you to get something back after deleting it.
///
/// Every competing tool ships a risk label of some kind. A label alone still
/// leaves the user guessing, which is why they end up deleting nothing. Winnow
/// pairs the tier with ``Target/regeneration`` — the actual command that
/// restores the thing — because what stops people is not knowing the risk, it
/// is not knowing the way back.
public enum Tier: Int, Sendable, Comparable, CaseIterable {
    /// The tool that made it remakes it on its own, without being asked.
    case regenerating = 0
    /// Comes back, but you pay in time or bandwidth the next time you build.
    case rebuildCost = 1
    /// Needs a deliberate command, and the result may not be identical.
    case explicit = 2
    /// Contains things only the user can judge. Never auto-selected.
    case userDecision = 3

    public static func < (lhs: Tier, rhs: Tier) -> Bool { lhs.rawValue < rhs.rawValue }

    public var label: String {
        switch self {
        case .regenerating: return "rebuilds itself"
        case .rebuildCost: return "costs a rebuild"
        case .explicit: return "needs a command"
        case .userDecision: return "your call"
        }
    }
}

/// How the deleted thing comes back.
public enum Regeneration: Sendable {
    /// No action needed; the owning tool notices and recreates it.
    case automatic(detail: String)
    /// Run this to restore it.
    case command(String)
    /// Cannot be scripted; describes what the user has to do.
    case manual(String)
    /// Gone for good. Used only for tier ``Tier/userDecision`` items.
    case none

    /// The command itself, when there is one, for a copy button.
    public var commandText: String? {
        if case .command(let command) = self { return command }
        return nil
    }

    public var advice: String {
        switch self {
        case .automatic(let detail): return "comes back by itself — \(detail)"
        case .command(let command): return "restore with: \(command)"
        case .manual(let detail): return detail
        case .none: return "not recoverable once deleted"
        }
    }
}

/// How quickly a target refills after it is emptied.
///
/// This exists because of a measurement, not a hunch. A clean-up took 118,7 MB
/// out of `~/Library/Caches`; two minutes later the same scan found 52,8 MB
/// back. Reporting those bytes next to a build cache that stays gone until you
/// ask for it treats two very different offers as one number, and the user acts
/// on the number.
///
/// Unlike ``Tier`` and ``Regeneration``, which answer "what does it cost me to
/// get this back", this answers "will it come back whether I want it or not".
/// A cache that returns on its own is not space you reclaimed; it is space you
/// borrowed.
///
/// These are authored judgements about how each tool behaves, not per-machine
/// measurements, and the report says so rather than dressing them up as
/// readings.
public enum Refill: Sendable, Equatable, CaseIterable {
    /// Back within minutes, with nothing asked of you.
    case immediately
    /// Fills again over a day of ordinary use — a browser, an editor.
    case asYouWork
    /// Returns the next time you run the thing that made it.
    case whenYouBuild
    /// Does not come back unless you put it back.
    case staysGone

    /// Short enough to sit at the end of a row, and only where it changes the
    /// reading.
    public var mark: String? {
        self == .immediately ? "refills in minutes" : nil
    }

    public var detail: String {
        switch self {
        case .immediately: return "comes back within minutes, whatever you do"
        case .asYouWork: return "fills again over a day of ordinary use"
        case .whenYouBuild: return "returns the next time you run the tool that made it"
        case .staysGone: return "does not come back unless you put it back"
        }
    }

    /// Whether bytes here belong in a headline figure.
    ///
    /// A total that includes a cache macOS refills before the user finishes
    /// reading the report is not a measurement of what they can reclaim.
    public var isWorthCounting: Bool { self != .immediately }
}

/// One cleanable thing, described well enough that a user can decide without
/// searching the web.
public struct Target: Sendable, Identifiable {
    public var id: String { key }

    public var key: String
    public var title: String
    /// The tool that created it. Shown verbatim, because "who put this here"
    /// is the first thing anyone asks about a folder they do not recognise.
    public var producer: String
    /// Paths to measure. A single `*` component is expanded one level deep;
    /// anything more clever is deliberately not supported, so a rule can never
    /// quietly widen its own reach.
    public var paths: [String]
    public var tier: Tier
    /// How fast it comes back on its own. Required, with no default: a new
    /// target must say, or it would silently claim to stay gone.
    public var refill: Refill
    public var regeneration: Regeneration
    /// What the user will notice after it is gone.
    public var consequence: String
    /// Deletes the directory's contents but keeps the directory itself, for
    /// tools that assume their cache folder exists.
    public var preservesContainer: Bool

    /// For targets Winnow must not delete itself: the command that removes the
    /// thing safely, through the tool that owns it.
    ///
    /// Kept apart from ``regeneration`` on purpose. One answers "how do I get
    /// rid of this", the other "how do I get it back", and collapsing them into
    /// one field is how a UI ends up offering a restore command as if it were a
    /// cleanup button.
    public var cleanupCommand: String?

    /// Where the target came from. Catalog targets are written by hand;
    /// leftovers are found on this Mac (see ``Leftovers``).
    public var origin: Origin

    public enum Origin: Sendable, Equatable {
        case catalog
        /// `bundleID` is the identifier the folders are named after, or, for
        /// a match by folder name, the folder's name.
        case leftover(bundleID: String, confidence: Leftovers.Confidence, lastModified: Date, match: Leftovers.Match = .bundleID)
    }

    /// A newer version of the same thing has replaced this one, and nothing
    /// is running it. The only kind of found item a clean-up includes by
    /// default: what it was for is still here.
    public var isSuperseded: Bool

    /// Apps that must not be running while this is removed, by bundle name.
    public var quitFirst: [String]

    /// The one of ``quitFirst`` that is running, when this was looked up.
    /// Nothing plans or removes the item while this is set.
    public var openApp: String?

    public var isLeftover: Bool {
        if case .leftover = origin { return true }
        return false
    }

    public init(
        key: String,
        title: String,
        producer: String,
        paths: [String],
        tier: Tier,
        refill: Refill,
        regeneration: Regeneration,
        consequence: String,
        preservesContainer: Bool = true,
        cleanupCommand: String? = nil,
        origin: Origin = .catalog,
        isSuperseded: Bool = false,
        quitFirst: [String] = []
    ) {
        self.key = key
        self.title = title
        self.producer = producer
        self.paths = paths
        self.tier = tier
        self.refill = refill
        self.regeneration = regeneration
        self.consequence = consequence
        self.preservesContainer = preservesContainer
        self.cleanupCommand = cleanupCommand
        self.origin = origin
        self.isSuperseded = isSuperseded
        self.quitFirst = quitFirst
    }
}
