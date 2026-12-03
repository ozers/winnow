import AppKit
import SwiftUI
import WinnowKit

/// `winnow doctor` in the window: what a clean-up can't fix.
///
/// Built to be glanced at. Every check is one line: a mark, what is wrong in
/// a few words, and the thing it is about. Problems come first; the reasons
/// and the commands to fix them are folded under each, opened only by
/// someone who wants them. Winnow never runs those commands.
struct DoctorPane: View {
    let state: AppState

    private var model: DoctorModel { state.doctor }

    private var lowGB: Int {
        max(1, Int(state.monitor.lowSpaceThreshold / 1_000_000_000))
    }

    var body: some View {
        PaneScaffold {
            Card {
                header
            }

            switch model.phase {
            case .idle, .checking:
                Card {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Checking…")
                            .foregroundStyle(.secondary)
                    }
                }
            case .done(let report):
                let checks = Check.all(in: report, lowGB: lowGB)
                let problems = checks.filter { $0.status.needsALook }
                let fine = checks.filter { !$0.status.needsALook }
                if !problems.isEmpty {
                    CardTitle("Needs a look")
                    Card {
                        CardRows(data: problems, id: \.id) { CheckRow(check: $0) }
                    }
                }
                if !fine.isEmpty {
                    CardTitle("Fine")
                    Card {
                        CardRows(data: fine, id: \.id) { CheckRow(check: $0) }
                    }
                }
            }
        }
        .task { model.startIfNeeded(lowGB: lowGB) }
    }

    private var header: some View {
        HStack(spacing: 14) {
            IconTile(symbol: "stethoscope", tint: .teal)
            VStack(alignment: .leading, spacing: 2) {
                Text("Checkup")
                    .font(.title2.weight(.semibold))
                Text(summary)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button("Check Again", systemImage: "arrow.clockwise") {
                model.start(lowGB: lowGB)
            }
            .disabled(model.isChecking)
        }
    }

    private var summary: String {
        guard case .done(let report) = model.phase else { return "What a clean-up can't fix." }
        let count = Check.all(in: report, lowGB: lowGB).filter(\.status.needsALook).count
        switch count {
        case 0: return "Nothing needs a look."
        case 1: return "1 thing needs a look. Winnow only reads; fixes are yours to run."
        default: return "\(count) things need a look. Winnow only reads; fixes are yours to run."
        }
    }
}

// MARK: - Checks

/// One line of the checkup, and what is folded under it.
private struct Check: Identifiable {
    let id: String
    var status: Status
    var title: String
    var subtitle: String?
    /// The longer story, shown when opened.
    var explanation: String?
    var facts: [(value: String, text: String)] = []
    var items: [(name: String, detail: String, path: String?)] = []
    var remedies: [Remedy] = []

    var hasDetails: Bool {
        explanation != nil || !facts.isEmpty || !items.isEmpty || !remedies.isEmpty
    }

    static func all(in report: DoctorModel.Report, lowGB: Int) -> [Check] {
        space(report, lowGB: lowGB) + spotlight(report.spotlight)
            + background(system: report.systemOrphans, user: report.userOrphans)
            + home(report.homeProjects)
    }

    // MARK: Free space

    private static func space(_ report: DoctorModel.Report, lowGB: Int) -> [Check] {
        guard let space = report.space else {
            return [Check(id: "space", status: .unknown, title: "Couldn't check free space", subtitle: report.spaceFailure)]
        }
        let free = ByteFormat.string(space.space.strictlyFree)
        var facts: [(String, String)] = [(free, "free now")]
        if space.space.purgeable > 0 {
            facts.append((ByteFormat.string(space.space.purgeable), "purgeable, when macOS decides"))
        }
        facts.append((space.swap.map { ByteFormat.string($0.total) } ?? "Unknown", "swap"))
        facts.append((space.localSnapshots.map { $0.isEmpty ? "None" : "\($0.count)" } ?? "Unknown", "Time Machine snapshots"))
        if let updates = space.stagedUpdates {
            facts.append((ByteFormat.string(updates.bytes) + (updates.isFloor ? "+" : ""), "macOS update downloads"))
        }
        // `winnow clean` is this window's Clean Up button.
        let remedies = space.remedies.filter { !$0.command.hasPrefix("winnow ") }

        switch space.level {
        case .fine:
            return [Check(id: "space", status: .good, title: "Free space", subtitle: "\(free) free", facts: facts, remedies: remedies)]
        case .low, .critical:
            return [Check(
                id: "space",
                status: space.level == .critical ? .bad : .warning,
                title: space.level == .critical ? "Almost out of space" : "Free space is low",
                subtitle: "\(free) free, under your \(lowGB) GB line",
                explanation: space.risks.joined(separator: " "),
                facts: facts,
                remedies: remedies
            )]
        }
    }

    // MARK: Spotlight

    private static func spotlight(_ report: SpotlightReport) -> [Check] {
        if let failure = report.failure {
            return [Check(id: "spotlight", status: .unknown, title: "Couldn't check Spotlight", explanation: failure)]
        }
        return report.volumes.map { volume in
            let name = volume.holdsHome ? "\(volume.name), your files" : volume.name
            var check = Check(id: "spotlight:" + volume.path, status: .good, title: "Spotlight", subtitle: name)
            switch volume.verdict {
            case .working:
                check.subtitle = "\(name): works"
            case .expected:
                check.subtitle = "\(name): read-only, as designed"
            case .off where !volume.holdsHome:
                check.status = .neutral
                check.subtitle = "\(name): not searched, fine for backups and disk images"
                check.remedies = volume.remedies
            case .off:
                check.status = .bad
                check.title = "Spotlight is off for your files"
                check.explanation = volume.explanation
                check.remedies = volume.remedies
            case .incomplete:
                check.status = .bad
                check.title = "Spotlight can't find your files"
                check.explanation = volume.explanation
                check.remedies = volume.remedies
            case .unknown:
                check.status = .unknown
                check.title = "Spotlight: couldn't tell"
                check.explanation = volume.explanation
            }
            return check
        }
    }

    // MARK: Background items

    private static func background(system: [LaunchItems.Item], user: [LaunchItems.Item]) -> [Check] {
        var checks: [Check] = []
        func items(_ list: [LaunchItems.Item]) -> [(String, String, String?)] {
            list.map { ($0.label, "starts " + ($0.program as NSString).abbreviatingWithTildeInPath + ", which is gone", nil) }
        }
        if !user.isEmpty {
            checks.append(Check(
                id: "agents:user",
                status: .warning,
                title: "\(user.count) login item\(user.count == 1 ? "" : "s") start\(user.count == 1 ? "s" : "") a missing program",
                subtitle: user.map(\.label).joined(separator: ", "),
                explanation: "Each is listed under Left by removed apps, where it can be moved to the Trash.",
                items: items(user)
            ))
        }
        if !system.isEmpty {
            checks.append(Check(
                id: "agents:system",
                status: .warning,
                title: "\(system.count) system item\(system.count == 1 ? "" : "s") start\(system.count == 1 ? "s" : "") a missing program",
                subtitle: system.map(\.label).joined(separator: ", "),
                explanation: "launchd retries them at every start. They take no space; removing them needs an administrator.",
                items: items(system),
                remedies: system.flatMap(LaunchItems.remedies(for:))
            ))
        }
        if checks.isEmpty {
            checks.append(Check(id: "agents", status: .good, title: "Background items", subtitle: "none start a missing program"))
        }
        return checks
    }

    // MARK: Home folder

    private static func home(_ groups: [HomeProjectDoctor.Group]) -> [Check] {
        guard !groups.isEmpty else {
            return [Check(id: "home", status: .good, title: "Home folder", subtitle: "no stray project files")]
        }
        return groups.map { group in
            Check(
                id: "home:" + group.ecosystem.name,
                status: .warning,
                title: "\(group.ecosystem.name) files in your home folder",
                subtitle: group.ecosystem.summary,
                explanation: group.ecosystem.hazard,
                items: group.found.map { found in
                    var detail: [String] = []
                    if found.isFolder { detail.append(found.bytes.map(ByteFormat.string) ?? "size unknown") }
                    if !found.dependencies.isEmpty {
                        let shown = found.dependencies.prefix(5).joined(separator: ", ")
                        detail.append("depends on " + shown + (found.dependencies.count > 5 ? " and \(found.dependencies.count - 5) more" : ""))
                    }
                    if let modified = found.modified {
                        detail.append("changed " + modified.formatted(.relative(presentation: .named)))
                    }
                    return ("~/" + found.name, detail.joined(separator: " · "), found.path)
                },
                remedies: group.remedies
            )
        }
    }
}

private enum Status {
    case good, warning, bad, neutral, unknown

    var needsALook: Bool {
        switch self {
        case .warning, .bad, .unknown: return true
        case .good, .neutral: return false
        }
    }

    var symbol: String {
        switch self {
        case .good: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .bad: return "xmark.octagon.fill"
        case .neutral: return "minus.circle"
        case .unknown: return "questionmark.circle"
        }
    }

    var tint: Color {
        switch self {
        case .good: return .green
        case .warning: return .orange
        case .bad: return .red
        case .neutral, .unknown: return .secondary
        }
    }
}

// MARK: - Rows

private struct CheckRow: View {
    let check: Check
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                guard check.hasDetails else { return }
                withAnimation(.snappy(duration: 0.2)) { isOpen.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: check.status.symbol)
                        .foregroundStyle(check.status.tint)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(check.title)
                            .fontWeight(check.status.needsALook ? .semibold : .regular)
                        if let subtitle = check.subtitle {
                            Text(subtitle)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    Spacer(minLength: 8)
                    if check.hasDetails {
                        Text(isOpen ? "Hide" : (check.remedies.isEmpty ? "Details" : "How to fix"))
                            .font(.callout)
                            .foregroundStyle(.tint)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            // Not disabled when there is nothing to open: a disabled row
            // reads as greyed out, as if the check had not run.

            if isOpen {
                CheckDetails(check: check)
                    .padding(.leading, 28)
                    .transition(.opacity)
            }
        }
    }
}

private struct CheckDetails: View {
    let check: Check

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !check.facts.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                    ForEach(Array(check.facts.enumerated()), id: \.offset) { _, fact in
                        GridRow {
                            Text(fact.value)
                                .monospacedDigit()
                                .gridColumnAlignment(.trailing)
                            Text(fact.text)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.callout)
            }
            if !check.items.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(check.items.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.name)
                                    .font(.system(.callout, design: .monospaced))
                                if !item.detail.isEmpty {
                                    Text(item.detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(item.detail)
                                }
                            }
                            if let path = item.path {
                                Button {
                                    NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
                                } label: {
                                    Label("Show in Finder", systemImage: "arrow.up.forward.app")
                                        .labelStyle(.iconOnly)
                                }
                                .buttonStyle(.borderless)
                                .help("Show in Finder")
                            }
                        }
                    }
                }
            }
            if let explanation = check.explanation, !explanation.isEmpty {
                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(check.remedies, id: \.command) { remedy in
                RemedyRow(remedy: remedy)
            }
        }
    }
}

/// A command to copy. What it does is a tooltip and a short line, not a
/// paragraph: the explanation above already said why.
private struct RemedyRow: View {
    let remedy: Remedy
    @State private var didCopy = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "terminal")
                .foregroundStyle(.secondary)
            Text(remedy.command)
                .font(.system(.callout, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(remedy.command + "\n\n" + remedy.why)
                .frame(maxWidth: .infinity, alignment: .leading)
            if remedy.needsAdmin {
                Text("admin")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.orange.opacity(0.2), in: .capsule)
                    .help("Asks for an administrator password")
            }
            Button(didCopy ? "Copied" : "Copy", systemImage: didCopy ? "checkmark" : "doc.on.doc", action: copy)
                .controlSize(.small)
                .accessibilityLabel(didCopy ? "Copied" : "Copy command")
        }
        .padding(8)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(remedy.command, forType: .string)
        didCopy = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            didCopy = false
        }
    }
}
