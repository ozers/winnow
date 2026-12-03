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
                    Text("Winnow walks your home folder, takes out everything it already lists, and shows the folders over \(ByteFormat.string(FolderMapper.defaultThreshold)) that are left. They're shown so you can see where the space went. Winnow doesn't know what they are, so it never offers to delete them.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .needsAccess:
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Needs Full Disk Access", systemImage: "lock")
                            .font(.headline)
                        Text("Without it, macOS would ask about Desktop, Documents, Downloads and every app's container, one at a time. With it, Winnow can read the whole home folder. It still only reads.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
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
                Text("Of \(ByteFormat.string(map.total)) in your home folder, Winnow already lists \(ByteFormat.string(map.explained)) elsewhere. Walked in \(Int(map.duration.rounded())) s.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                        Label("macOS kept Winnow out of \(map.unreadable.count) folder\(map.unreadable.count == 1 ? "" : "s"). Their size is unknown and in no figure here.", systemImage: "lock")
                    }
                    ForEach(map.skipped, id: \.path) { skipped in
                        Label("Not walked: \((skipped.path as NSString).abbreviatingWithTildeInPath), \(skipped.reason).", systemImage: "icloud")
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
