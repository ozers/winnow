import AppKit
import SwiftUI
import WinnowKit

/// One measured item: size, what it is, and — expanded — the whole story.
///
/// The expanded half is the point of the app. Competing cleaners show a size
/// and a risk colour, which leaves the user to decide blind, so they decide
/// nothing. Here every row can answer: who made this, what breaks, and what
/// brings it back.
struct FindingRowView: View {
    let finding: Finding
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                summary
            }
            .buttonStyle(.plain)

            if isExpanded {
                detail
                    .padding(.top, 8)
                    .padding(.leading, 2)
            }
        }
        .padding(.vertical, 6)
    }

    private var summary: some View {
        HStack(spacing: 8) {
            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .frame(width: 10)

            // Advice-only rows have nothing for Winnow to measure — the tool
            // that owns the space is the only thing that can report it — so
            // they get a dash rather than a confident "Zero KB".
            Text(finding.isAdviceOnly ? "—" : ByteFormat.string(finding.total.reclaimable))
                .font(.system(.body, design: .default).weight(.medium))
                .monospacedDigit()
                .foregroundStyle(finding.isAdviceOnly ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                .frame(width: 72, alignment: .trailing)

            Text(finding.target.title)
                .lineLimit(1)

            if let mark = finding.target.refill.mark {
                Text(mark)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            TierBadge(tier: finding.target.tier)
        }
        .contentShape(.rect)
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 8) {
            labelled("From", finding.target.producer)
            labelled("If you delete it", finding.target.consequence)
            labelled("Getting it back", finding.target.regeneration.advice)
            labelled("Coming back on its own", finding.target.refill.detail)

            if let discrepancy {
                Label(discrepancy, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let command = finding.target.cleanupCommand ?? finding.target.regeneration.commandText {
                CommandRow(command: command)
            }

            if !finding.located.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(finding.located, id: \.path) { entry in
                        PathRow(path: entry.path, bytes: entry.total.reclaimable)
                    }
                }
            }
        }
        .font(.caption)
        .padding(.leading, 22)
    }

    private func labelled(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title.uppercased())
                .font(.system(size: 9).weight(.semibold))
                .foregroundStyle(.tertiary)
            Text(body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Explains a gap between the three size figures, when there is one worth a
    /// sentence. Silent otherwise, so the common case stays uncluttered.
    private var discrepancy: String? {
        let total = finding.total
        let shared = total.allocated - total.reclaimable
        if shared > 100_000_000 {
            return "\(ByteFormat.string(shared)) of this is shared with clones or snapshots and will not free up."
        }
        let sparse = total.logical - total.allocated
        if sparse > 1_000_000_000 {
            return "\(ByteFormat.string(sparse)) is claimed but never written — a sparse file."
        }
        if total.unverifiedBytes > 0 {
            return "Part of this could not be checked for clones, so the figure is a floor."
        }
        return nil
    }
}

/// A copyable shell command.
private struct CommandRow: View {
    let command: String
    @State private var didCopy = false

    var body: some View {
        HStack(spacing: 6) {
            Text(command)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 4))

            Button(action: copy) {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                    .font(.caption2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(didCopy ? .green : .secondary)
            .help("Copy to the clipboard")
            .accessibilityLabel(didCopy ? "Copied" : "Copy command")
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        withAnimation { didCopy = true }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation { didCopy = false }
        }
    }
}

/// One of the paths a target occupies, revealable in Finder.
private struct PathRow: View {
    let path: String
    let bytes: Int64

    var body: some View {
        Button(action: reveal) {
            HStack(spacing: 4) {
                Image(systemName: "folder")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                Text(abbreviated)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(ByteFormat.string(bytes))
                    .monospacedDigit()
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(.tertiary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Reveal in Finder")
    }

    private var abbreviated: String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    private func reveal() {
        NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
    }
}
