import SwiftUI
import WinnowKit

/// The window: every measured item on the left, the whole story of one on the
/// right.
///
/// The standard macOS shape for "a list of things, and what each one is" —
/// a sidebar and a detail column — because a user who has seen Mail, Notes or
/// System Settings already knows how to use it.
struct MainWindowView: View {
    let state: AppState

    private var survey: SurveyModel { state.survey }
    private var cleanup: CleanupModel { state.cleanup }

    @State private var showsSmallLeftovers = false

    var body: some View {
        @Bindable var navigation = state.navigation

        NavigationSplitView {
            List(selection: $navigation.selection) {
                Label("Overview", systemImage: "internaldrive")
                    .tag(Pane.overview)
                ProjectsRow(projects: state.projects)
                Label("Large Folders", systemImage: "square.grid.2x2")
                    .tag(Pane.map)
                Label("Checkup", systemImage: "stethoscope")
                    .tag(Pane.doctor)

                if !survey.lasting.isEmpty {
                    Section("Can be freed") {
                        ForEach(survey.lasting) { SidebarRow(finding: $0) }
                    }
                }
                if !survey.leftovers.isEmpty || !survey.smallLeftovers.isEmpty {
                    Section("Left by removed apps") {
                        ForEach(survey.leftovers) { SidebarRow(finding: $0) }
                        if showsSmallLeftovers {
                            ForEach(survey.smallLeftovers) { SidebarRow(finding: $0) }
                        }
                        if !survey.smallLeftovers.isEmpty {
                            SmallItemsToggle(items: survey.smallLeftovers, isShowing: $showsSmallLeftovers)
                        }
                    }
                }
                if !survey.returning.isEmpty {
                    Section("Refills within minutes") {
                        ForEach(survey.returning) { SidebarRow(finding: $0) }
                    }
                }
                if !survey.advisory.isEmpty {
                    Section("Cleared by their own tool") {
                        ForEach(survey.advisory) { SidebarRow(finding: $0) }
                    }
                }
            }
            // Narrow enough at its widest that it cannot crowd the detail
            // column out: dragged to 380 in a small window, it left the
            // figures beside it wrapping across two lines.
            .navigationSplitViewColumnWidth(min: 220, ideal: 270, max: 320)
        } detail: {
            detail
                // Below this the content stops making sense, so the column
                // stops shrinking and the sidebar gives way instead.
                .navigationSplitViewColumnWidth(min: 460, ideal: 640)
        }
        .navigationTitle("Winnow")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem {
                Button("Scan Again", systemImage: "arrow.clockwise", action: survey.refresh)
                    .disabled(survey.isScanning || !state.isFree)
                    .help("Measure everything again. Scanning only reads.")
            }
            // On the Overview the same button is in the bar, with its figure.
            if state.navigation.selection != .overview, state.navigation.selection != nil {
                ToolbarItem(placement: .primaryAction) {
                    // Named for what the click does, which is measure and show.
                    // The button that moves anything is in the sheet and says so.
                    Button("Clean Up…", action: cleanup.review)
                        .disabled(!state.isFree || survey.isScanning)
                        .help("See what Winnow would move to the Trash. Nothing moves until you confirm.")
                }
            }
        }
        // A sheet, now that there is a real window to hang it on. The popover
        // could not hold one: its window closes whenever focus leaves.
        .sheet(isPresented: cleanupIsPresented) {
            CleanupSheet(cleanup: cleanup)
                .frame(width: 460)
                .interactiveDismissDisabled(cleanup.isBusy)
        }
        .sheet(isPresented: projectsIsPresented) {
            ProjectsSheet(projects: state.projects)
                .frame(width: 460)
                .interactiveDismissDisabled(state.projects.isBusy)
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch state.navigation.selection {
        case .finding(let key):
            if let finding = survey.finding(key) {
                FindingDetailPane(
                    finding: finding,
                    reading: survey.reading(for: key),
                    shareOfTotal: share(of: finding),
                    remove: finding.isAdviceOnly ? nil : { cleanup.askToRemove(finding) }
                )
                    // A new item starts at the top, not wherever the last one
                    // was scrolled to.
                    .id(key)
            } else {
                ContentUnavailableView(
                    "No longer there",
                    systemImage: "questionmark.folder",
                    description: Text("This item was not found by the last scan.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Backdrop())
            }
        case .projects:
            ProjectsPane(state: state)
        case .map:
            MapPane(state: state)
        case .doctor:
            DoctorPane(state: state)
        case .overview, nil:
            OverviewPane(state: state)
        }
    }

    /// Only for items the headline figure counts: a share of a total the item
    /// is not part of would be a made-up number.
    private func share(of finding: Finding) -> Double? {
        let total = survey.reclaimableTotal
        // Leftovers are not part of that total, so they have no share of it.
        guard total > 0, !finding.isAdviceOnly, !finding.target.isLeftover,
              finding.target.refill.isWorthCounting,
              finding.total.reclaimable > 0 else { return nil }
        return min(1, Double(finding.total.reclaimable) / Double(total))
    }

    private var subtitle: String {
        if survey.isScanning {
            return survey.measuring.map { "Measuring \($0)…" } ?? "Measuring…"
        }
        guard let finishedAt = survey.finishedAt else { return "" }
        return "Scanned \(finishedAt.formatted(.relative(presentation: .named)))"
    }

    private var projectsIsPresented: Binding<Bool> {
        Binding(
            get: { !state.projects.isIdle },
            set: { if !$0 { state.projects.dismiss() } }
        )
    }

    private var cleanupIsPresented: Binding<Bool> {
        Binding(
            get: { !cleanup.isIdle },
            // `cancel` refuses while a clean-up is running, so the sheet cannot
            // be dismissed out from under one.
            set: { if !$0 { cleanup.cancel() } }
        )
    }
}

/// The row that stands for the leftovers too small to list: how many, how
/// much, and a click to show them. Counted, so nothing is silently left out.
private struct SmallItemsToggle: View {
    let items: [Finding]
    @Binding var isShowing: Bool

    private var bytes: Int64 { items.reduce(0) { $0 + $1.total.reclaimable } }

    var body: some View {
        Button {
            isShowing.toggle()
        } label: {
            HStack(spacing: 6) {
                Label(
                    isShowing ? "Hide the small ones" : "\(items.count) under \(ByteFormat.string(SurveyModel.noiseThreshold))",
                    systemImage: isShowing ? "chevron.up" : "ellipsis"
                )
                .lineLimit(1)
                Spacer(minLength: 6)
                if !isShowing {
                    Text(ByteFormat.string(bytes))
                        .monospacedDigit()
                }
            }
            .foregroundStyle(.secondary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(isShowing ? "Hide leftovers under \(ByteFormat.string(SurveyModel.noiseThreshold))" : "Show \(items.count) leftovers under \(ByteFormat.string(SurveyModel.noiseThreshold)), \(ByteFormat.string(bytes)) together")
    }
}

private struct ProjectsRow: View {
    let projects: ProjectsModel

    var body: some View {
        HStack(spacing: 6) {
            Label("Projects", systemImage: Pane.projectsSymbol)
            Spacer(minLength: 6)
            if let builds = projects.report?.builds, !builds.isEmpty {
                Text(ByteFormat.string(builds.reduce(0) { $0 + $1.total.reclaimable }))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .tag(Pane.projects)
    }
}

private struct SidebarRow: View {
    let finding: Finding

    var body: some View {
        HStack(spacing: 6) {
            Label(finding.target.title, systemImage: finding.target.symbol)
                .lineLimit(1)
                // The full name, for the ones the sidebar has to cut short.
                .help(finding.target.title)
            Spacer(minLength: 6)
            // Advice-only rows have nothing for Winnow to measure, so they get
            // no figure rather than a confident zero.
            if !finding.isAdviceOnly {
                Text(ByteFormat.string(finding.total.reclaimable))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .tag(Pane.finding(finding.target.key))
    }
}
