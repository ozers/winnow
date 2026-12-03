import AppKit
import SwiftUI
import WinnowKit

/// `winnow doctor` in the window: what a clean-up can't fix. Winnow reads and
/// explains; anything that would change the system is a command to copy,
/// never a button that runs it.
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
                        Text("Checking free space, Spotlight, background items and your home folder…")
                            .foregroundStyle(.secondary)
                    }
                }
            case .done(let report):
                SpaceSection(report: report.space, failure: report.spaceFailure, lowGB: lowGB)
                SpotlightSection(report: report.spotlight)
                BackgroundItemsSection(system: report.systemOrphans, user: report.userOrphans)
                HomeProjectsSection(groups: report.homeProjects)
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
                Text("What a clean-up can't fix. Winnow only reads; it shows the commands and never runs them.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button("Check Again", systemImage: "arrow.clockwise") {
                model.start(lowGB: lowGB)
            }
            .disabled(model.isChecking)
        }
    }
}

// MARK: - Sections

private struct SpaceSection: View {
    let report: SpaceReport?
    let failure: String?
    let lowGB: Int

    var body: some View {
        CardTitle("Free space")
        Card {
            if let report {
                VStack(alignment: .leading, spacing: 12) {
                    StatusLine(text: headline(report.level), status: status(report.level))
                    facts(report)
                    Text("Low below \(lowGB) GB, critical below \(min(LowSpacePolicy.defaultCriticalGB, lowGB)) GB. Those lines are Winnow's, not Apple's; the low one is the same as the menu bar icon's.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !report.risks.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("What this much free space puts at risk")
                                .font(.subheadline.weight(.semibold))
                            ForEach(report.risks, id: \.self) { risk in
                                Label(risk, systemImage: "exclamationmark.triangle")
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    // `winnow clean` is this window's Clean Up button.
                    RemedyList(remedies: report.remedies.filter { !$0.command.hasPrefix("winnow ") })
                }
            } else {
                StatusLine(text: "Could not check: \(failure ?? "the volume did not answer")", status: .unknown)
            }
        }
    }

    @ViewBuilder
    private func facts(_ report: SpaceReport) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            FactLine(value: ByteFormat.string(report.space.strictlyFree), text: "free right now on \(report.space.volumeName)")
            if report.space.purgeable > 0 {
                FactLine(value: ByteFormat.string(report.space.purgeable), text: "more is purgeable: macOS releases it when it decides to, not on request")
            }
            if let swap = report.swap {
                FactLine(value: ByteFormat.string(swap.total), text: "swap files on this disk (\(ByteFormat.string(swap.used)) in use)")
            } else {
                FactLine(value: "Unknown", text: "swap: vm.swapusage could not be read")
            }
            if let snapshots = report.localSnapshots {
                FactLine(value: snapshots.isEmpty ? "None" : "\(snapshots.count)", text: "local Time Machine snapshot\(snapshots.count == 1 ? "" : "s")")
            } else {
                FactLine(value: "Unknown", text: "local Time Machine snapshots: tmutil did not answer")
            }
            if let updates = report.stagedUpdates {
                FactLine(
                    value: ByteFormat.string(updates.bytes) + (updates.isFloor ? "+" : ""),
                    text: "macOS update downloads, managed by Software Update" + (updates.isFloor ? " (some unreadable, so at least this)" : "")
                )
            } else {
                FactLine(value: "Unknown", text: "macOS update downloads: \(SpaceDoctor.updatesFolder) could not be read")
            }
        }
    }

    private func headline(_ level: SpaceReport.Level) -> String {
        switch level {
        case .fine: return "Fine"
        case .low: return "Low"
        case .critical: return "Critical"
        }
    }

    private func status(_ level: SpaceReport.Level) -> Status {
        switch level {
        case .fine: return .good
        case .low: return .warning
        case .critical: return .bad
        }
    }
}

private struct SpotlightSection: View {
    let report: SpotlightReport

    private var troubled: Bool {
        report.volumes.contains { $0.verdict == .off || $0.verdict == .incomplete }
    }

    var body: some View {
        CardTitle("Spotlight")
        Card {
            if let failure = report.failure {
                StatusLine(text: "Could not check: \(failure)", status: .unknown)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    CardRows(data: report.volumes, id: \.path) { volume in
                        VolumeRow(volume: volume)
                    }
                    if troubled {
                        Text("Winnow's clean-ups don't reach the Spotlight index: it lives in .Spotlight-V100 on each volume and in ~/Library/Metadata/CoreSpotlight, outside everything Winnow removes.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

private struct VolumeRow: View {
    let volume: SpotlightVolume

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(volume.holdsHome ? "\(volume.name) (your files)" : volume.name)
                    .lineLimit(1)
                Spacer(minLength: 8)
                StatusLine(text: verdict, status: status)
                    .fixedSize()
            }
            if case .found(let item) = volume.probe {
                Text("Found \"\(item)\" when asked.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if volume.verdict != .working && volume.verdict != .expected {
                Text(volume.explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                // A disk image nobody searches is not a problem, so its
                // command is offered quietly rather than as a fix.
                RemedyList(remedies: volume.remedies, title: volume.verdict == .off && !volume.holdsHome ? "To index it anyway" : nil)
            }
        }
    }

    private var verdict: String {
        switch volume.verdict {
        case .working: return "Working"
        case .expected: return "Read-only, as designed"
        case .off: return "Not indexed"
        case .incomplete: return "Index is missing things"
        case .unknown: return "Could not tell"
        }
    }

    private var status: Status {
        switch volume.verdict {
        case .working, .expected: return .good
        case .off: return volume.holdsHome ? .bad : .neutral
        case .incomplete: return .bad
        case .unknown: return .unknown
        }
    }
}

private struct BackgroundItemsSection: View {
    let system: [LaunchItems.Item]
    let user: [LaunchItems.Item]

    var body: some View {
        CardTitle("Background items")
        Card {
            if system.isEmpty && user.isEmpty {
                StatusLine(text: "None start a program that is gone", status: .good)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    if !user.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            StatusLine(text: "\(user.count) of yours start\(user.count == 1 ? "s" : "") a program that is gone", status: .warning)
                            ItemList(items: user)
                            Text("They're listed under Left by removed apps, where each can be moved to the Trash.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !system.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            StatusLine(text: "\(system.count) in /Library start\(system.count == 1 ? "s" : "") a program that is gone", status: .warning)
                            ItemList(items: system)
                            Text("These belong to the system, so removing them needs an administrator. launchd tries them at every start and logs the failure; they take no real space.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            RemedyList(remedies: system.flatMap(LaunchItems.remedies(for:)))
                        }
                    }
                }
            }
        }
    }
}

private struct ItemList: View {
    let items: [LaunchItems.Item]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items, id: \.plist) { item in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(item.label)
                        if item.plist.hasPrefix("/Library/") {
                            Text(item.isDaemon ? "daemon" : "agent")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("Starts " + (item.program as NSString).abbreviatingWithTildeInPath)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(item.program)
                }
            }
        }
    }
}

private struct HomeProjectsSection: View {
    let groups: [HomeProjectDoctor.Group]

    var body: some View {
        CardTitle("Project files in your home folder")
        Card {
            if groups.isEmpty {
                StatusLine(text: "None", status: .good)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(groups, id: \.ecosystem.name) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            StatusLine(text: group.ecosystem.name, status: .warning)
                            ForEach(group.found, id: \.path) { found in
                                FoundRow(found: found)
                            }
                            Text(group.ecosystem.hazard)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            RemedyList(remedies: group.remedies)
                        }
                    }
                }
            }
        }
    }
}

private struct FoundRow: View {
    let found: HomeProjectDoctor.Found

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: found.isFolder ? "folder" : "doc")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("~/" + found.name + (found.isFolder ? "/" : ""))
                    .font(.system(.body, design: .monospaced))
                if !found.dependencies.isEmpty {
                    let shown = found.dependencies.prefix(8).joined(separator: ", ")
                    let more = found.dependencies.count > 8 ? " and \(found.dependencies.count - 8) more" : ""
                    Text("Depends on \(shown)\(more)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if let modified = found.modified {
                Text("Changed \(modified.formatted(.relative(presentation: .named)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if found.isFolder {
                // Unreadable is unknown, never zero.
                Text(found.bytes.map(ByteFormat.string) ?? "Size unknown")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Button {
                NSWorkspace.shared.selectFile(found.path, inFileViewerRootedAtPath: "")
            } label: {
                Label("Show in Finder", systemImage: "arrow.up.forward.app")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
        }
    }
}

// MARK: - Pieces

private enum Status {
    case good, warning, bad, neutral, unknown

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

private struct StatusLine: View {
    let text: String
    let status: Status

    var body: some View {
        Label {
            Text(text).font(.headline)
        } icon: {
            Image(systemName: status.symbol).foregroundStyle(status.tint)
        }
    }
}

private struct FactLine: View {
    let value: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(value)
                .monospacedDigit()
                .frame(minWidth: 70, alignment: .trailing)
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Commands to copy, each with what it does. Winnow never runs them.
private struct RemedyList: View {
    let remedies: [Remedy]
    var title: String?

    var body: some View {
        if !remedies.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title ?? "Winnow doesn't run these. To do it yourself, in Terminal:")
                    .font(.subheadline.weight(.semibold))
                ForEach(remedies, id: \.command) { remedy in
                    VStack(alignment: .leading, spacing: 3) {
                        CommandRow(command: remedy.command)
                        Text(sentence(remedy.why) + (remedy.needsAdmin ? " Asks for an administrator password." : ""))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.top, 4)
        }
    }

    /// The CLI's reasons are written to follow a command on its line; here
    /// each stands alone, so it starts and ends like a sentence.
    private func sentence(_ text: String) -> String {
        var text = text.prefix(1).uppercased() + text.dropFirst()
        if let last = text.last, !".!?".contains(last) { text += "." }
        return text
    }
}
