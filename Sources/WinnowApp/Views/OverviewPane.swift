import AppKit
import SwiftUI
import WinnowKit

/// The disk as a whole, drawn: what is free, what could be freed and what it
/// is made of. The sentences that qualify those figures are under "More…".
struct OverviewPane: View {
    let state: AppState

    // Starts open only when the snapshot harness asks, so the expanded
    // layout can be looked at too.
    @State private var showsMore = AppSnapshots.expandsMore

    private var survey: SurveyModel { state.survey }
    private var monitor: SpaceMonitor { state.monitor }

    var body: some View {
        Form {
            Section {
                if let space = monitor.space {
                    SpaceHeaderView(space: space, isLow: monitor.isLow, isProminent: true)
                        .padding(.vertical, 6)
                } else if let failure = monitor.failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                } else {
                    ProgressView().controlSize(.small)
                }
            }

            Section {
                reclaimable
            }

            // Only what came back. Seven rows of "nothing back" are seven
            // rows of nothing; each item's own page still has its reading.
            let returned = survey.refillReadings.filter { $0.observation.returned > 0 }
            if !returned.isEmpty {
                Section("Since your last clean-up") {
                    ForEach(returned) { reading in
                        Button {
                            state.navigation.selection = .finding(reading.key)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(reading.title)
                                    Spacer()
                                    Text(reading.observation.shortSummary)
                                        .foregroundStyle(.secondary)
                                }
                                ShareBar(fraction: reading.observation.fraction, tint: .orange)
                            }
                            .padding(.vertical, 4)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !survey.unreadableLocations.isEmpty {
                Section {
                    HStack {
                        Label("\(survey.unreadableLocations.count) locations could not be read", systemImage: "lock")
                        Spacer()
                        Button("Grant Access…", action: openFullDiskAccessSettings)
                    }
                }
            }

            if showsMore {
                Section {
                    DetailField(
                        label: "How the figure is measured",
                        value: "As private bytes, so clones and snapshot-held data are already excluded. Treat it as a floor, never a promise."
                    )
                    let totals = survey.totals
                    if totals.returningCount > 0 {
                        DetailField(
                            label: "Not counted",
                            value: "\(ByteFormat.string(totals.returning)) sits in \(totals.returningCount == 1 ? "a cache" : "caches") that refill within minutes. Listed in the sidebar, left out of the figure."
                        )
                    }
                    if !survey.refillReadings.isEmpty {
                        DetailField(
                            label: "Since your last clean-up",
                            value: "Measured on this Mac: what each cleaned place holds now, against what it held straight after the clean-up."
                        )
                    }
                    if !survey.unreadableLocations.isEmpty {
                        DetailField(
                            label: "Locations that could not be read",
                            value: "The figure is a floor until Winnow can read them. Full Disk Access is only used to measure."
                        )
                    }
                }
            }

            if !survey.findings.isEmpty {
                Section {
                    MoreButton(isExpanded: $showsMore)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var reclaimable: some View {
        if survey.findings.isEmpty {
            if survey.isScanning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(survey.measuring.map { "Measuring \($0)…" } ?? "Measuring…")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Nothing measured yet.")
                    .foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(ByteFormat.string(survey.reclaimableTotal))
                        .font(.system(size: 40, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("can be freed, and stays freed")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                Breakdown(
                    findings: survey.lasting,
                    total: survey.reclaimableTotal,
                    select: { state.navigation.selection = .finding($0) }
                )
            }
            .padding(.vertical, 6)
        }
    }

    private func openFullDiskAccessSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        NSWorkspace.shared.open(url)
    }
}

/// What the reclaimable figure is made of: one bar, the largest items in
/// colour, the rest gathered into "Other".
private struct Breakdown: View {
    let findings: [Finding]
    let total: Int64
    let select: (String) -> Void

    private static let palette: [Color] = [.blue, .purple, .pink, .orange, .teal]

    private struct Slice: Identifiable {
        let id: String
        let title: String
        let bytes: Int64
        let color: Color
        /// The item to open, or `nil` for "Other".
        let key: String?
    }

    private var slices: [Slice] {
        let top = findings.prefix(Self.palette.count)
        var slices = top.enumerated().map { index, finding in
            Slice(
                id: finding.target.key,
                title: finding.target.title,
                bytes: finding.total.reclaimable,
                color: Self.palette[index],
                key: finding.target.key
            )
        }
        let rest = findings.dropFirst(Self.palette.count)
        let restBytes = rest.reduce(0) { $0 + $1.total.reclaimable }
        if restBytes > 0 {
            slices.append(Slice(
                id: "other",
                title: "\(rest.count) more",
                bytes: restBytes,
                color: .gray,
                key: nil
            ))
        }
        return slices
    }

    var body: some View {
        let slices = slices
        VStack(alignment: .leading, spacing: 12) {
            GeometryReader { geometry in
                HStack(spacing: 2) {
                    ForEach(slices) { slice in
                        Rectangle()
                            .fill(slice.color)
                            // Wide enough to see, without inflating a sliver
                            // into a slab.
                            .frame(width: max(3, geometry.size.width * CGFloat(slice.bytes) / CGFloat(max(total, 1)) - 2))
                    }
                    Spacer(minLength: 0)
                }
                .clipShape(.capsule)
            }
            .frame(height: 14)
            .accessibilityHidden(true)

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 24), GridItem(.flexible())],
                alignment: .leading,
                spacing: 6
            ) {
                ForEach(slices) { slice in
                    Button {
                        if let key = slice.key { select(key) }
                    } label: {
                        HStack(spacing: 8) {
                            Circle().fill(slice.color).frame(width: 9, height: 9)
                            Text(slice.title).lineLimit(1)
                            Spacer(minLength: 6)
                            Text(ByteFormat.string(slice.bytes))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(slice.key == nil)
                }
            }
        }
    }
}
