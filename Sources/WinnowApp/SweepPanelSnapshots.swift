import AppKit
import SwiftUI
import WinnowKit

/// Renders the sweep panel's states, and the popover's refill section, to
/// PNGs, offscreen.
///
/// A menu bar popover cannot be opened programmatically, and a status item is
/// not something a background automation tool can click, so the only way to
/// look at this panel is to be sitting at the Mac. That makes "it compiles" the
/// last word on a destructive screen's layout, which is not good enough. This
/// renders the same views with real measured data and writes them to disk,
/// where anyone — including an agent with no access to the screen — can look.
///
/// Triggered by `WINNOW_SNAPSHOT_DIR`, checked before the scene is built.
@MainActor
enum SweepPanelSnapshots {

    static func write(to directory: String) {
        let base = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        // Real findings, so the snapshot shows the titles and sizes a user
        // would actually see rather than invented ones.
        let findings = TargetSurvey().run()
        let offered = DeletionPlan.Selection.selfRebuilding
            .offered(from: findings)
            .filter { $0.total.reclaimable > 0 }
        let plan = DeletionPlan.build(from: findings, selecting: .selfRebuilding, mode: .trash)

        render(.reviewing(plan, offered: offered), named: "review", in: base)
        render(.running, named: "running", in: base)
        render(.nothingToDo, named: "nothing", in: base)
        render(.failed("The plan changed between being shown and being run."), named: "failed", in: base)

        // A dry run produces a real report shape with nothing removed, which is
        // the honest way to see this layout without deleting to see it. The
        // figures in it are therefore zero, and that is the point.
        if let report = try? DeletionEngine().execute(plan: plan, approving: plan.digest, dryRun: true) {
            render(.finished(report), named: "finished-dryrun", in: base)
        }

        // The popover's refill section, from this Mac's own ledger. The whole
        // popover is not rendered: it sizes a ScrollView from a measured
        // height, which ImageRenderer never reports, so it would come out as
        // a sliver that says nothing about the real layout.
        let readings = RefillReading.all(in: findings, ledger: RefillLedger.load())
        if readings.isEmpty {
            FileHandle.standardError.write(Data("no refill readings in the ledger; refill.png not written\n".utf8))
        } else {
            for scheme in [ColorScheme.light, .dark] {
                renderView(
                    RefillReadingsView(readings: readings)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12),
                    named: "refill-\(scheme == .dark ? "dark" : "light")",
                    scheme: scheme,
                    in: base
                )
            }
        }

        FileHandle.standardError.write(Data("snapshots written to \(base.path)\n".utf8))
    }

    private static func render(_ phase: SweepModel.Phase, named name: String, in base: URL) {
        renderView(SweepPanelView(sweep: SweepModel(phase: phase)), named: name, scheme: .light, in: base)
    }

    private static func renderView(_ content: some View, named name: String, scheme: ColorScheme, in base: URL) {
        // Pinned rather than `windowBackgroundColor`, so each image's
        // background matches the scheme drawn on it whatever appearance the
        // process happens to be running under.
        let background = scheme == .dark
            ? Color(red: 0.16, green: 0.16, blue: 0.17)
            : Color(red: 0.93, green: 0.93, blue: 0.93)
        let view = content
            .frame(width: 420)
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
}
