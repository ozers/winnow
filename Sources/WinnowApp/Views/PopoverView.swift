import AppKit
import SwiftUI
import WinnowKit

/// What opens under the menu bar item: the answer, and a way to the rest.
///
/// It used to hold everything — every row, every explanation, the sweep
/// review — and a glance at free space meant scrolling past all of it. A menu
/// bar extra is for a glance. So this shows how much is free, how much could
/// be freed, the three biggest things, and three commands. Everything else,
/// including the one destructive action, lives in the window.
struct PopoverView: View {
    let state: AppState

    private var survey: SurveyModel { state.survey }
    private var monitor: SpaceMonitor { state.monitor }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 12)

            Divider().padding(.horizontal, 14)

            summary
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

            Divider().padding(.horizontal, 14)

            VStack(spacing: 0) {
                MenuRow(title: "Open Winnow", shortcut: "⌘O") { state.openWindow() }
                    .keyboardShortcut("o")
                MenuRow(
                    title: survey.isScanning ? "Scanning…" : "Scan Again",
                    shortcut: "⌘R",
                    isDisabled: survey.isScanning || !state.sweep.isIdle,
                    action: survey.refresh
                )
                .keyboardShortcut("r")
                Divider().padding(.horizontal, 8).padding(.vertical, 4)
                MenuRow(title: "Quit Winnow", shortcut: "⌘Q") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
            .padding(6)
        }
        .frame(width: 300)
    }

    // MARK: - Free space

    @ViewBuilder
    private var header: some View {
        if let space = monitor.space {
            SpaceHeaderView(space: space, isLow: monitor.isLow)
        } else if let failure = monitor.failure {
            Label(failure, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.orange)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    // MARK: - What could be freed

    @ViewBuilder
    private var summary: some View {
        if survey.findings.isEmpty {
            if survey.isScanning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Measuring…").foregroundStyle(.secondary)
                }
            } else {
                Text("Nothing measured yet.").foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ByteFormat.string(survey.reclaimableTotal))
                        .font(.system(.title, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                    Text("would be freed, and stay freed")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                if !survey.lasting.isEmpty {
                    VStack(spacing: 5) {
                        ForEach(survey.lasting.prefix(3)) { finding in
                            LargestRow(finding: finding) {
                                state.openWindow(showing: .finding(finding.target.key))
                            }
                        }
                    }
                }
            }
        }
    }
}

/// One of the three biggest items. Opens the window on that item.
private struct LargestRow: View {
    let finding: Finding
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Text(finding.target.title)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(ByteFormat.string(finding.total.reclaimable))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Show in Winnow")
    }
}
