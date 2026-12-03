import AppKit
import SwiftUI
import WinnowKit

/// What opens under the menu bar item.
///
/// The window in miniature: the same backdrop, the same glass cards, the same
/// colours for the same things. Two cards — how full the disk is, and what
/// one click would clean — and a row of controls. The figure and the button
/// describe the same thing: the number is what Clean Up would free with its
/// defaults, so nothing here has to be read twice to be understood.
struct PopoverView: View {
    let state: AppState

    private var survey: SurveyModel { state.survey }
    private var monitor: SpaceMonitor { state.monitor }

    /// The panel's own window, so it can be put away when an action takes the
    /// user somewhere else.
    @State private var panelWindow: NSWindow?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        GlassGroup(spacing: 10) {
            VStack(spacing: 10) {
                diskCard
                cleanCard
                footer
            }
            .padding(12)
        }
        .frame(width: 330)
        .background(WindowReader(window: $panelWindow))
        // Its own backdrop rather than the menu bar window's bare glass.
        // Bare, whatever page was behind the panel showed through the text;
        // and the cards need something behind them to be glass over.
        .background(Backdrop())
    }

    // MARK: - Disk

    private var diskCard: some View {
        PanelCard {
            if let space = monitor.space {
                let tint: Color = monitor.isLow ? .orange : .accentColor
                VStack(spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(space.volumeName)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            // The bar shows how full; the exact figures are
                            // there for whoever asks.
                            .help("\(ByteFormat.string(space.used)) of \(ByteFormat.string(space.total)) used")
                        Spacer(minLength: 8)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(ByteFormat.string(space.strictlyFree))
                                .font(.system(.title2, design: .rounded).weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(monitor.isLow ? .orange : .primary)
                            Text("free")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        // The figure is the one thing in this row that must
                        // never be cut: "31,42…" is not a number.
                        .fixedSize()
                        .layoutPriority(1)
                    }
                    // Filled by what the figure beside it leaves out, so the
                    // empty part of the bar and the free figure are the same
                    // amount. Purgeable space counts as used, as it does in
                    // the figure.
                    ShareBar(fraction: 1 - Double(space.strictlyFree) / Double(max(space.total, 1)), tint: tint)
                }
            } else if let failure = monitor.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - What Clean Up would do

    private var cleanCard: some View {
        PanelCard {
            if survey.findings.isEmpty {
                HStack(spacing: 8) {
                    if survey.isScanning { ProgressView().controlSize(.small) }
                    Text(survey.isScanning ? "Measuring…" : "Nothing measured yet")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                let proposal = survey.proposal
                // What Clean Up does by default; the rest is behind "more if
                // you choose", so the bar adds up to the figure above it.
                let buckets = proposal.buckets.filter {
                    $0.bytes > 0 && CleanupProposal.defaultGroups.contains($0.group)
                }
                VStack(alignment: .leading, spacing: 12) {
                    if buckets.isEmpty {
                        // "All clean" only when that is known. An unread Trash
                        // is an unknown, not a zero.
                        let known = !proposal.trashIsUnreadable
                        HStack(spacing: 10) {
                            Image(systemName: known ? "sparkles" : "checkmark.circle")
                                .font(.title2)
                                .foregroundStyle(known ? .green : .secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(known ? "All clean" : "Caches are clean").font(.headline)
                                Text(emptyCaption(for: proposal))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(ByteFormat.string(proposal.bytes(enabling: CleanupProposal.defaultGroups)))
                                .font(.system(size: 34, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                            Text("ready to clean")
                                .foregroundStyle(.secondary)
                        }

                        GroupBar(buckets: buckets)

                        // Opens the review. Nothing is touched by this click.
                        Button(action: leaving(state.reviewCleanup)) {
                            Label("Clean Up…", systemImage: "sparkles")
                                .fontWeight(.medium)
                                .frame(maxWidth: .infinity)
                        }
                        .primaryActionStyle()
                        .controlSize(.large)
                        .disabled(survey.isScanning || !state.cleanup.isIdle)
                    }

                    // The same review, where these are switches that start off.
                    if proposal.undecidedBytes >= SurveyModel.noiseThreshold {
                        PanelLink(
                            symbol: "hand.tap",
                            text: "\(ByteFormat.string(proposal.undecidedBytes)) more if you choose",
                            action: leaving(state.reviewCleanup)
                        )
                        // Same review as Clean Up, so the same guard.
                        .disabled(survey.isScanning || !state.cleanup.isIdle)
                    }
                    // Without this the clean-up can only move things to the
                    // Trash, and nothing on the panel would say why the free
                    // figure never moves.
                    if proposal.trashIsUnreadable {
                        PanelLink(
                            symbol: "lock",
                            text: "Allow access to empty the Trash",
                            action: leaving(state.requestFullDiskAccess)
                        )
                    }
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Button(action: leaving { state.openWindow() }) {
                Label("Open Winnow", systemImage: "macwindow")
                    .font(.callout)
            }
            .secondaryActionStyle()
            .keyboardShortcut("o")

            Spacer()

            if survey.isScanning {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 30, height: 30)
            } else {
                RoundButton(symbol: "arrow.clockwise", help: "Scan Again", action: survey.refresh)
                    .keyboardShortcut("r")
                    .disabled(!state.cleanup.isIdle)
            }
            RoundButton(symbol: "power", help: "Quit Winnow") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
                // The delegate would hold the quit anyway; this says so first.
                .disabled(state.cleanup.isRunning)
        }
        .padding(.horizontal, 2)
    }

    /// Wraps an action that opens something else — the window, the review,
    /// System Settings — so the panel closes first. Left open, it sits over
    /// the window it just opened.
    private func leaving(_ action: @escaping () -> Void) -> () -> Void {
        {
            dismiss()
            // `dismiss` is not documented to reach a menu bar extra's
            // window; closing it directly is what certainly does.
            panelWindow?.close()
            action()
        }
    }

    private func emptyCaption(for proposal: CleanupProposal) -> String {
        if proposal.trashIsUnreadable {
            return "Couldn't read the Trash."
        }
        if proposal.undecidedBytes >= SurveyModel.noiseThreshold {
            return "The rest is your call."
        }
        return "Nothing to free right now."
    }
}

/// A card sized for the panel.
private struct PanelCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 18)
    }
}

/// What the figure is made of: one bar in the groups' own colours, and their
/// names under it on one line. Sizes are in the tooltip and in the review.
/// The same colours the review sheet uses for the same groups.
private struct GroupBar: View {
    let buckets: [CleanupProposal.Bucket]

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geometry in
                let widths = Breakdown.widths(for: buckets.map(\.bytes), in: geometry.size.width)
                HStack(spacing: Breakdown.gap) {
                    ForEach(Array(buckets.enumerated()), id: \.element.id) { index, bucket in
                        Rectangle()
                            .fill(bucket.group.tint)
                            .frame(width: widths[index])
                    }
                }
                .clipShape(.capsule)
            }
            .frame(height: 8)
            .accessibilityHidden(true)

            HStack(spacing: 12) {
                ForEach(buckets) { bucket in
                    HStack(spacing: 5) {
                        Circle()
                            .fill(bucket.group.tint)
                            .frame(width: 7, height: 7)
                        Text(name(of: bucket))
                    }
                    .help("\(name(of: bucket)): \(ByteFormat.string(bucket.bytes))")
                }
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(buckets.map { "\(name(of: $0)) \(ByteFormat.string($0.bytes))" }.joined(separator: ", "))
    }

    private func name(of bucket: CleanupProposal.Bucket) -> String {
        bucket.group == .trash ? "Trash" : bucket.group.title
    }
}

/// A quiet one-line action inside the card.
private struct PanelLink: View {
    let symbol: String
    let text: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .frame(width: 14)
                Text(text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }
}

/// A small round control for the panel's bottom edge.
private struct RoundButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.callout.weight(.medium))
                .foregroundStyle(isEnabled ? .secondary : .quaternary)
                .frame(width: 30, height: 30)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassControl()
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Hands back the window a view is in.
private struct WindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { window = view.window }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if window !== view.window {
            DispatchQueue.main.async { window = view.window }
        }
    }
}
