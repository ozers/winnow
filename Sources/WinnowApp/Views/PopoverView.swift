import AppKit
import SwiftUI
import WinnowKit

/// What opens under the menu bar item.
///
/// Three things, top to bottom: how full the disk is, what one click would
/// clean, and the button that starts it. The figure and the button describe
/// the same thing — the number is what Clean Up would free with its defaults —
/// so nothing here has to be read twice to be understood. Everything else is
/// in the window.
struct PopoverView: View {
    let state: AppState

    private var survey: SurveyModel { state.survey }
    private var monitor: SpaceMonitor { state.monitor }

    var body: some View {
        // No background of its own: on macOS 26 the menu bar window is the
        // system's glass, and the card and controls below are glass on it.
        GlassGroup(spacing: 12) {
            VStack(spacing: 12) {
                disk
                    .padding(.horizontal, 4)
                cleanCard
                footer
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    // MARK: - Disk

    @ViewBuilder
    private var disk: some View {
        if let space = monitor.space {
            let tint: Color = monitor.isLow ? .orange : .accentColor
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    IconTile(symbol: "internaldrive", tint: tint, size: 38)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(space.volumeName)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("\(ByteFormat.string(space.used)) of \(ByteFormat.string(space.total)) used")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(ByteFormat.string(space.strictlyFree))
                            .font(.system(.title3, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(monitor.isLow ? .orange : .primary)
                        Text("free")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    // The figure is the one thing in this row that must never
                    // be cut: "31,42…" is not a number. The name and the
                    // used-of-total line give way instead.
                    .fixedSize()
                    .layoutPriority(1)
                }
                ShareBar(fraction: Double(space.used) / Double(max(space.total, 1)), tint: tint)
            }
        } else if let failure = monitor.failure {
            Label(failure, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    // MARK: - What Clean Up would do

    private var cleanCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if survey.findings.isEmpty {
                HStack(spacing: 8) {
                    if survey.isScanning { ProgressView().controlSize(.small) }
                    Text(survey.isScanning ? "Measuring…" : "Nothing measured yet")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                let proposal = survey.proposal
                if proposal.isEmpty {
                    Label("Nothing to clean", systemImage: "sparkles")
                        .font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(ByteFormat.string(proposal.bytes(enabling: CleanupProposal.defaultGroups)))
                            .font(.system(size: 30, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Text("ready to clean")
                            .foregroundStyle(.secondary)
                    }

                    VStack(spacing: 8) {
                        ForEach(proposal.buckets.filter { $0.bytes > 0 }) { bucket in
                            HStack(spacing: 8) {
                                IconTile(symbol: bucket.group.symbol, tint: bucket.group.tint, size: 24)
                                Text(bucket.group == .trash ? "Trash" : bucket.group.title)
                                Spacer(minLength: 8)
                                Text(ByteFormat.string(bucket.bytes))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .font(.callout)
                        }
                    }

                    // Opens the review. Nothing is touched by this click.
                    Button(action: state.reviewCleanup) {
                        Text("Clean Up…")
                            .fontWeight(.medium)
                            .frame(maxWidth: .infinity)
                    }
                    .primaryActionStyle()
                    .controlSize(.large)
                    .disabled(survey.isScanning || !state.cleanup.isIdle)
                }

                // The same review, where these are switches that start off.
                if proposal.undecidedBytes >= SurveyModel.noiseThreshold {
                    Button(action: state.reviewCleanup) {
                        HStack(spacing: 4) {
                            Text("\(ByteFormat.string(proposal.undecidedBytes)) more if you choose")
                            Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 18)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            FooterButton(title: "Open Winnow", symbol: "macwindow") { state.openWindow() }
                .keyboardShortcut("o")
            Spacer()
            FooterButton(title: nil, symbol: "arrow.clockwise", help: "Scan Again", action: survey.refresh)
                .keyboardShortcut("r")
                .disabled(survey.isScanning || !state.cleanup.isIdle)
                .glassControl()
            FooterButton(title: nil, symbol: "power", help: "Quit Winnow") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
                .glassControl()
        }
    }
}

/// A quiet button for the bottom edge: a symbol, sometimes a word, a
/// highlight under the pointer.
private struct FooterButton: View {
    let title: String?
    let symbol: String
    var help: String?
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                if let title { Text(title) }
            }
            .font(.callout)
            .foregroundStyle(isEnabled ? .secondary : .quaternary)
            .padding(.horizontal, title == nil ? 0 : 8)
            .padding(.vertical, title == nil ? 0 : 5)
            .frame(minWidth: 30, minHeight: 30)
            .background(Color.primary.opacity(isHovered && isEnabled ? 0.08 : 0), in: .capsule)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help ?? title ?? "")
        .accessibilityLabel(help ?? title ?? "")
    }
}
