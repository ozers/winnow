import AppKit
import SwiftUI
import WinnowKit

/// The big folders Winnow can't explain: shown, never offered for removal.
struct MapPane: View {
    let state: AppState

    private var model: MapModel { state.map }

    var body: some View {
        PaneScaffold {
            Card {
                header
            }

            switch model.phase {
            case .idle:
                Card {
                    // Short on purpose: the button says what happens, and
                    // the one thing to know is that nothing here is deleted.
                    Label("Lists folders over \(ByteFormat.string(FolderMapper.defaultThreshold)). Only reads; never offers to delete them.", systemImage: "eye")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .needsAccess:
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Needs Full Disk Access", systemImage: "lock")
                            .font(.headline)
                        // Why one grant instead of a prompt per folder is the
                        // tooltip's to say.
                        Text("To read your whole home folder. Winnow only reads.")
                            .foregroundStyle(.secondary)
                            .help("Without it, macOS would ask about Desktop, Documents, Downloads and every app's container, one at a time.")
                        Button("Grant Access…", action: state.requestFullDiskAccess)
                    }
                }
            case .mapping(let folders):
                Card {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(folders == 0 ? "Working out what Winnow already lists…" : "Walked \(folders.formatted()) folders…")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            case .done(let map):
                results(map)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            IconTile(symbol: "square.grid.3x3.topleft.filled", tint: .indigo)
            VStack(alignment: .leading, spacing: 2) {
                Text("Large Folders")
                    .font(.title2.weight(.semibold))
                Text("What's big in your home folder that Winnow can't explain.")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button(buttonTitle, systemImage: "magnifyingglass", action: model.start)
                .disabled(model.isMapping)
        }
    }

    private var buttonTitle: String {
        if case .done = model.phase { return "Map Again" }
        return "Map Home Folder"
    }

    @ViewBuilder
    private func results(_ map: FolderMap) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(ByteFormat.string(map.listed))
                        .font(.system(.title, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                    Text("in \(map.entries.count) folder\(map.entries.count == 1 ? "" : "s") Winnow can't explain")
                        .foregroundStyle(.secondary)
                }
                ShareBar(fraction: map.total > 0 ? Double(map.listed) / Double(map.total) : 0, tint: .indigo)
                Text("\(ByteFormat.string(map.explained)) of \(ByteFormat.string(map.total)) is already listed elsewhere · \(Int(map.duration.rounded())) s")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Your home folder holds \(ByteFormat.string(map.total)). Winnow already lists \(ByteFormat.string(map.explained)) of it as caches, leftovers or backups; the folders below are the rest.")
            }
        }

        if map.entries.isEmpty {
            Card {
                Text("Nothing over \(ByteFormat.string(map.threshold)) that Winnow can't explain.")
                    .foregroundStyle(.secondary)
            }
        } else {
            CardTitle("Over \(ByteFormat.string(map.threshold))")
            Card {
                CardRows(data: map.entries, id: \.id) { entry in
                    MapRow(entry: entry, largest: map.entries.first?.bytes ?? 1)
                }
            }
        }

        if !map.unreadable.isEmpty || !map.skipped.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    if !map.unreadable.isEmpty {
                        Label("\(map.unreadable.count) folder\(map.unreadable.count == 1 ? "" : "s") locked: size unknown, not counted", systemImage: "lock")
                            .help(map.unreadable.map { ($0 as NSString).abbreviatingWithTildeInPath }.joined(separator: "\n"))
                    }
                    ForEach(map.skipped, id: \.path) { skipped in
                        Label("Skipped \((skipped.path as NSString).abbreviatingWithTildeInPath)", systemImage: "icloud")
                            .help("Not walked: \(skipped.reason).")
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
    }
}

private struct MapRow: View {
    let entry: FolderMap.Entry
    let largest: Int64

    private var name: String {
        let last = (entry.path as NSString).lastPathComponent
        guard entry.kind == .rest else { return last }
        return entry.path == NSHomeDirectory() ? "Rest of your home folder" : "Rest of \(last)"
    }

    private var detail: String {
        // The rest of a folder is named after it, so the line under it says
        // where it is: "Rest of extensions" alone could be any of three.
        if entry.kind == .rest {
            return "Elsewhere in " + (entry.path as NSString).abbreviatingWithTildeInPath
        }
        return entry.hint ?? ((entry.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
    }

    private var symbol: String {
        switch entry.kind {
        case .folder: return "folder"
        case .package: return "shippingbox"
        case .rest: return "ellipsis.rectangle"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .help((entry.path as NSString).abbreviatingWithTildeInPath)
                Spacer(minLength: 8)
                Text(ByteFormat.string(entry.bytes))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Button(action: reveal) {
                    Label("Show in Finder", systemImage: "arrow.up.forward.app")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Show in Finder")
            }
            ShareBar(fraction: Double(entry.bytes) / Double(max(largest, 1)), tint: .indigo.opacity(0.7))
                .padding(.leading, 28)
        }
    }

    private func reveal() {
        NSWorkspace.shared.selectFile(entry.path, inFileViewerRootedAtPath: "")
    }
}
