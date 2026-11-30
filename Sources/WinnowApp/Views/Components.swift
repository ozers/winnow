import AppKit
import SwiftUI
import WinnowKit

/// A copyable shell command.
struct CommandRow: View {
    let command: String
    @State private var didCopy = false

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: copy) {
                Label(didCopy ? "Copied" : "Copy", systemImage: didCopy ? "checkmark" : "doc.on.doc")
            }
            .controlSize(.small)
            .accessibilityLabel(didCopy ? "Copied" : "Copy command")
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        didCopy = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            didCopy = false
        }
    }
}

/// One of the paths a target occupies, with a way to see it in Finder.
struct LocationRow: View {
    let path: String
    let bytes: Int64

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
            Text((path as NSString).abbreviatingWithTildeInPath)
                .font(.system(.callout, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 8)
            Text(ByteFormat.string(bytes))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Button(action: reveal) {
                Label("Show in Finder", systemImage: "arrow.up.forward.app")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
        }
    }

    private func reveal() {
        NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
    }
}

/// A label over its value, for text too long to sit beside its label.
struct DetailField: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            // The catalog writes these as sentence fragments for the CLI,
            // where they follow a label on the same line. Here each one
            // stands alone, so it starts like a sentence.
            Text(value.prefix(1).uppercased() + value.dropFirst())
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }
}

/// A row in the popover that behaves like a menu item: full width, highlights
/// under the pointer, optional shortcut hint at the trailing edge.
struct MenuRow: View {
    let title: String
    var shortcut: String?
    var isDisabled = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if let shortcut {
                    Text(shortcut)
                        .foregroundStyle(isHovered && !isDisabled ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.tertiary))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .foregroundStyle(isHovered && !isDisabled ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(
                isHovered && !isDisabled ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear),
                in: .rect(cornerRadius: 5)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovered = $0 }
    }
}

extension Finding {
    /// Explains a gap between the three size figures, when there is one worth
    /// a sentence. Silent otherwise, so the common case stays uncluttered.
    var discrepancyNote: String? {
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
