import SwiftUI
import WinnowKit

/// One measured item, in full.
///
/// This is the point of the app. Other cleaners show a size and a risk colour,
/// which leaves the user to decide blind, so they decide nothing. Here every
/// item answers: who made this, what breaks, what brings it back, and whether
/// it comes back on its own.
struct FindingDetailPane: View {
    let finding: Finding
    let reading: RefillReading?

    private var target: Target { finding.target }

    var body: some View {
        Form {
            Section {
                header
            }

            Section {
                DetailField(label: "Made by", value: target.producer)
                DetailField(label: "If you delete it", value: target.consequence)
                DetailField(label: "Getting it back", value: target.regeneration.advice)
                DetailField(label: "Coming back on its own", value: target.refill.detail)
            }

            if let reading {
                Section {
                    Text(reading.observation.summary)
                } header: {
                    Text("Measured on this Mac")
                } footer: {
                    Text("A reading, not a rate: what this place holds now against what it held straight after the last sweep.")
                }
            }

            if let command = target.cleanupCommand ?? target.regeneration.commandText {
                Section {
                    CommandRow(command: command)
                } header: {
                    Text(target.cleanupCommand != nil ? "To clear it" : "To restore it")
                } footer: {
                    if finding.isAdviceOnly {
                        Text("Only this tool's own command clears it safely. Winnow does not touch it.")
                    }
                }
            }

            if !finding.located.isEmpty {
                Section {
                    ForEach(finding.located, id: \.path) { entry in
                        LocationRow(path: entry.path, bytes: entry.total.reclaimable)
                    }
                } header: {
                    Text(finding.located.count == 1 ? "Location" : "Locations")
                } footer: {
                    if let note = finding.discrepancyNote {
                        Text(note)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(target.title)
                    .font(.title2.weight(.semibold))
                Spacer(minLength: 12)
                // Advice-only items have nothing for Winnow to measure — the
                // tool that owns the space is the only thing that can report
                // it — so no figure, rather than a confident "Zero KB".
                if !finding.isAdviceOnly {
                    Text(ByteFormat.string(finding.total.reclaimable))
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                TierBadge(tier: target.tier)
                Text(target.tier.explanation)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
    }
}
