import AppKit
import SwiftUI
import WinnowKit

/// Renders the app's screens to PNGs, offscreen.
///
/// A menu bar popover cannot be opened programmatically, and a status item is
/// not something a background automation tool can click, so the only way to
/// look at this app is to be sitting at the Mac. That makes "it compiles" the
/// last word on a destructive screen's layout, which is not good enough. This
/// renders the same views with real measured data and writes them to disk,
/// where anyone — including an agent with no access to the screen — can look.
///
/// The popover and the clean-up sheet are plain SwiftUI and go through
/// `ImageRenderer`. The window is a sidebar, a list and grouped forms, all
/// AppKit-backed, which `ImageRenderer` draws as placeholders; so the real
/// window is built, laid out without being shown, and asked to draw itself.
///
/// Triggered by `WINNOW_SNAPSHOT_DIR`, checked before the scene is built.
/// With `WINNOW_SNAPSHOT_DEMO` set as well, every figure and item is invented
/// (see ``demoFindings()``): that is the mode for the README's pictures,
/// which must not show what is on the Mac that drew them.
@MainActor
enum AppSnapshots {

    /// Whether panes start with "More…" open. False in the running app; the
    /// harness flips it to draw the expanded layouts.
    static var expandsMore = false

    /// Whether views are told their window is active whatever it really is.
    /// The harness cannot activate the app (macOS no longer lets a process
    /// take focus unasked), and inactive controls read as disabled.
    static var drawsActive = false

    static func write(to directory: String) {
        drawsActive = true
        let base = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        // Real findings, so the snapshot shows the titles and sizes a user
        // would actually see rather than invented ones; in demo mode, the
        // opposite on purpose.
        let demo = ProcessInfo.processInfo.environment["WINNOW_SNAPSHOT_DEMO"] != nil
        let findings = demo ? demoFindings() : TargetSurvey().run(targets: Catalog.onThisMac())
        let readings = demo ? [] : RefillReading.all(in: findings, ledger: RefillLedger.load())

        // Reads only, as everything here does. `WINNOW_SNAPSHOT_PROJECTS`
        // names a folder to look in instead of the usual ones.
        let projectFolder = ProcessInfo.processInfo.environment["WINNOW_SNAPSHOT_PROJECTS"]
        let builds = demo ? demoProjects() : ProjectScanner().scan(projectFolder.map { [$0] } ?? ProjectFolders().all)

        func state(cleanup: CleanupModel = CleanupModel()) -> AppState {
            let monitor = SpaceMonitor()
            if demo, let space = demoSpace() {
                monitor.show(space)
            } else {
                monitor.refresh()
            }
            return AppState(
                monitor: monitor,
                survey: SurveyModel(findings: findings, refillReadings: readings, finishedAt: .now),
                cleanup: cleanup,
                projects: ProjectsModel(report: builds, folders: demo ? demoFolders() : ProjectFolders(), suggestions: demo ? [] : ["/Volumes/Work/repos"])
            )
        }

        // The popover.
        // In a real window, captured from the window server, because its
        // button is the system's and `ImageRenderer` would not draw it.
        for scheme in [ColorScheme.light, .dark] {
            renderPanel(PopoverView(state: state()), named: "popover-\(name(scheme))", scheme: scheme, in: base)
        }

        // The one part of a run that can be exercised without removing
        // anything. It once crashed on its first reading, in the middle of a
        // real clean-up, while every picture here looked right.
        let watched = CleanupModel()
        let watch = Task { await watched.watchSpace(expecting: 1_000_000_000) }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        watch.cancel()
        FileHandle.standardError.write(Data("space watch: \(watched.freeing == nil ? "NO READING" : "ok")\n".utf8))

        // The projects' deletion, for real, on a project made here for it:
        // asked, confirmed and carried out by the model the app uses.
        FileHandle.standardError.write(Data("project removal: \(exerciseProjectRemoval())\n".utf8))

        // The clean-up sheet's states.
        let proposal = CleanupProposal(findings: findings)
        let defaults = CleanupProposal.defaultGroups
        var namedFor: [String: Set<String>] = [:]
        var phases: [(String, CleanupModel.Phase, Set<CleanupProposal.Group>)] = [
            ("cleanup-review", .reviewing(proposal, proposal.plans(enabling: defaults)), defaults),
            ("cleanup-review-trash-off", .reviewing(proposal, proposal.plans(enabling: [.caches])), [.caches]),
            ("cleanup-running", .running("Cleaning up…"), defaults),
            ("cleanup-nothing", .nothingToDo, defaults),
            ("cleanup-failed", .failed("The plan changed between being shown and being run."), defaults),
        ]
        // The single-item question, on the item whose consequence is longest
        // to read: that is the one the layout has to survive.
        let judgementCalls = findings.filter { !$0.isAdviceOnly && $0.total.reclaimable > 0 && $0.target.tier == .userDecision }
        if let wordiest = judgementCalls.max(by: { $0.target.consequence.count < $1.target.consequence.count }) {
            phases.append(("cleanup-confirm-item", .confirming(wordiest), defaults))
        }

        // The review with the largest judgement call switched on. It has to be
        // exactly as tall as with it off: the buttons must not move.
        if let biggest = proposal.optional.first(where: { $0.total.reclaimable >= SurveyModel.noiseThreshold }) {
            let key = biggest.target.key
            phases.append(("cleanup-review-item-on", .reviewing(proposal, proposal.plans(enabling: defaults, including: [key])), defaults))
            namedFor["cleanup-review-item-on"] = [key]
        }

        // The one invented figure in this harness. A process without Full Disk
        // Access cannot read the Trash, so the real survey never produces the
        // Trash row; this puts 8 GB in it to see that layout, and the file
        // name says so.
        var withTrash = findings
        if let index = withTrash.firstIndex(where: { $0.target.key == Catalog.trashKey }) {
            var invented = ByteTotal()
            invented.reclaimable = 8_000_000_000
            let path = withTrash[index].located.first?.path ?? NSHomeDirectory() + "/.Trash"
            withTrash[index].located = [(path, invented)]
            withTrash[index].gaps = []
            let synthetic = CleanupProposal(findings: withTrash)
            phases.append(("cleanup-review-SYNTHETIC-trash", .reviewing(synthetic, synthetic.plans(enabling: defaults)), defaults))

            // Likewise for the judgement calls, when this Mac has none big
            // enough to list: real catalog entries, invented sizes.
            var withItems = withTrash
            for (key, bytes) in [("android.avd", Int64(13_650_000_000)), ("simulator.devices", Int64(2_400_000_000))] {
                guard let index = withItems.firstIndex(where: { $0.target.key == key }) else { continue }
                var size = ByteTotal()
                size.reclaimable = bytes
                withItems[index].located = [(NSHomeDirectory() + "/snapshot-only/\(key)", size)]
                withItems[index].gaps = []
            }
            let items = CleanupProposal(findings: withItems)
            phases.append(("cleanup-review-SYNTHETIC-items-off", .reviewing(items, items.plans(enabling: defaults)), defaults))
            phases.append(("cleanup-review-SYNTHETIC-items-on", .reviewing(items, items.plans(enabling: defaults, including: ["android.avd"])), defaults))
            namedFor["cleanup-review-SYNTHETIC-items-on"] = ["android.avd"]
        }

        // A dry run produces a real report shape with nothing removed, which is
        // the honest way to see this layout without deleting to see it.
        let plan = proposal.plans(enabling: [.caches]).toTrash
        if let report = try? DeletionEngine(catalog: Catalog.onThisMac()).execute(plan: plan, approving: plan.digest, dryRun: true) {
            phases.append(("cleanup-finished-dryrun", .finished(CleanupResult(trashed: report, emptied: nil)), defaults))

            // The result as it looks after a real run, all of it invented: this
            // Mac may hold too little for the list to show its shape.
            var titles: [String: String] = [:]
            var moved = report
            if let template = report.outcomes.first {
                let invented: [(String, Int64)] = [
                    ("Old Cursor extension versions", 7_160_000_000),
                    ("Device install deltas", 3_070_000_000),
                    ("npx packages", 2_100_000_000),
                    ("Dart package cache", 1_450_000_000),
                    ("Browser caches", 987_900_000),
                ]
                moved.outcomes = invented.map { title, bytes in
                    var outcome = template
                    outcome.targetKey = title
                    outcome.measured = ByteTotal()
                    outcome.measured.reclaimable = bytes
                    outcome.result = .removed(mode: .trash, trashedAt: nil)
                    titles[title] = title
                    return outcome
                }
            }
            phases.append(("cleanup-finished-SYNTHETIC-trashed", .finished(CleanupResult(trashed: moved, emptied: nil, titles: titles)), defaults))
            if var before = moved.spaceBefore, var trash = moved.outcomes.first {
                trash.targetKey = Catalog.trashKey
                trash.measured = ByteTotal()
                before.strictlyFree = 8_350_000_000
                var after = before
                after.strictlyFree += 18_900_000_000
                moved.spaceBefore = before
                var emptied = moved
                emptied.outcomes = [trash]
                emptied.spaceAfter = after
                phases.append(("cleanup-finished-SYNTHETIC-freed", .finished(CleanupResult(trashed: moved, emptied: emptied, titles: titles)), defaults))
            }
        }
        phases.append(("cleanup-measuring", .preparing, defaults))
        phases.append(("cleanup-running-trash-only", .running("Moving to the Trash…"), defaults))
        for (name, phase, enabled) in phases {
            render(
                CleanupSheet(cleanup: CleanupModel(
                    phase: phase,
                    enabled: enabled,
                    named: namedFor[name] ?? [],
                    measuring: .init(title: "Old Cursor extension versions", done: 41, total: 64),
                    freeing: name == "cleanup-running" ? .init(freed: 12_300_000_000, expected: 19_000_000_000) : nil
                )),
                width: 460,
                named: name,
                scheme: .light,
                in: base
            )
        }

        // The projects' question and what follows it. Nothing is carried out:
        // the plans are built to be drawn.
        let planned = builds.builds.filter { $0.isIdle() }.map { ProjectsModel.Planned(build: $0, plan: ProjectScanner.plan(for: [$0])) }
        var questions: [(String, ProjectsModel.Removal)] = [
            ("projects-running", .running(project: "storefront", done: 3, total: 8)),
            ("projects-finished-SYNTHETIC", .finished(.init(
                disks: [.init(name: "Work", freed: 18_900_000_000)], removedCount: 8, removedBytes: 19_100_000_000, keptReleases: 2,
                notes: ["storefront: left alone, in use or changed since the question"]
            ))),
        ]
        if !planned.isEmpty {
            questions.append(("projects-confirm", .confirming(planned, skipped: [])))
        }
        for (name, removal) in questions {
            render(ProjectsSheet(projects: ProjectsModel(removal: removal)), width: 460, named: name, scheme: .light, in: base)
        }

        // The window: the overview, then the largest item and an advice-only
        // one, since those two detail layouts differ.
        var panes: [(String, Pane)] = [("window-overview", .overview), ("window-projects", .projects)]
        let survey = state().survey
        if let largest = survey.lasting.first {
            panes.append(("window-item", .finding(largest.target.key)))
        }
        if let advice = survey.advisory.first {
            panes.append(("window-advice", .finding(advice.target.key)))
        }
        if let leftover = survey.leftovers.first {
            panes.append(("window-leftover", .finding(leftover.target.key)))
        }
        for (name, pane) in panes {
            for scheme in [ColorScheme.light, .dark] {
                renderWindow(state(), showing: pane, named: "\(name)-\(self.name(scheme))", scheme: scheme, in: base)
            }
        }
        // The sizes that break layouts: as small as the window goes, with the
        // sidebar dragged as wide as it goes, and much wider than designed for.
        for (name, pane) in panes.prefix(3) {
            renderWindow(state(), showing: pane, named: "\(name)-narrow", scheme: .dark, size: NSSize(width: 100, height: 100), in: base)
            renderWindow(state(), showing: pane, named: "\(name)-narrow-wide-sidebar", scheme: .dark, size: NSSize(width: 100, height: 100), sidebarWidth: 600, in: base)
            renderWindow(state(), showing: pane, named: "\(name)-wide", scheme: .dark, size: NSSize(width: 1500, height: 900), in: base)
        }

        // All of the projects page at once, down to where it looks.
        renderWindow(state(), showing: .projects, named: "window-projects-tall", scheme: .light, size: NSSize(width: 900, height: 2400), in: base)

        // The same panes with "More…" open.
        expandsMore = true
        for (name, pane) in panes {
            renderWindow(state(), showing: pane, named: "\(name)-more", scheme: .light, in: base)
        }
        expandsMore = false

        FileHandle.standardError.write(Data("snapshots written to \(base.path)\n".utf8))
    }

    // MARK: - Demo data

    /// Catalog entries every developer's Mac has, at sizes made up for the
    /// picture. Nothing is read from disk: the paths are the catalog's own,
    /// unexpanded beyond `~`.
    private static func demoFindings() -> [Finding] {
        let sizes: [(String, Int64)] = [
            ("xcode.derived-data", 18_400_000_000),
            ("xcode.device-support", 7_900_000_000),
            ("simulator.devices", 6_200_000_000),
            ("npm.cache", 3_600_000_000),
            ("gradle.caches", 2_900_000_000),
            ("trash", 2_300_000_000),
            ("homebrew.cache", 1_700_000_000),
            ("swiftpm.cache", 1_200_000_000),
            ("pip.cache", 840_000_000),
            ("browser.caches", 610_000_000),
        ]
        return sizes.compactMap { key, bytes -> Finding? in
            guard let target = Catalog.target(forKey: key), let path = target.paths.first else { return nil }
            // Measured with no paths, so nothing on this Mac is opened; the
            // real target goes back in afterwards.
            var empty = target
            empty.paths = []
            var finding = TargetSurvey().measure(empty, among: [])
            finding.target = target
            var size = ByteTotal()
            size.reclaimable = bytes
            size.allocated = bytes
            size.logical = bytes
            finding.located = [(ProtectedPaths.expand(path), size)]
            finding.gaps = []
            return finding
        }
        .sorted { $0.total.reclaimable > $1.total.reclaimable }
    }

    /// No folders at all: the names of the real ones are nobody's business.
    private static func demoFolders() -> ProjectFolders {
        let nowhere = NSTemporaryDirectory() + "winnow-demo-\(UUID().uuidString)"
        return ProjectFolders(url: URL(fileURLWithPath: nowhere + "/projects.json"), home: nowhere)
    }

    private static func demoProjects() -> ProjectScanner.Report {
        let samples: [(String, String, Int64, Double, [String])] = [
            ("storefront/build", "flutter.build", 6_400_000_000, 34, ["build/ios/ipa/Storefront.ipa", "build/ios/archive/Runner.xcarchive"]),
            ("weather/build", "flutter.build", 4_100_000_000, 61, []),
            ("raytracer/target", "rust.target", 3_300_000_000, 120, []),
            ("notes/.build", "swift.build", 1_900_000_000, 45, []),
            ("blog/node_modules", "node.modules", 920_000_000, 210, []),
            ("dashboard/node_modules", "node.modules", 1_200_000_000, 2, []),
            ("dashboard/.next", "web.build", 640_000_000, 2, []),
        ]
        return ProjectScanner.Report(builds: samples.compactMap { path, kind, bytes, days, kept in
            guard let kind = BuildKind.all.first(where: { $0.id == kind }) else { return nil }
            var size = ByteTotal()
            size.reclaimable = bytes
            let root = NSHomeDirectory() + "/Developer/"
            return ProjectBuild(
                path: root + path, kind: kind, parts: [(root + path, size)], kept: kept.map { root + "storefront/" + $0 },
                lastUsed: Date().addingTimeInterval(-days * 86_400), disk: "Macintosh HD", isOnHomeDisk: true
            )
        })
    }

    /// A 500 GB disk with room to spare. The volume is asked only so the
    /// value can be built; every figure in it is then replaced.
    private static func demoSpace() -> VolumeSpace? {
        guard var space = try? VolumeSpace.of(path: "/") else { return nil }
        space.volumeName = "Macintosh HD"
        space.total = 494_380_000_000
        space.strictlyFree = 61_200_000_000
        space.availableForImportantUsage = 64_900_000_000
        return space
    }

    /// Makes a small project in a temporary folder, has the model delete its
    /// build folder, and checks what is left.
    private static func exerciseProjectRemoval() -> String {
        let files = FileManager.default
        let made = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("winnow-snapshot-\(UUID().uuidString)")
        defer { try? files.removeItem(at: made) }
        let build = made.appendingPathComponent("app/build")
        do {
            try files.createDirectory(at: build.appendingPathComponent("ios/ipa"), withIntermediateDirectories: true)
            try files.createDirectory(at: build.appendingPathComponent("cache"), withIntermediateDirectories: true)
            try Data("name: app".utf8).write(to: made.appendingPathComponent("app/pubspec.yaml"))
            try Data(repeating: 1, count: 100_000).write(to: build.appendingPathComponent("cache/out.o"))
            try Data(repeating: 1, count: 100_000).write(to: build.appendingPathComponent("ios/ipa/app.ipa"))
        } catch { return "could not be set up" }

        func wait(until done: () -> Bool) {
            for _ in 0..<200 where !done() { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        }
        let report = ProjectScanner().scan([made.path])
        guard let found = report.builds.first else { return "NOT FOUND" }
        let model = ProjectsModel(report: report)
        // Just made, so it is not idle and has to be ticked by hand.
        guard model.chosen.isEmpty else { return "TICKED A NEW BUILD" }
        model.toggle(found)
        model.askToDelete()
        wait { if case .confirming = model.removal { return true } else { return false } }
        guard files.fileExists(atPath: build.path + "/cache/out.o") else { return "DELETED BEFORE THE ANSWER" }
        model.delete()
        wait { if case .finished = model.removal { return true } else { return false } }
        guard case .finished(let outcome) = model.removal, outcome.removedCount == 1 else { return "DID NOT FINISH" }
        guard !files.fileExists(atPath: build.path + "/cache") else { return "LEFT THE BUILD" }
        guard files.fileExists(atPath: build.path + "/ios/ipa/app.ipa") else { return "LOST THE RELEASE" }
        return "ok"
    }

    private static func name(_ scheme: ColorScheme) -> String {
        scheme == .dark ? "dark" : "light"
    }

    // MARK: - SwiftUI-only views

    private static func render(_ content: some View, width: CGFloat, named name: String, scheme: ColorScheme, in base: URL) {
        // Pinned rather than `windowBackgroundColor`, so each image's
        // background matches the scheme drawn on it whatever appearance the
        // process happens to be running under.
        let background = scheme == .dark
            ? Color(red: 0.16, green: 0.16, blue: 0.17)
            : Color(red: 0.93, green: 0.93, blue: 0.93)
        let view = content
            .frame(width: width)
            .background(background)
            .environment(\.colorScheme, scheme)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:])
        else { return }
        try? png.write(to: base.appendingPathComponent("\(name).png"))
    }

    // MARK: - The panel, over something

    static let wallpaper = ProcessInfo.processInfo.environment["WINNOW_SNAPSHOT_DESKTOP"].flatMap(NSImage.init(contentsOfFile:))

    /// The wallpaper to draw glass over: `WINNOW_SNAPSHOT_DESKTOP` names a
    /// picture, and without one it is a plain grey.
    @ViewBuilder
    private static func desktop(_ scheme: ColorScheme) -> some View {
        if let wallpaper {
            Color.clear.overlay { Image(nsImage: wallpaper).resizable().scaledToFill() }.clipped()
        } else {
            scheme == .dark ? Color(white: 0.05) : Color(white: 0.82)
        }
    }

    /// Hosts a view in a borderless window over the desktop's picture. It takes the place of the menu bar window, which a script cannot open; the system's own panel
    /// chrome is not part of the picture.
    private static func renderPanel(_ content: some View, named name: String, scheme: ColorScheme, in base: URL) {
        _ = NSApplication.shared
        let backdrop = desktop(scheme)
        let host = NSHostingController(rootView:
            ZStack {
                backdrop
                // The menu bar window clips its content to a rounded panel;
                // this stands in for that shape.
                content
                    .environment(\.controlActiveState, .key)
                    .modifier(PanelGlass())
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
                    .padding(28)
            }
            .fixedSize()
            .environment(\.colorScheme, scheme)
        )
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        for _ in 0..<12 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            window.layoutIfNeeded()
        }
        if let image = capture(window),
           let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
            try? png.write(to: base.appendingPathComponent("\(name).png"))
        } else {
            FileHandle.standardError.write(Data("could not capture \(name)\n".utf8))
        }
        window.orderOut(nil)
    }

    // MARK: - The real window

    /// `CGWindowListCreateImage`, reached by name. The SDK marks it
    /// unavailable in favour of ScreenCaptureKit, which is asynchronous,
    /// needs a permission prompt, and is far more machinery than a debug
    /// harness capturing its own window deserves. Used here and nowhere in
    /// the shipping paths.
    private static func capture(_ window: NSWindow) -> CGImage? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else {
            return nil
        }
        let function = unsafeBitCast(symbol, to: Capture.self)
        // .null bounds = the window's own; option 8 = only this window;
        // image option 1 = no shadow framing, 16 = best resolution.
        return function(.null, 1 << 3, UInt32(window.windowNumber), 1 | (1 << 3))?.takeRetainedValue()
    }

    /// - Parameters:
    ///   - size: the window's frame size. Pass something below the window's
    ///     minimum to get the minimum, which is the size worth looking at.
    ///   - sidebarWidth: drags the sidebar's divider there first, the way a
    ///     user would, to see what a wide sidebar does to the detail column.
    private static func renderWindow(
        _ state: AppState,
        showing pane: Pane,
        named name: String,
        scheme: ColorScheme,
        size: NSSize = NSSize(width: 900, height: 620),
        sidebarWidth: CGFloat? = nil,
        in base: URL
    ) {
        _ = NSApplication.shared
        state.navigation.selection = pane

        let window = state.mainWindow.makeWindowIfNeeded()
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        // Far off any screen: the window has to exist and
        // lay itself out, not be seen.
        let clamped = NSSize(
            width: max(size.width, window.minSize.width),
            height: max(size.height, window.minSize.height)
        )
        window.setFrame(NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: clamped), display: false)
        window.orderBack(nil)

        if let sidebarWidth {
            for _ in 0..<6 { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
            func splitView(in view: NSView) -> NSSplitView? {
                if let split = view as? NSSplitView { return split }
                for subview in view.subviews {
                    if let found = splitView(in: subview) { return found }
                }
                return nil
            }
            if let root = window.contentView, let split = splitView(in: root) {
                split.setPosition(sidebarWidth, ofDividerAt: 0)
            }
        }

        // SwiftUI fills lists and resolves the toolbar over a few turns of the
        // run loop, not synchronously.
        for _ in 0..<12 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            window.layoutIfNeeded()
        }

        // Asked of the window server, because that is the only place the
        // finished picture exists: SwiftUI draws through Core Animation, and
        // `cacheDisplay` sees a toolbar and an empty window. A process may
        // capture its own windows without Screen Recording permission.
        if let image = capture(window),
           let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
            try? png.write(to: base.appendingPathComponent("\(name).png"))
        } else {
            FileHandle.standardError.write(Data("could not capture \(name)\n".utf8))
        }
        window.orderOut(nil)
    }
}

/// Stands in for the menu bar window's own glass, which is not in the picture.
private struct PanelGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.clipShape(.rect(cornerRadius: 22)).glassEffect(.regular, in: .rect(cornerRadius: 22))
        } else {
            content.background(.regularMaterial).clipShape(.rect(cornerRadius: 22))
        }
    }
}

/// Tells the window's views they are in the key window, for the harness only.
struct SnapshotActiveState: ViewModifier {
    func body(content: Content) -> some View {
        if AppSnapshots.drawsActive {
            content.environment(\.controlActiveState, .key)
        } else {
            content
        }
    }
}
