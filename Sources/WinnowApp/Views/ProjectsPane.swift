import AppKit
import SwiftUI
import WinnowKit

/// What builds left in the user's projects, each with a tick.
///
/// The idle ones start ticked. Everything here comes back with a command, so
/// unlike the clean-up it is deleted at once; the sheet that asks says so.
struct ProjectsPane: View {
    let state: AppState

    private var model: ProjectsModel { state.projects }

    var body: some View {
        PaneScaffold {
            Card { header }

            switch model.phase {
            case .idle, .looking:
                Card {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(lookingText)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            case .listed(let report):
                results(report)
            }

            places
        }
        .task { model.startIfNeeded() }
    }

    private var lookingText: String {
        if case .looking(let project?) = model.phase { return "Measuring \(project)…" }
        return "Looking for build output…"
    }

    private var header: some View {
        HStack(spacing: 14) {
            IconTile(symbol: Pane.projectsSymbol)
            VStack(alignment: .leading, spacing: 2) {
                Text("Projects")
                    .font(.title2.weight(.semibold))
                Text("Build output you can make again")
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 12)
            Button("Look Again", systemImage: "arrow.clockwise", action: model.look)
                .disabled(model.isLooking || !model.isIdle)
        }
    }

    // MARK: - The list

    @ViewBuilder
    private func results(_ report: ProjectScanner.Report) -> some View {
        if report.builds.isEmpty {
            Card {
                Text(model.folders.all.isEmpty ? "No folder with projects found. Add yours below." : "No build output found.")
                    .foregroundStyle(.secondary)
            }
        } else {
            Card { summary(report) }
            // Split by the fact that decides, which is whether anyone is
            // using it, and not by disk or tool.
            let idle = report.builds.filter { $0.isIdle() }
            BuildList(title: "Not used for two weeks", builds: idle, model: model)
            BuildList(title: "Used recently, or won't come back the same", builds: report.builds.filter { !$0.isIdle() }, model: model)
        }
    }

    private func summary(_ report: ProjectScanner.Report) -> some View {
        let chosen = model.chosenBuilds
        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ByteFormat.string(Self.sum(chosen)))
                    .font(Look.figure(40))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                Text("selected of \(ByteFormat.string(Self.sum(report.builds)))\(disks(report.builds))")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button("Delete…", action: model.askToDelete)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(chosen.isEmpty || !state.isFree)
                .help("Measures these again and asks. Nothing is deleted by this click.")
        }
    }

    /// Which disk the space is on, when that is not the obvious one.
    private func disks(_ builds: [ProjectBuild]) -> String {
        let byDisk = Dictionary(grouping: builds, by: \.disk)
        if byDisk.count == 1, let only = builds.first { return only.isOnHomeDisk ? "" : " on \(only.disk)" }
        let parts = byDisk.map { (name: $0.key, bytes: Self.sum($0.value)) }.sorted { $0.bytes > $1.bytes }
        return ": " + parts.map { "\(ByteFormat.string($0.bytes)) on \($0.name)" }.joined(separator: ", ")
    }

    static func sum(_ builds: [ProjectBuild]) -> Int64 {
        builds.reduce(0) { $0 + $1.total.reclaimable }
    }

    // MARK: - Where it looks

    @ViewBuilder
    private var places: some View {
        CardTitle("Where Winnow looks")
        Card {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(model.folders.all, id: \.self) { folder in
                    place(folder)
                }
                ForEach(model.suggestions, id: \.self) { folder in
                    HStack(spacing: 10) {
                        Image(systemName: "externaldrive")
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        Text("\(folder) has projects too")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        Button("Add") { model.add(folder) }
                            .disabled(model.isLooking || !model.isIdle)
                    }
                }
                if let problem = model.problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 12) {
                    Button("Add Folder…", action: choose)
                        .disabled(model.isLooking || !model.isIdle)
                    Spacer(minLength: 8)
                    if let aside = model.report?.setAside, !aside.isEmpty {
                        // Counted, so leaving something out is never silent.
                        Text("\(aside.count) left out")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .help(aside.map { "\(tilde($0.path)): \($0.reason)" }.joined(separator: "\n"))
                    }
                }
            }
        }
    }

    private func place(_ folder: String) -> some View {
        let isMissing = model.report?.missing.contains(folder) ?? false
        return HStack(spacing: 10) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(tilde(folder))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(isMissing ? .secondary : .primary)
            if isMissing {
                Text("not connected")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if model.folders.added.contains(folder) {
                Button("Stop looking in \(tilde(folder))", systemImage: "minus.circle") { model.forget(folder) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Stop looking here")
                    .disabled(model.isLooking || !model.isIdle)
            }
        }
    }

    private func tilde(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Add"
        panel.message = "Choose the folder your projects are in."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.add(url.path)
    }
}

/// One group of build folders, the small ones folded into a counted row.
private struct BuildList: View {
    let title: String
    let builds: [ProjectBuild]
    let model: ProjectsModel

    @State private var showsSmall = false

    var body: some View {
        if !builds.isEmpty {
            let large = builds.filter { $0.total.reclaimable >= SurveyModel.noiseThreshold }
            let small = builds.filter { $0.total.reclaimable < SurveyModel.noiseThreshold }
            // With nothing large there is nothing to fold the small ones under.
            let shown = showsSmall || large.isEmpty ? builds : large

            HStack {
                CardTitle(title)
                Spacer()
                Text(ByteFormat.string(ProjectsPane.sum(builds)))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 4)
                    .padding(.top, 6)
                    .padding(.bottom, -6)
            }
            Card {
                VStack(spacing: 0) {
                    CardRows(data: shown, id: \.path) { build in
                        BuildRow(build: build, isOn: model.chosen.contains(build.path)) { model.toggle(build) }
                    }
                    if !small.isEmpty, !large.isEmpty {
                        Divider().padding(.top, 10)
                        Button(showsSmall ? "Hide the small ones" : smallTitle(small)) { showsSmall.toggle() }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 28)
                            .padding(.top, 10)
                    }
                }
            }
        }
    }

    /// Says how many of them are ticked: they are part of the figure above.
    private func smallTitle(_ small: [ProjectBuild]) -> String {
        let ticked = small.filter { model.chosen.contains($0.path) }.count
        return "\(small.count) under \(ByteFormat.string(SurveyModel.noiseThreshold))" + (ticked > 0 ? ", \(ticked) selected" : "")
    }
}

private struct BuildRow: View {
    let build: ProjectBuild
    let isOn: Bool
    let toggle: () -> Void

    private var detail: String {
        var parts = [build.kind.title]
        if let program = build.usedBy {
            parts.append("in use by \(program)")
        } else if let used = build.lastUsed {
            parts.append(used.formatted(.relative(presentation: .named)))
        }
        if !build.kept.isEmpty {
            parts.append("keeps \(build.kept.count) release file\(build.kept.count == 1 ? "" : "s")")
        }
        if build.caveat != nil { parts.append("no lockfile") }
        return parts.joined(separator: " · ")
    }

    private var help: String {
        var lines = [(build.path as NSString).abbreviatingWithTildeInPath, "Comes back with: \(build.kind.restore)"]
        if let program = build.usedBy { lines.append("Quit \(program) first, then look again.") }
        if let caveat = build.caveat { lines.append(caveat + ".") }
        if !build.kept.isEmpty {
            lines.append("Stays: " + build.kept.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: toggle) {
                HStack(spacing: 10) {
                    Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(build.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 8)
                    Text(ByteFormat.string(build.total.reclaimable))
                        .monospacedDigit()
                        .foregroundStyle(isOn ? .primary : .secondary)
                        .fixedSize()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .disabled(build.usedBy != nil)
            .accessibilityAddTraits(isOn ? [.isSelected] : [])
            .accessibilityLabel("\(build.name), \(detail), \(ByteFormat.string(build.total.reclaimable))")

            Button("Show in Finder", systemImage: "arrow.up.forward.app") {
                NSWorkspace.shared.selectFile(build.path, inFileViewerRootedAtPath: "")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Show in Finder")
        }
        .help(help)
    }
}

// MARK: - The question

/// Asks before deleting, shows it happen, and says what came back.
struct ProjectsSheet: View {
    let projects: ProjectsModel

    private static let listed = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch projects.removal {
            case .checking(let project, let done, let total):
                WorkingView(
                    symbol: "magnifyingglass",
                    title: "Measuring…",
                    detail: project,
                    fraction: total > 0 ? Double(done) / Double(total) : 0
                )
            case .confirming(let planned, let skipped):
                confirm(planned, skipped: skipped)
            case .running(let project, let done, let total):
                WorkingView(
                    symbol: "trash",
                    title: "Deleting…",
                    detail: project,
                    fraction: total > 0 ? Double(done) / Double(total) : 0
                )
            case .finished(let outcome):
                finished(outcome)
            case nil:
                EmptyView()
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func confirm(_ planned: [ProjectsModel.Planned], skipped: [String]) -> some View {
        let builds = planned.map(\.build).sorted { $0.total.reclaimable > $1.total.reclaimable }
        let bytes = planned.reduce(Int64(0)) { $0 + $1.plan.totalMeasured }
        let kept = builds.reduce(0) { $0 + $1.kept.count }
        let rest = builds.dropFirst(Self.listed)

        return Group {
            VStack(alignment: .leading, spacing: 4) {
                Text("Delete build output from \(planned.count == 1 ? builds[0].name : "\(planned.count) places")?")
                    .font(.title2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(ByteFormat.string(bytes)), deleted at once. It does not go to the Trash and can't be put back; building or installing again makes it new.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            RowGroup {
                ForEach(builds.prefix(Self.listed)) { build in
                    row(build.name, detail: build.kind.title, bytes: build.total.reclaimable)
                        .help(build.path)
                    if build.id != builds.prefix(Self.listed).last?.id || !rest.isEmpty {
                        Divider().padding(.leading, 12)
                    }
                }
                if !rest.isEmpty {
                    row("\(rest.count) more", detail: "", bytes: ProjectsPane.sum(Array(rest)))
                        .foregroundStyle(.secondary)
                        .help(rest.map { "\($0.path): \(ByteFormat.string($0.total.reclaimable))" }.joined(separator: "\n"))
                }
            }

            if kept > 0 {
                Label("\(kept) release file\(kept == 1 ? "" : "s") in there stay\(kept == 1 ? "s" : "")", systemImage: "shippingbox")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .help("Archives, .ipa, .aab, debug symbols and mapping files: what a shipped version's crash reports need.\n\n"
                        + builds.flatMap(\.kept).joined(separator: "\n"))
            }
            notes(skipped)

            HStack(spacing: 8) {
                Spacer()
                // As everywhere, Return does not carry out a removal.
                Button("Cancel", action: projects.dismiss)
                    .keyboardShortcut(.cancelAction)
                Button("Delete", role: .destructive, action: projects.delete)
            }
        }
    }

    private func finished(_ outcome: ProjectsModel.Outcome) -> some View {
        Group {
            if outcome.removedCount == 0 {
                Text("Nothing was deleted")
                    .font(.title2.weight(.semibold))
            } else if outcome.disks.count == 1, let disk = outcome.disks.first, let freed = disk.freed, freed > 0 {
                // What the volume says, not what was planned.
                DoneFigure(figure: ByteFormat.string(freed), caption: "freed on \(disk.name)")
            } else {
                DoneFigure(figure: ByteFormat.string(outcome.removedBytes), caption: "deleted")
                ForEach(outcome.disks) { disk in
                    Text(disk.freed.map { $0 > 0 ? "\(ByteFormat.string($0)) freed on \(disk.name)" : "\(disk.name) has not released the space yet. It can take a moment." }
                        ?? "\(disk.name) could not say how much is free")
                        .foregroundStyle(.secondary)
                }
            }
            notes(outcome.notes)
            HStack {
                Spacer()
                Button("Done", action: projects.dismiss)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    @ViewBuilder
    private func notes(_ notes: [String]) -> some View {
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(notes.prefix(5).enumerated()), id: \.offset) { _, note in
                    Text(note)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                if notes.count > 5 {
                    Text("and \(notes.count - 5) more")
                        .help(notes.dropFirst(5).joined(separator: "\n"))
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private func row(_ title: String, detail: String, bytes: Int64) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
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
