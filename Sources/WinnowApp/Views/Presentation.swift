import AppKit
import SwiftUI
import WinnowKit

// How catalog facts are drawn. Nothing here decides anything: the tier, the
// refill class and the clean-up selection all come from WinnowKit, and this only
// picks a symbol, a colour and three words for each.

extension Tier {
    var tint: Color {
        switch self {
        case .regenerating: return .green
        case .rebuildCost: return .blue
        case .explicit: return .orange
        case .userDecision: return .gray
        }
    }

    var symbol: String {
        switch self {
        case .regenerating: return "arrow.triangle.2.circlepath"
        case .rebuildCost: return "hammer"
        case .explicit: return "terminal"
        case .userDecision: return "person.crop.circle.badge.questionmark"
        }
    }

    var shortLabel: String {
        switch self {
        case .regenerating: return "Rebuilds itself"
        case .rebuildCost: return "Costs a rebuild"
        case .explicit: return "Needs a command"
        case .userDecision: return "Your call"
        }
    }
}

extension Refill {
    var symbol: String {
        switch self {
        case .immediately: return "bolt"
        case .asYouWork: return "clock"
        case .whenYouBuild: return "hammer"
        case .staysGone: return "checkmark.circle"
        }
    }

    var shortLabel: String {
        switch self {
        case .immediately: return "In minutes"
        case .asYouWork: return "As you work"
        case .whenYouBuild: return "On next build"
        case .staysGone: return "Never"
        }
    }
}

extension Target {
    /// A symbol for the tool that made this, chosen from the catalog key so a
    /// new target gets a sensible one without anyone remembering to add it.
    var symbol: String {
        let family = key.split(separator: ".").first.map(String.init) ?? key
        switch family {
        case "xcode", "swiftpm", "carthage", "cocoapods": return "hammer"
        case "simulator": return "iphone"
        case "android": return "smartphone"
        case "flutter", "pub": return "square.stack.3d.up"
        case "npm", "yarn", "pnpm", "bun", "pip", "uv", "python", "cargo", "go",
             "gradle", "maven", "homebrew":
            return "shippingbox"
        case "playwright", "puppeteer", "browser", "electron": return "globe"
        case "docker": return "cube.box"
        case "jetbrains", "vscode": return "chevron.left.forwardslash.chevron.right"
        case "huggingface", "ollama": return "brain"
        case "trash": return "trash"
        case "saved-state": return "macwindow"
        case "leftover": return "app.dashed"
        case "appcache": return "macwindow"
        case "backup": return "iphone"
        case "editor": return "puzzlepiece.extension"
        case "sandbox": return "lock.rectangle.stack"
        case "adobe": return "film"
        case "unity": return "cube"
        case "user": return key.hasSuffix("logs") ? "doc.text" : "archivebox"
        default: return "folder"
        }
    }
}

extension Finding {
    /// How this item is removed, in three words and a symbol.
    var removal: (label: String, symbol: String) {
        if isAdviceOnly { return ("Its own tool", "wrench.and.screwdriver") }
        if !CleanupProposal(findings: [self]).isEmpty { return ("Clean Up", "sparkles") }
        return ("Your say-so", "hand.tap")
    }
}

/// A target's symbol on a tinted square, the way System Settings draws one.
struct IconTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 44

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.15), in: .rect(cornerRadius: size * 0.24))
            .accessibilityHidden(true)
    }
}

/// One fact as a symbol, a value and a small caption: what a paragraph was
/// saying, in the space of a glance.
struct FactTile: View {
    let caption: String
    let value: String
    let symbol: String
    var tint: Color = .secondary
    /// The sentence behind the value, for whoever hovers.
    var detail: String?

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(tint)
                .frame(height: 26)
            Text(value)
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
        .help(detail ?? value)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(caption): \(value)")
        .accessibilityHint(detail ?? "")
    }
}

/// The "More…" button every pane uses to keep its prose out of the way.
struct MoreButton: View {
    @Binding var isExpanded: Bool

    var body: some View {
        Button(isExpanded ? "Less" : "More…") {
            withAnimation(.snappy(duration: 0.25)) { isExpanded.toggle() }
        }
        // Drawn in SwiftUI rather than with `.link`, whose AppKit control
        // the snapshot harness renders as a placeholder.
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
    }
}

/// A thin bar showing a share of something.
struct ShareBar: View {
    let fraction: Double
    var tint: Color = .accentColor

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(tint)
                    .frame(width: max(4, geometry.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 6)
    }
}

extension CleanupProposal.Group {
    var title: String {
        switch self {
        case .trash: return "Empty the Trash"
        case .caches: return "Caches"
        case .rebuilds: return "Build caches"
        case .leftovers: return "Removed apps' leftovers"
        }
    }

    var symbol: String {
        switch self {
        case .trash: return "trash"
        case .caches: return "arrow.triangle.2.circlepath"
        case .rebuilds: return "shippingbox"
        case .leftovers: return "app.dashed"
        }
    }

    var tint: Color {
        switch self {
        case .trash: return .red
        case .caches: return .green
        case .rebuilds: return .blue
        case .leftovers: return .purple
        }
    }

    /// One short line. For the Trash it is the consequence, because that is
    /// the one group where the consequence cannot be taken back; for the
    /// others it is what is in them.
    func caption(for bucket: CleanupProposal.Bucket) -> String {
        switch self {
        case .trash:
            return "Can't be undone"
        case .caches, .rebuilds:
            // One short line: past two names it would be cut off mid-word,
            // so the biggest is named and the rest counted.
            let titles = bucket.findings
                .sorted { $0.total.reclaimable > $1.total.reclaimable }
                .map(\.target.title)
            guard titles.count > 2 else { return titles.joined(separator: ", ") }
            return "\(titles[0]) and \(titles.count - 1) more"
        case .leftovers:
            // The one thing to know before switching it on; which apps is
            // in the window's list.
            return "Data lost"
        }
    }
}

// MARK: - Liquid Glass

// macOS 26 draws these with the system's glass. Earlier systems have no such
// material, so each falls back to the plain fill or the standard prominent
// button the app used before — the layout is the same either way.

extension View {
    /// A raised panel: glass where the system has it, a quiet fill where it
    /// does not.
    @ViewBuilder
    func glassCard(cornerRadius: CGFloat) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            background(Color.primary.opacity(0.06), in: .rect(cornerRadius: cornerRadius))
        }
    }

    /// The one button a surface is about.
    @ViewBuilder
    func primaryActionStyle() -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent)
        }
    }

    /// A small round control, such as the panel's rescan and quit buttons.
    @ViewBuilder
    func glassControl() -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.interactive(), in: .circle)
        } else {
            background(Color.primary.opacity(0.06), in: .circle)
        }
    }
}

/// Groups glass shapes so the system blends and morphs them as one surface,
/// and is simply its content where there is no glass.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder let content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// The one System Settings pane Winnow sends people to.
enum SystemSettings {
    @MainActor
    static func openFullDiskAccess() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        NSWorkspace.shared.open(url)
    }

    /// Whether this process can list the Trash: the one place in the
    /// catalog that needs Full Disk Access and always exists.
    static var canReadTrash: Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/.Trash")) != nil
    }
}
