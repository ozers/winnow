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
        VStack(spacing: 12) {
            disk
            cleanCard
            footer
        }
        .padding(14)
        .frame(width: 320)
        // The menu bar window is glass, and whatever is behind it shows
        // through the text. A material under the content keeps it legible
        // over a busy page.
        .background(.regularMaterial)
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
                        Text("\(ByteFormat.string(space.used)) of \(ByteFormat.string(space.total)) used")
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(survey.isScanning || !state.cleanup.isIdle)
                }

                if proposal.undecidedBytes > 0 {
                    Button {
                        state.openWindow(showing: .overview)
                    } label: {
                        HStack(spacing: 4) {
                            Text("\(ByteFormat.string(proposal.undecidedBytes)) more needs your say-so")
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
        .padding(12)
        .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 14))
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 4) {
            FooterButton(title: "Open Winnow", symbol: "macwindow") { state.openWindow() }
                .keyboardShortcut("o")
            Spacer()
            FooterButton(title: nil, symbol: "arrow.clockwise", help: "Scan Again", action: survey.refresh)
                .keyboardShortcut("r")
                .disabled(survey.isScanning || !state.cleanup.isIdle)
            FooterButton(title: nil, symbol: "power", help: "Quit Winnow") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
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
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(isHovered && isEnabled ? 0.08 : 0), in: .rect(cornerRadius: 7))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help ?? title ?? "")
        .accessibilityLabel(help ?? title ?? "")
    }
}
