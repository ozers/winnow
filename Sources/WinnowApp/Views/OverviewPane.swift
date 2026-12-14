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
        PaneScaffold {
            Card {
                if let space = monitor.space {
                    SpaceHeaderView(space: space, isLow: monitor.isLow, isProminent: true)
                } else if let failure = monitor.failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                } else {
                    ProgressView().controlSize(.small)
                }
            }

            Card {
                reclaimable
            }

            Card(padding: 14) {
                ProjectsLink(projects: state.projects) { state.navigation.selection = .projects }
            }

            // Only what came back. Seven rows of "nothing back" are seven
            // rows of nothing; each item's own page still has its reading.
            let returned = survey.refillReadings.filter { $0.observation.returned > 0 }
            if !returned.isEmpty {
                CardTitle("Since your last clean-up")
                Card {
                    CardRows(data: returned, id: \.key) { reading in
                        Button {
                            state.navigation.selection = .finding(reading.key)
                        } label: {
                            // The sentence already says how much came back;
                            // a bar under each row said it a second time.
                            HStack {
                                Text(reading.title)
                                    .lineLimit(1)
                                Spacer(minLength: 12)
                                Text(reading.observation.shortSummary)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .contentShape(.rect)
                            .help(reading.observation.summary)
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                    }
                }
            }

            if !survey.unreadableLocations.isEmpty {
                Card {
                    HStack(spacing: 12) {
                        Label("\(survey.unreadableLocations.count) locations could not be read", systemImage: "lock")
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Button("Grant Access…", action: AppState.shared.requestFullDiskAccess)
                            .buttonStyle(.bordered)
                    }
                }
            }

            if showsMore {
                Card {
                    CardRows(data: notes, id: \.label) { note in
                        DetailField(label: note.label, value: note.value)
                    }
                }
            }

            if !survey.findings.isEmpty {
                MoreButton(isExpanded: $showsMore)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 2)
            }
        }
        .actionBar {
            let bytes = survey.proposal.bytes(enabling: CleanupProposal.defaultGroups)
            if survey.findings.isEmpty {
                Text("Measuring…")
                    .foregroundStyle(.secondary)
            } else {
                BarFigure(bytes: bytes, caption: "ready to clean")
            }
            Button("Clean Up…", action: state.cleanup.review)
                .buttonStyle(.borderedProminent)
                .disabled(!state.isFree || survey.isScanning)
                .help("Measures again and shows what would go. Nothing moves until you confirm.")
        }
    }

    private struct Note {
        let label: String
        let value: String
    }

    private var notes: [Note] {
        var notes = [Note(
            label: "How it is measured",
            value: "Private bytes: clones and snapshot-held data are left out. A floor, not a promise."
        )]
        let totals = survey.totals
        if totals.returningCount > 0 {
            notes.append(Note(
                label: "Not counted",
                value: "\(ByteFormat.string(totals.returning)) in \(totals.returningCount == 1 ? "a cache" : "caches") that refill within minutes."
            ))
        }
        if let elsewhere = survey.findings.elsewhereSummary(atLeast: SurveyModel.noiseThreshold) {
            notes.append(Note(
                label: "On another disk",
                value: "\(elsewhere). Not counted or cleaned: it would free nothing on this Mac's disk."
            ))
        }
        if !survey.refillReadings.isEmpty {
            notes.append(Note(
                label: "Since your last clean-up",
                value: "What each cleaned place holds now, against straight after."
            ))
        }
        if !survey.unreadableLocations.isEmpty {
            notes.append(Note(
                label: "Locations that could not be read",
                value: "The figure is a floor until they can be read. Full Disk Access is only used to measure."
            ))
        }
        return notes
    }

    /// What freeing the whole total takes. An app that is open keeps its item
    /// out of reach, and then choosing it is not enough.
    private var condition: String {
        let open = Set(survey.findings.compactMap(\.target.openApp)).sorted()
        return open.isEmpty ? "if you choose all of it" : "if you quit \(open.formatted(.list(type: .and).locale(Locale(identifier: "en")))) and choose all of it"
    }

    @ViewBuilder
    private var reclaimable: some View {
        if survey.findings.isEmpty {
            if survey.isScanning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(survey.measuring.map { "Measuring \($0)…" } ?? "Measuring…")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else {
                Text("Nothing measured yet.")
                    .foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                // Stacked, not side by side: beside each other the figure
                // and its label fought for width, and in a narrow column the
                // figure lost and broke across two lines.
                VStack(alignment: .leading, spacing: 0) {
                    Text(ByteFormat.string(survey.reclaimableTotal))
                        .font(Look.figure(40))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text("can be freed, \(condition)")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .help("More than Clean Up takes by itself: some of it holds data, or will be downloaded again by its app.")
                }
                Breakdown(
                    findings: survey.lasting,
                    total: survey.reclaimableTotal,
                    select: { state.navigation.selection = .finding($0) }
                )
            }
        }
    }
}

/// The way to the projects, with their own figure: it is not part of the one
/// above, because it can be on another disk and is deleted another way.
private struct ProjectsLink: View {
    let projects: ProjectsModel
    let open: () -> Void

    private var detail: String {
        guard let report = projects.report else { return projects.isLooking ? "Looking…" : "Not counted above" }
        let idle = report.builds.filter { $0.isIdle() }.reduce(Int64(0)) { $0 + $1.total.reclaimable }
        return idle > 0 ? "\(ByteFormat.string(idle)) idle" : "Nothing idle"
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: Pane.projectsSymbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text("Build output in projects")
                    .lineLimit(1)
                Spacer(minLength: 12)
                Text(detail)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help("Not counted in the figure above. Idle means not built, committed to or in use for two weeks.")
    }
}

/// What the reclaimable figure is made of: one bar, the three largest items
/// from dark to light, the rest gathered into "N more". Every item is in the sidebar;
/// this is the shape of it, not a second list.
struct Breakdown: View {
    let findings: [Finding]
    let total: Int64
    let select: (String) -> Void

    private static let named = 3
    /// Between segments. `widths(for:in:)` subtracts it, so a bar drawn
    /// from those widths must lay them out with exactly this spacing.
    static let gap: CGFloat = 2
    private static let minimumSegment: CGFloat = 4

    private struct Slice: Identifiable {
        let id: String
        let title: String
        let bytes: Int64
        let color: Color
        /// The item to open, or `nil` for "Other".
        let key: String?
    }

    private var slices: [Slice] {
        let top = findings.prefix(Self.named)
        var slices = top.enumerated().map { index, finding in
            Slice(
                id: finding.target.key,
                title: finding.target.title,
                bytes: finding.total.reclaimable,
                color: Look.step(index),
                key: finding.target.key
            )
        }
        let rest = findings.dropFirst(Self.named)
        let restBytes = rest.reduce(0) { $0 + $1.total.reclaimable }
        if restBytes > 0 {
            slices.append(Slice(
                id: "other",
                title: "\(rest.count) more",
                bytes: restBytes,
                color: Look.step(Self.named),
                key: nil
            ))
        }
        return slices
    }

    /// Segment widths that add up to exactly `width`.
    ///
    /// Each sliver gets a minimum so it can be seen, and the minimums are
    /// paid for by the large segments. Giving every segment its minimum on
    /// top of its share is how the bar used to end up wider than its track,
    /// with the last slivers hanging off the rounded end.
    static func widths(for bytes: [Int64], in width: CGFloat) -> [CGFloat] {
        guard !bytes.isEmpty else { return [] }
        let available = max(0, width - gap * CGFloat(bytes.count - 1))
        let sum = CGFloat(max(bytes.reduce(0, +), 1))
        let shares = bytes.map { available * CGFloat($0) / sum }
        let small = shares.map { $0 < minimumSegment }
        let reserved = CGFloat(small.filter { $0 }.count) * minimumSegment
        let large = zip(shares, small).filter { !$0.1 }.reduce(0) { $0 + $1.0 }
        guard large > 0, reserved < available else {
            // Nothing to borrow from: share the track evenly.
            return bytes.map { _ in available / CGFloat(bytes.count) }
        }
        let scale = (available - reserved) / large
        return zip(shares, small).map { $1 ? minimumSegment : $0 * scale }
    }

    var body: some View {
        let slices = slices
        VStack(alignment: .leading, spacing: 12) {
            GeometryReader { geometry in
                let widths = Self.widths(for: slices.map(\.bytes), in: geometry.size.width)
                HStack(spacing: Self.gap) {
                    ForEach(Array(slices.enumerated()), id: \.element.id) { index, slice in
                        Rectangle()
                            .fill(slice.color)
                            .frame(width: widths[index])
                    }
                }
                .clipShape(.capsule)
            }
            .frame(height: 10)
            .accessibilityHidden(true)

            // As many columns as fit, so a narrow window gets one column of
            // whole names instead of two columns of "Brow…".
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 230), spacing: 24, alignment: .leading)],
                alignment: .leading,
                spacing: 6
            ) {
                ForEach(slices) { slice in
                    Button {
                        if let key = slice.key { select(key) }
                    } label: {
                        HStack(spacing: 8) {
                            Circle().fill(slice.color).frame(width: 8, height: 8)
                            Text(slice.title).lineLimit(1)
                            Spacer(minLength: 6)
                            Text(ByteFormat.string(slice.bytes))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    // A legend entry is not somewhere the keyboard focus ring
                    // belongs; it drew a blue box round the first one.
                    .focusEffectDisabled()
                    .disabled(slice.key == nil)
                }
            }
        }
    }
}
