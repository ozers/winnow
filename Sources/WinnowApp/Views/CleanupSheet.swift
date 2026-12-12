import AppKit
import SwiftUI
import WinnowKit

/// The review-and-carry-out sheet on the window.
///
/// The user decides by kind, not by row: three groups, each a switch, each
/// already set the way a careful person would set it. One figure says what
/// the switches add up to, and the button under it says exactly what happens.
struct CleanupSheet: View {
    let cleanup: CleanupModel

    // Starts open only when the snapshot harness asks.
    @State private var showsMore = AppSnapshots.expandsMore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch cleanup.phase {
            case .idle:
                EmptyView()
            case .nothingToDo:
                message(
                    symbol: "sparkles",
                    tint: .green,
                    title: "Nothing to clean",
                    detail: "Everything Winnow can clear is already empty."
                )
            case .preparing:
                measuring(cleanup.measuring)
            case .reviewing(let proposal, let plans):
                review(proposal: proposal, plans: plans)
            case .confirming(let finding):
                confirm(finding)
            case .running(let label):
                running(label, freeing: cleanup.freeing)
            case .finished(let result):
                finished(result)
            case .failed(let reason):
                message(
                    symbol: "exclamationmark.triangle.fill",
                    tint: .orange,
                    title: "The clean-up did not run",
                    detail: "Nothing was moved. \(reason)"
                )
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Review

    private func review(proposal: CleanupProposal, plans: CleanupProposal.Plans) -> some View {
        let enabled = cleanup.enabled
        let named = cleanup.named
        let bytes = proposal.bytes(enabling: enabled, including: named)
        // Small ones are noise here; they are still in the window's list.
        let offered = proposal.optional
            .filter { $0.total.reclaimable >= SurveyModel.noiseThreshold }
            .prefix(5)
            .map { $0 }
        let emptiesTrash = enabled.contains(.trash) && proposal.bucket(.trash) != nil

        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 0) {
                Text(ByteFormat.string(bytes))
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                // With the Trash emptied the space really comes back. Without
                // it nothing is free yet, and the line says which.
                Text(emptiesTrash ? "will be freed" : "will move to the Trash")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }

            RowGroup {
                ForEach(proposal.buckets) { bucket in
                    GroupRow(
                        bucket: bucket,
                        isOn: enabled.contains(bucket.group),
                        toggle: { cleanup.toggle(bucket.group) }
                    )
                    if bucket.id != proposal.buckets.last?.id { Divider().padding(.leading, 30) }
                }
            }

            // The things where something is actually lost. Each is its own
            // switch, each starts off, and each says what goes behind its
            // info button.
            if !offered.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Only if you say so")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .help("These hold data that does not come back. They are never switched on for you.")
                    RowGroup {
                        ForEach(offered) { finding in
                            ItemRow(
                                finding: finding,
                                isOn: named.contains(finding.target.key),
                                toggle: { cleanup.toggleItem(finding.target.key) }
                            )
                            if finding.id != offered.last?.id { Divider().padding(.leading, 30) }
                        }
                    }
                }
            }

            // Without the Trash row there is no way to free the space from
            // here, and the reason is not something to leave under "More…".
            if proposal.trashIsUnreadable {
                HStack(spacing: 10) {
                    Image(systemName: "lock")
                        .foregroundStyle(.secondary)
                    Text("Can't read the Trash, so can't empty it.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Grant Access…", action: AppState.shared.requestFullDiskAccess)
                        .controlSize(.small)
                }
            }

            if showsMore {
                Text("Everything goes to the Trash first and can be put back until it is emptied. Emptying it can't be undone.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                MoreButton(isExpanded: $showsMore)
                Spacer()
                Button("Cancel", action: cleanup.cancel)
                    .keyboardShortcut(.cancelAction)
                // The label says the irreversible half out loud whenever it
                // is part of what the click does.
                // Return does not press it: a sheet that comes forward while
                // someone is typing would take that Return as a yes.
                Button(emptiesTrash ? "Clean Up & Empty Trash" : "Clean Up", action: cleanup.apply)
                    .primaryActionStyle()
                    .disabled(plans.isEmpty)
            }
        }
    }

    // MARK: - One item

    /// The question for a single named item, with room for its answer.
    ///
    /// The consequence is the whole reason to pause here, so it gets a full
    /// line width and body type rather than whatever an alert leaves it.
    private func confirm(_ finding: Finding) -> some View {
        let target = finding.target
        let isTrash = target.key == Catalog.trashKey

        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                IconTile(symbol: target.symbol, tint: isTrash ? .red : target.tier.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isTrash ? "Empty the Trash?" : "Move \(target.title) to the Trash?")
                        .font(.title2.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(ByteFormat.string(finding.total.reclaimable))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            Text(target.consequence)
                .fixedSize(horizontal: false, vertical: true)

            Label(
                isTrash
                    ? "This cannot be undone."
                    : "It stays in the Trash, and can be put back, until you empty it.",
                systemImage: isTrash ? "exclamationmark.triangle" : "arrow.uturn.backward"
            )
            .font(.callout)
            .foregroundStyle(isTrash ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))

            HStack(spacing: 8) {
                Spacer()
                // Return does not carry out a removal: the only key that
                // answers this sheet is Escape.
                Button("Cancel", action: cleanup.cancel)
                    .keyboardShortcut(.cancelAction)
                Button(isTrash ? "Empty Trash" : "Move to Trash", role: .destructive) {
                    cleanup.remove(target)
                }
            }
        }
    }

    // MARK: - Afterwards

    @ViewBuilder
    private func finished(_ result: CleanupResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if result.nothingMoved {
                headline(symbol: "exclamationmark.circle.fill", tint: .orange, title: "Nothing was moved", detail: nil)
            } else {
                if result.emptiedTrash {
                    // What the volume says, not what was planned. When macOS
                    // has not caught up, say so rather than print a made-up
                    // figure.
                    if let freed = result.observedFreed, freed > 0 {
                        DoneFigure(figure: ByteFormat.string(freed), caption: "freed")
                        if let before = result.spaceBefore, let after = result.spaceAfter {
                            BeforeAfterBar(before: before, after: after)
                        }
                    } else {
                        headline(
                            symbol: "checkmark.circle.fill",
                            tint: .green,
                            title: "Cleaned up",
                            detail: "macOS has not released the space yet. It can take a moment."
                        )
                    }
                } else {
                    // Without the second half, a free-space figure that has
                    // not budged reads as a failure.
                    DoneFigure(
                        figure: ByteFormat.string(result.trashedBytes),
                        caption: "moved to the Trash. Empty it to free the space."
                    )
                }
                RemovedItems(items: result.items)
            }

            if showsMore || result.nothingMoved {
                details(result)
            }

            HStack(spacing: 8) {
                if result.hasDetails && !result.nothingMoved {
                    MoreButton(isExpanded: $showsMore)
                }
                Spacer()
                if !result.nothingMoved && !result.emptiedTrash {
                    Button("Open Trash", action: openTrash)
                }
                Button("Done", action: cleanup.cancel)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// Lines this many and no more: a clean-up that went wrong everywhere
    /// would otherwise print one line per folder, taller than any screen.
    private static let detailLimit = 6

    private func detailLines(_ result: CleanupResult) -> [String] {
        let partial = result.partial.map { outcome in
            // Counted, never weighed, when macOS would not open them:
            // calling them zero is the one thing this tool must not do.
            let unknown = outcome.unmeasuredSkipped.count == outcome.skipped.count
            return "\(abbreviated(outcome.path)): \(outcome.skipped.count) \(outcome.skipped.count == 1 ? "entry" : "entries") stayed\(unknown ? ", size unknown" : outcome.skippedBytes > 0 ? ", holding \(ByteFormat.string(outcome.skippedBytes))" : "")"
        }
        let refused = result.refused.compactMap { outcome -> String? in
            guard case .refused(let reason) = outcome.result else { return nil }
            return "\(abbreviated(outcome.path)): \(reason.explanation)"
        }
        return partial + refused
    }

    @ViewBuilder
    private func details(_ result: CleanupResult) -> some View {
        let lines = detailLines(result)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(lines.prefix(Self.detailLimit), id: \.self) { line in
                Text(line)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            if lines.count > Self.detailLimit {
                // The full list is in the tooltip; nothing is hidden for good.
                Text("and \(lines.count - Self.detailLimit) more")
                    .help(lines.dropFirst(Self.detailLimit).joined(separator: "\n"))
            }
            ForEach(result.leftovers, id: \.self) { leftover in
                Label(leftover, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Pieces

    private func measuring(_ progress: CleanupModel.Measuring?) -> some View {
        WorkingView(
            symbol: "magnifyingglass",
            tint: .blue,
            title: "Measuring…",
            detail: progress?.title ?? "Looking for what can go",
            fraction: progress?.fraction ?? 0
        )
    }

    private func running(_ label: String, freeing: CleanupModel.Freeing?) -> some View {
        // Nothing comes back while things are still on their way to the
        // Trash, so until then it says that rather than "0 freed".
        let hasFreed = (freeing?.freed ?? 0) >= SurveyModel.noiseThreshold
        return WorkingView(
            symbol: "sparkles",
            tint: .green,
            title: label,
            detail: hasFreed ? "\(ByteFormat.string(freeing?.freed ?? 0)) freed so far" : "This can take a minute",
            // No bar when nothing is being freed: there is nothing to show.
            fraction: freeing?.fraction
        )
    }

    private func headline(symbol: String, tint: Color, title: String, detail: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 34))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.weight(.semibold))
                if let detail {
                    Text(detail)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func message(symbol: String, tint: Color, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            headline(symbol: symbol, tint: tint, title: title, detail: detail)
            HStack {
                Spacer()
                Button("Done", action: cleanup.cancel)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    private func openTrash() {
        let trash = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/.Trash")
        NSWorkspace.shared.open(trash)
    }
}

/// Something is under way: what, what it is on, and how far along.
///
/// The bar is drawn rather than a `ProgressView`, so it matches the disk's
/// bar and the snapshot harness can see it.
private struct WorkingView: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    /// `nil` leaves the bar out, for work with no measurable end.
    let fraction: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(tint)
                    .symbolEffect(.pulse, options: .repeating)
                    .frame(width: 44, height: 44)
                    .background(tint.opacity(0.14), in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.title2.weight(.semibold))
                    Text(detail)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            if let fraction {
                GeometryReader { geometry in
                    Capsule()
                        .fill(.quaternary)
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(tint)
                                // A sliver from the start, so it reads as a
                                // bar that has not moved yet.
                                .frame(width: max(8, geometry.size.width * fraction))
                        }
                }
                .frame(height: 8)
                .animation(.smooth(duration: 0.5), value: fraction)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(detail)")
        .accessibilityValue(fraction.map { "\(Int($0 * 100)) percent" } ?? "")
    }
}

/// The result, set like the figure the review promised, so the two compare.
private struct DoneFigure: View {
    let figure: String
    let caption: String

    @State private var hasAppeared = false

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 0) {
                Text(figure)
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(caption)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(.green)
                .symbolEffect(.bounce, value: hasAppeared)
                .accessibilityHidden(true)
        }
        .onAppear { hasAppeared = true }
    }
}

/// The disk, with the part that came back in green between what is still
/// used and what was already free.
private struct BeforeAfterBar: View {
    let before: VolumeSpace
    let after: VolumeSpace

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isRevealed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geometry in
                let total = CGFloat(max(after.total, 1))
                let used = geometry.size.width * CGFloat(after.used) / total
                let freed = geometry.size.width * CGFloat(max(0, after.strictlyFree - before.strictlyFree)) / total
                HStack(spacing: 2) {
                    Rectangle().fill(.secondary.opacity(0.45)).frame(width: used)
                    // Visible even when a small clean-up is a hair on a big disk.
                    Rectangle().fill(.green).frame(width: isRevealed ? max(3, freed) : 0)
                    Spacer(minLength: 0)
                }
                .background(.quaternary)
                .clipShape(.capsule)
            }
            .frame(height: 14)
            .accessibilityHidden(true)

            HStack(spacing: 4) {
                Text("\(ByteFormat.string(before.strictlyFree)) free before")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Text("\(ByteFormat.string(after.strictlyFree)) free now")
                    .fontWeight(.semibold)
            }
            .font(.callout)
            .monospacedDigit()
        }
        .onAppear {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.5)) { isRevealed = true }
        }
    }
}

/// What went: the three largest, and the rest as one line.
private struct RemovedItems: View {
    let items: [CleanupResult.Item]

    private static let shown = 3

    var body: some View {
        let rest = items.dropFirst(Self.shown)
        if !items.isEmpty {
            RowGroup {
                ForEach(items.prefix(Self.shown)) { item in
                    row(item.title, item.bytes)
                    if item.id != items.prefix(Self.shown).last?.id || !rest.isEmpty {
                        Divider().padding(.leading, 12)
                    }
                }
                if !rest.isEmpty {
                    row("\(rest.count) more", rest.reduce(0) { $0 + $1.bytes })
                        .foregroundStyle(.secondary)
                        .help(rest.map { "\($0.title): \(ByteFormat.string($0.bytes))" }.joined(separator: "\n"))
                }
            }
        }
    }

    private func row(_ title: String, _ bytes: Int64) -> some View {
        HStack {
            Text(title).lineLimit(1)
            Spacer(minLength: 12)
            Text(ByteFormat.string(bytes))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(.rect)
    }
}

/// One group in the review: what it is, what it holds, and its switch.
///
/// The whole row is the control, and the switch is drawn in SwiftUI rather
/// than with `Toggle`, whose AppKit control the snapshot harness cannot draw —
/// which would leave the controls on a destructive screen as the one thing
/// the snapshots could not show.
private struct GroupRow: View {
    let bucket: CleanupProposal.Bucket
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 10) {
                // The same dot as the panel's bar, so a colour means one thing.
                Circle()
                    .fill(isOn ? bucket.group.tint : Color.gray.opacity(0.5))
                    .frame(width: 9, height: 9)
                    .frame(width: 14)
                Text(bucket.group.title)
                    .fontWeight(.medium)
                    // The name stays whole; the caption gives way.
                    .lineLimit(1)
                    .fixedSize()
                Text(bucket.group.caption(for: bucket))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                // An empty Trash has no figure of its own: the switch is
                // there for what this clean-up is about to put in it.
                if bucket.bytes > 0 {
                    Text(ByteFormat.string(bucket.bytes))
                        .monospacedDigit()
                        .foregroundStyle(isOn ? .primary : .tertiary)
                }
                SwitchGlyph(isOn: isOn)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
        .accessibilityLabel("\(bucket.group.title), \(ByteFormat.string(bucket.bytes)), \(isOn ? "on" : "off")")
    }
}

/// One judgement-call item in the review: off until someone turns it on.
///
/// What will be lost is behind the info button, in a popover. It used to
/// unfold under the row when switched on, and with a few items on, the sheet
/// grew until its own buttons were below the edge of the screen.
private struct ItemRow: View {
    let finding: Finding
    let isOn: Bool
    let toggle: () -> Void

    @State private var showsInfo = false

    var body: some View {
        // Two buttons with the info button between them, because a button
        // inside a button does not get its own clicks. Both halves toggle.
        HStack(spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 10) {
                    Image(systemName: finding.target.symbol)
                        .font(.callout)
                        .foregroundStyle(isOn ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .frame(width: 14)
                    Text(finding.target.title)
                        .fontWeight(.medium)
                        .lineLimit(1)
                }
                .padding(.leading, 10)
                .padding(.vertical, 8)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            // The name takes what it needs; the gap on the right gives way.
            .layoutPriority(1)
            .accessibilityHidden(true)

            Button("About \(finding.target.title)", systemImage: "info.circle") { showsInfo.toggle() }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(isOn ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
                .contentShape(.rect)
                .help("What removing this means")
                .popover(isPresented: $showsInfo, arrowEdge: .bottom) {
                    Text(finding.target.consequence)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 300, alignment: .leading)
                        .padding(14)
                }

            Button(action: toggle) {
                HStack(spacing: 10) {
                    Spacer(minLength: 2)
                    Text(ByteFormat.string(finding.total.reclaimable))
                        .monospacedDigit()
                        .foregroundStyle(isOn ? .primary : .secondary)
                        .fixedSize()
                    SwitchGlyph(isOn: isOn, tint: .orange)
                }
                .padding(.trailing, 10)
                .padding(.vertical, 8)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isOn ? [.isSelected] : [])
            .accessibilityLabel("\(finding.target.title), \(ByteFormat.string(finding.total.reclaimable)), \(isOn ? "on" : "off")")
            .accessibilityHint(finding.target.consequence)
        }
    }
}

/// Rows sharing one rounded background, divided by hairlines: a list, not a
/// stack of cards.
private struct RowGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
    }
}

/// A switch, drawn.
struct SwitchGlyph: View {
    let isOn: Bool
    /// `nil` uses the accent colour.
    var tint: Color?

    var body: some View {
        Capsule()
            .fill(isOn ? (tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.tint)) : AnyShapeStyle(.quaternary))
            .frame(width: 38, height: 22)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                    .padding(2)
            }
            .animation(.snappy(duration: 0.18), value: isOn)
    }
}
