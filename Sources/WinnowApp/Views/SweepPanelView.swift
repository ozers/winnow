import AppKit
import SwiftUI
import WinnowKit

/// The review-and-carry-out panel, shown as a sheet on the window.
///
/// It used to take over the menu bar popover, because the window a
/// `MenuBarExtra` lives in dismisses itself whenever focus leaves and a sheet
/// hung off it would vanish mid-sweep. Now there is a real window, a
/// deletion is confirmed where macOS confirms things: in a sheet. The model
/// still outlives the view, so closing the window during a sweep loses
/// nothing.
struct SweepPanelView: View {
    let sweep: SweepModel

    @State private var showsMore = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch sweep.phase {
            case .idle:
                EmptyView()
            case .nothingToDo:
                nothingToDo
            case .preparing:
                working("Measuring…")
            case .reviewing(let plan, let offered):
                review(plan: plan, offered: offered)
            case .running:
                working("Moving to the Trash…")
            case .finished(let report):
                finished(report)
            case .failed(let message):
                failed(message)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Review

    private func review(plan: DeletionPlan, offered: [Finding]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Move \(ByteFormat.string(plan.totalMeasured)) to the Trash?")
                    .font(.headline)
                // The one sentence that stays in view: it is what stops
                // "my free space did not change" being read as a failure.
                Text("Free space changes when you empty the Trash.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(offered) { finding in
                    SweepTickRow(
                        finding: finding,
                        isOn: !sweep.excluded.contains(finding.target.key),
                        toggle: { sweep.toggle(finding.target.key) }
                    )
                }
            }

            if showsMore {
                Text("Only caches their own tool refills unprompted are offered here. Anything that costs a rebuild, or that only you can judge, is reachable from the command line with winnow sweep --only.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                MoreButton(isExpanded: $showsMore)
                if plan.isEmpty {
                    Text("Nothing selected.")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                // Cancel on the left of the action, as macOS sheets have it.
                Button("Cancel", action: sweep.cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Move to Trash", action: sweep.apply)
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan.isEmpty)
            }
            .padding(.top, 4)
        }
    }

    // MARK: - In progress

    private func working(_ label: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(label).font(.callout)
        }
    }

    private var nothingToDo: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Nothing to sweep.").font(.callout.weight(.semibold))
            Text("Every cache safe to clear unprompted is already empty.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Done", action: sweep.cancel)
        }
    }

    // MARK: - Afterwards

    private func finished(_ report: DeletionReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if report.removed.isEmpty {
                    // "Zero KB is now in the Trash" is technically true and
                    // completely useless. If nothing moved, say that, and let
                    // the reasons below carry the explanation.
                    Text("Nothing was moved.")
                        .font(.callout.weight(.semibold))
                } else {
                    Text("\(ByteFormat.string(report.trashedBytes)) is now in the Trash.")
                        .font(.callout.weight(.semibold))
                    // The sentence that stops the next question. The bytes are
                    // still on the volume, and a free-space figure that has not
                    // budged looks like a failure unless this is said first.
                    Text("Your free space has not changed yet — emptying the Trash is what frees it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !report.partial.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(report.partial, id: \.path) { outcome in
                        partialRow(outcome)
                    }
                }
            }

            if !report.refused.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(report.refused, id: \.path) { outcome in
                        if case .refused(let reason) = outcome.result {
                            Text("\(abbreviated(outcome.path)) — \(reason.explanation)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(2)
                        }
                    }
                }
            }

            if !report.leftovers.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Needs your attention", systemImage: "exclamationmark.triangle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                    ForEach(report.leftovers, id: \.self) { leftover in
                        Text(leftover).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 8) {
                Button("Done", action: sweep.cancel)
                    .keyboardShortcut(.defaultAction)
                if !report.removed.isEmpty {
                    Button("Open Trash", action: openTrash)
                }
            }
        }
    }

    /// A directory that gave up most of its contents and kept the rest. Neither
    /// a success nor a failure, so it says both halves.
    private func partialRow(_ outcome: RemovalOutcome) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("\(abbreviated(outcome.path)) — \(outcome.skipped.count) \(outcome.skipped.count == 1 ? "entry" : "entries") stayed")
                .font(.caption)
                .foregroundStyle(.secondary)
            if outcome.unmeasuredSkipped.count == outcome.skipped.count {
                // Counted, never weighed. These are the directories macOS will
                // not open, and calling them zero is the one thing this tool
                // must not do.
                Text("macOS would not let Winnow open them, so their size is unknown rather than zero.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if outcome.skippedBytes > 0 {
                Text("holding \(ByteFormat.string(outcome.skippedBytes))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("The sweep did not run", systemImage: "exclamationmark.triangle")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Nothing was moved.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Done", action: sweep.cancel)
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Helpers

    private func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    private func openTrash() {
        let trash = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/.Trash")
        NSWorkspace.shared.open(trash)
    }
}

/// One tick box in the review list.
///
/// Drawn in SwiftUI rather than with `Toggle(.checkbox)`, whose AppKit control
/// `ImageRenderer` cannot rasterise — it comes out as a placeholder glyph. That
/// would leave the one control on a destructive screen as the one thing the
/// offscreen snapshots could not show. Drawing it here keeps the panel fully
/// renderable, and makes the whole row the target instead of a 14-point square.
private struct SweepTickRow: View {
    let finding: Finding
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .font(.system(size: 16))
                Text(ByteFormat.string(finding.total.reclaimable))
                    .monospacedDigit()
                    .frame(width: 72, alignment: .trailing)
                    .foregroundStyle(isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                Text(finding.target.title)
                    .lineLimit(1)
                    .foregroundStyle(isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                Spacer(minLength: 0)
            }
            .font(.body)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
        .accessibilityLabel("\(finding.target.title), \(ByteFormat.string(finding.total.reclaimable))")
    }
}
