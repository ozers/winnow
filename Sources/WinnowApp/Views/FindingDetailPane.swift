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
    /// Opens the confirmation for removing this one item. `nil` when Winnow
    /// cannot remove it.
    let remove: (() -> Void)?

    // Starts open only when the snapshot harness asks, so the expanded
    // layout can be looked at too.
    @State private var showsMore = AppSnapshots.expandsMore

    private var target: Target { finding.target }
    private var isTrash: Bool { target.key == Catalog.trashKey }

    var body: some View {
        PaneScaffold {
            Card {
                header
            }

            Card(padding: 14) {
                HStack(spacing: 0) {
                    FactTile(
                        caption: "Recovery",
                        value: target.tier.shortLabel,
                        symbol: target.tier.symbol,
                        detail: target.regeneration.advice
                    )
                    Divider().frame(height: 64)
                    FactTile(
                        caption: "Refills",
                        value: target.refill.shortLabel,
                        symbol: target.refill.symbol,
                        detail: target.refill.detail
                    )
                    Divider().frame(height: 64)
                    FactTile(
                        caption: "Remove with",
                        value: finding.removal.label,
                        symbol: finding.removal.symbol
                    )
                }
            }

            if let reading {
                CardTitle("Since your last clean-up")
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(reading.observation.shortSummary)
                        ShareBar(fraction: reading.observation.fraction)
                    }
                    .help(reading.observation.summary)
                }
            }

            // For an advice-only item the command is the whole answer, so it
            // is not something to go looking for.
            if finding.isAdviceOnly, let command = target.cleanupCommand {
                CardTitle("Clear it with")
                Card {
                    CommandRow(command: command)
                }
            }

            if !finding.located.isEmpty {
                // One folder speaks for itself; a title only for several.
                if finding.located.count > 1 { CardTitle("Locations") }
                Card {
                    CardRows(data: finding.located, id: \.path) { entry in
                        LocationRow(
                            path: entry.path,
                            bytes: entry.total.reclaimable,
                            isUnreadable: finding.gaps.contains {
                                $0.path == entry.path && $0.reason == .permissionDenied
                            }
                        )
                    }
                }
            }

            if showsMore {
                Card {
                    CardRows(data: fields, id: \.label) { field in
                        LeadField(label: field.label, value: field.value)
                    }
                }
                if !finding.isAdviceOnly, let command = target.regeneration.commandText {
                    CardTitle("To restore it")
                    Card {
                        CommandRow(command: command)
                    }
                }
            }

            HStack {
                MoreButton(isExpanded: $showsMore)
                Spacer()
                // The way to the things Clean Up will not touch on its own:
                // one item, named and confirmed.
                if let app = target.openApp {
                    Text("Quit \(app), then scan again")
                        .foregroundStyle(.secondary)
                        .help("\(app) is using this. Winnow removes it only while \(app) is closed.")
                } else if let remove, finding.total.reclaimable > 0 {
                    Button(isTrash ? "Empty Trash…" : "Move to Trash…", role: .destructive, action: remove)
                        .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 2)
        }
    }

    private struct Field {
        let label: String
        let value: String
    }

    private var fields: [Field] {
        // Not here, because they are already on the pane: who made it (under
        // the title), how it comes back and whether it refills (the tiles,
        // with the full sentence as their tooltip), and what was measured
        // since the last clean-up (its card's tooltip).
        var fields = [
            Field(label: "If you delete it", value: target.consequence),
        ]
        if case .leftover(_, let confidence, let modified, let match) = target.origin {
            let age = modified.formatted(.relative(presentation: .named))
            fields.append(Field(label: "Last written", value: "\(age), nothing since."))
            let sure: String
            switch (match, confidence) {
            case (.launchAgent, _):
                sure = "The program it starts is no longer on this Mac."
            case (.folderName, _):
                sure = "By folder name only; no installed app has that name. Check it isn't another app's."
            case (.bundleID, .likely):
                sure = "No app by this maker is installed."
            case (.bundleID, .possible):
                sure = "Another app by this maker is installed, or it belongs to a command-line tool."
            }
            fields.append(Field(label: "How sure", value: sure))
        }
        if let note = finding.discrepancyNote {
            fields.append(Field(label: "About this figure", value: note))
        }
        return fields
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                IconTile(symbol: target.symbol)
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.title)
                        .font(.title2.weight(.semibold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                    Text(target.producer)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(target.producer)
                }
                Spacer(minLength: 12)
                // Advice-only items have nothing for Winnow to measure — the
                // tool that owns the space is the only thing that can report
                // it — so no figure, rather than a confident "Zero KB".
                if !finding.isAdviceOnly {
                    Text(ByteFormat.string(finding.total.reclaimable))
                        .font(Look.figure(24))
                        .monospacedDigit()
                        // A size is never the thing that gets cut short.
                        .fixedSize()
                        .layoutPriority(1)
                }
            }

            if let shareOfTotal {
                VStack(alignment: .leading, spacing: 4) {
                    ShareBar(fraction: shareOfTotal)
                    Text("\(shareOfTotal.formatted(.percent.precision(.fractionLength(0)))) of what can be freed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// A label beside its answer, with the answer's first sentence up front and
/// the rest smaller beneath it: the first sentence is the answer, the rest is
/// for whoever wants the reasons. Read across, not down a column of
/// paragraphs.
private struct LeadField: View {
    let label: String
    let value: String

    private var parts: (lead: String, rest: String?) {
        let text = value.prefix(1).uppercased() + value.dropFirst()
        // The first ". " that ends a sentence; "e.g." and paths are rare in
        // these, and a wrong split only moves text, it never loses it.
        guard let end = text.range(of: ". ") else { return (text, nil) }
        let lead = String(text[..<end.lowerBound]) + "."
        let rest = String(text[end.upperBound...]).trimmingCharacters(in: .whitespaces)
        return (lead, rest.isEmpty ? nil : rest)
    }

    var body: some View {
        let parts = parts
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 130, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(parts.lead)
                    .fixedSize(horizontal: false, vertical: true)
                if let rest = parts.rest {
                    Text(rest)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
    }
}
