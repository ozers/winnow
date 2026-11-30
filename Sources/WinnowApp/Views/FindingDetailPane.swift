import SwiftUI
import WinnowKit

/// One measured item.
///
/// What a person needs to decide is drawn: how big, how it comes back, whether
/// it refills, how it is removed. The sentences that explain each of those are
/// still here, one click away under "More…", because they are the point of
/// the app — but a wall of them was hiding the answer they exist to support.
struct FindingDetailPane: View {
    let finding: Finding
    let reading: RefillReading?
    /// Share of everything that can be freed, when this item is part of it.
    let shareOfTotal: Double?
    /// Removes this one item, once confirmed. `nil` when Winnow cannot.
    let remove: (() -> Void)?

    @State private var confirmsRemoval = false

    // Starts open only when the snapshot harness asks, so the expanded
    // layout can be looked at too.
    @State private var showsMore = AppSnapshots.expandsMore

    private var target: Target { finding.target }
    private var isTrash: Bool { target.key == Catalog.trashKey }

    var body: some View {
        Form {
            Section {
                header
            }

            Section {
                HStack(spacing: 0) {
                    FactTile(
                        caption: "Recovery",
                        value: target.tier.shortLabel,
                        symbol: target.tier.symbol,
                        tint: target.tier.tint
                    )
                    Divider()
                    FactTile(
                        caption: "Refills",
                        value: target.refill.shortLabel,
                        symbol: target.refill.symbol
                    )
                    Divider()
                    FactTile(
                        caption: "Remove with",
                        value: finding.removal.label,
                        symbol: finding.removal.symbol
                    )
                }
                .padding(.vertical, 8)
            }

            if let reading {
                Section("Since your last clean-up") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(reading.observation.shortSummary)
                        ShareBar(fraction: reading.observation.fraction, tint: .orange)
                    }
                    .padding(.vertical, 4)
                }
            }

            // For an advice-only item the command is the whole answer, so it
            // is not something to go looking for.
            if finding.isAdviceOnly, let command = target.cleanupCommand {
                Section("Clear it with") {
                    CommandRow(command: command)
                }
            }

            if !finding.located.isEmpty {
                Section(finding.located.count == 1 ? "Location" : "Locations") {
                    ForEach(finding.located, id: \.path) { entry in
                        LocationRow(path: entry.path, bytes: entry.total.reclaimable)
                    }
                }
            }

            if showsMore {
                Section {
                    DetailField(label: "Made by", value: target.producer)
                    DetailField(label: "If you delete it", value: target.consequence)
                    DetailField(label: "Getting it back", value: target.regeneration.advice)
                    DetailField(label: "Coming back on its own", value: target.refill.detail)
                    if let reading {
                        DetailField(label: "Measured on this Mac", value: reading.observation.summary)
                    }
                    if let note = finding.discrepancyNote {
                        DetailField(label: "About this figure", value: note)
                    }
                }
                if !finding.isAdviceOnly, let command = target.regeneration.commandText {
                    Section("To restore it") {
                        CommandRow(command: command)
                    }
                }
            }

            Section {
                HStack {
                    MoreButton(isExpanded: $showsMore)
                    Spacer()
                    // The way to the things Clean Up will not touch: one
                    // item, named and confirmed.
                    if remove != nil, finding.total.reclaimable > 0 {
                        Button(isTrash ? "Empty Trash…" : "Move to Trash…", role: .destructive) {
                            confirmsRemoval = true
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            isTrash
                ? "Empty the Trash?"
                : "Move \(target.title) to the Trash?",
            isPresented: $confirmsRemoval
        ) {
            Button(isTrash ? "Empty Trash" : "Move to Trash", role: .destructive) { remove?() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(isTrash ? "This cannot be undone." : target.consequence)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                IconTile(symbol: target.symbol, tint: target.tier.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.title)
                        .font(.title2.weight(.semibold))
                    Text(target.producer)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                // Advice-only items have nothing for Winnow to measure — the
                // tool that owns the space is the only thing that can report
                // it — so no figure, rather than a confident "Zero KB".
                if !finding.isAdviceOnly {
                    Text(ByteFormat.string(finding.total.reclaimable))
                        .font(.system(.title, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                }
            }

            if let shareOfTotal {
                VStack(alignment: .leading, spacing: 4) {
                    ShareBar(fraction: shareOfTotal, tint: target.tier.tint)
                    Text("\(Int((shareOfTotal * 100).rounded()))% of what can be freed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 6)
    }
}
