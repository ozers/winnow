import AppKit
import SwiftUI
import WinnowKit

/// The window behind the menu bar item.
struct PopoverView: View {
    let monitor: SpaceMonitor
    let survey: SurveyModel
    let sweep: SweepModel

    @State private var expanded: Set<String> = []
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            // The sweep panel takes the whole body rather than sitting beside
            // the list: reviewing a deletion is not a thing to do with one eye.
            if sweep.isIdle {
                body(for: survey)
            } else {
                SweepPanelView(sweep: sweep)
            }
            Divider()
            footer
        }
        .frame(width: 420)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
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
        .padding(12)
    }

    // MARK: - Body

    @ViewBuilder
    private func body(for survey: SurveyModel) -> some View {
        if survey.isScanning && survey.findings.isEmpty {
            scanningPlaceholder
        } else if survey.findings.isEmpty {
            idlePlaceholder
        } else {
            results
        }
    }

    private var scanningPlaceholder: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Measuring…").font(.callout)
            }
            if let measuring = survey.measuring {
                Text(measuring)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }

    private var idlePlaceholder: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Nothing measured yet.").font(.callout)
            Text("Scanning only reads; it never deletes anything.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }

    /// Tallest the list is allowed to get before it starts scrolling. Roughly
    /// two thirds of a small laptop screen, leaving the popover a shape rather
    /// than a column.
    private static let maximumListHeight: CGFloat = 460

    private var results: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                reclaimableSummary

                ForEach(survey.sweepable) { finding in
                    FindingRowView(
                        finding: finding,
                        isExpanded: expanded.contains(finding.id),
                        toggle: { toggle(finding.id) }
                    )
                    Divider().opacity(0.4)
                }

                smallItemsNote

                if !survey.refillReadings.isEmpty {
                    refillSection
                }

                if !survey.advisory.isEmpty {
                    advisorySection
                }

                if !survey.unreadableLocations.isEmpty {
                    accessNotice
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(HeightReporter())
        }
        // A ScrollView has no height of its own, and the window a MenuBarExtra
        // puts it in sizes itself to its content. Left alone the two agree on
        // almost nothing, and the list collapses to a sliver. So the content
        // is measured and the ScrollView is given that height, capped.
        //
        // macOS 15 has onGeometryChange for this; this app targets 14.
        .frame(height: min(max(contentHeight, 1), Self.maximumListHeight))
        .onPreferenceChange(ContentHeightKey.self) { height in
            Task { @MainActor in
                guard abs(height - contentHeight) > 0.5 else { return }
                contentHeight = height
            }
        }
    }

    private var reclaimableSummary: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(ByteFormat.string(survey.reclaimableTotal)) would be freed, and stay freed")
                .font(.callout.weight(.medium))
            Text("Measured as private bytes, so clones and snapshot-held data are already excluded. Treat it as a floor, never a promise.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            returningNote
        }
        .padding(.bottom, 8)
    }

    /// Named, but kept out of the figure above. A cache that is back before the
    /// user closes the popover was never space they reclaimed.
    @ViewBuilder
    private var returningNote: some View {
        let totals = survey.totals
        if totals.returningCount > 0 {
            Text("\(ByteFormat.string(totals.returning)) more sits in \(totals.returningCount == 1 ? "a cache" : "caches") that refill within minutes. Shown below, not counted here.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
    }

    @ViewBuilder
    private var smallItemsNote: some View {
        let hidden = survey.hiddenSmallItems
        if hidden.count > 0 {
            Text("\(hidden.count) smaller items, \(ByteFormat.string(hidden.bytes)) altogether, are included in the total but not listed.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        }
    }

    /// Its own section, not a line inside each row: a cache swept an hour ago
    /// is usually under the noise threshold, so its row is hidden exactly when
    /// its reading is most worth seeing.
    private var refillSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Since your last sweep, measured here")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 10)

            ForEach(survey.refillReadings) { reading in
                VStack(alignment: .leading, spacing: 1) {
                    Text(reading.title)
                        .font(.callout)
                    Text(reading.observation.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var advisorySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Only their own tools can clear these")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 10)

            ForEach(survey.advisory) { finding in
                FindingRowView(
                    finding: finding,
                    isExpanded: expanded.contains(finding.id),
                    toggle: { toggle(finding.id) }
                )
            }
        }
    }

    private var accessNotice: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(
                "\(survey.unreadableLocations.count) locations could not be read",
                systemImage: "lock"
            )
            .font(.caption.weight(.medium))

            Text("The total above is a floor until Winnow can read them. Full Disk Access is only used to measure.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button("Open Privacy & Security…", action: openFullDiskAccessSettings)
                .controlSize(.small)
                .padding(.top, 2)
        }
        .padding(.top, 12)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Button(survey.isScanning ? "Scanning…" : "Scan", action: survey.refresh)
                .disabled(survey.isScanning || !sweep.isIdle)
                .controlSize(.small)

            // Named for what the click does, which is measure and show. The
            // button that deletes is inside the panel and says "Move to Trash".
            Button("Review sweep…", action: sweep.review)
                .disabled(!sweep.isIdle || survey.isScanning)
                .controlSize(.small)

            if let finishedAt = survey.finishedAt, !survey.isScanning, sweep.isIdle {
                Text(finishedAt, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            Button("Quit", action: { NSApplication.shared.terminate(nil) })
                .controlSize(.small)
        }
        .padding(10)
    }

    // MARK: - Actions

    private func toggle(_ id: String) {
        if expanded.contains(id) {
            expanded.remove(id)
        } else {
            expanded.insert(id)
        }
    }

    private func openFullDiskAccessSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        NSWorkspace.shared.open(url)
    }
}


/// Carries the measured height of the popover's content up to the ScrollView.
private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct HeightReporter: View {
    var body: some View {
        GeometryReader { proxy in
            Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
        }
    }
}
