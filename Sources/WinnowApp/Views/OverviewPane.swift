import AppKit
import SwiftUI
import WinnowKit

/// The disk as a whole: what is free, what could be, and what Winnow could not
/// see.
struct OverviewPane: View {
    let state: AppState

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

            if !survey.refillReadings.isEmpty {
                Section {
                    ForEach(survey.refillReadings) { reading in
                        Button {
                            state.navigation.selection = .finding(reading.key)
                        } label: {
                            LabeledContent(reading.title, value: reading.observation.summary)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Since your last sweep")
                } footer: {
                    Text("Measured on this Mac: what each swept place holds now, against what it held straight after the sweep.")
                }
            }

            if !survey.unreadableLocations.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(
                            "\(survey.unreadableLocations.count) locations could not be read",
                            systemImage: "lock"
                        )
                        .fontWeight(.medium)
                        Text("The figure above is a floor until Winnow can read them. Full Disk Access is only used to measure.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Privacy & Security…", action: openFullDiskAccessSettings)
                            .padding(.top, 2)
                    }
                    .padding(.vertical, 4)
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
                Text("Nothing measured yet. Scanning only reads; it never deletes anything.")
                    .foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(ByteFormat.string(survey.reclaimableTotal))
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text("would be freed, and stay freed, across \(survey.totals.lastingCount) items")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Text("Measured as private bytes, so clones and snapshot-held data are already excluded. Treat it as a floor, never a promise.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)

                // Named, but kept out of the figure above. A cache that is
                // back before the window closes was never space reclaimed.
                let totals = survey.totals
                if totals.returningCount > 0 {
                    Text("\(ByteFormat.string(totals.returning)) more sits in \(totals.returningCount == 1 ? "a cache" : "caches") that refill within minutes. Listed in the sidebar, not counted here.")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 6)
        }
    }

    private func openFullDiskAccessSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        NSWorkspace.shared.open(url)
    }
}
