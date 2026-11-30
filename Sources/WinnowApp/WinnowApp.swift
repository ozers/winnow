import SwiftUI

@main
struct WinnowApp: App {
    @State private var monitor = SpaceMonitor()
    @State private var survey = SurveyModel()
    @State private var sweep = SweepModel()

    init() {
        // Checked before the scene exists so the app renders and exits without
        // ever installing a menu bar item. See `SweepPanelSnapshots`.
        if let directory = ProcessInfo.processInfo.environment["WINNOW_SNAPSHOT_DIR"] {
            MainActor.assumeIsolated { SweepPanelSnapshots.write(to: directory) }
            exit(0)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView(monitor: monitor, survey: survey, sweep: sweep)
        } label: {
            MenuBarLabelView(monitor: monitor)
                // Attached to the label because the label is the one view that
                // exists for the whole life of the app; the popover's contents
                // are torn down every time it closes.
                .task {
                    // The sweep outlives the popover, so what it changed has to
                    // be re-measured from out here too.
                    sweep.didSweep = { survey.refresh() }
                    // One survey at launch, so opening the popover shows an
                    // answer rather than a button. The scan only reads, and it
                    // runs off the main actor, so paying for it unasked costs
                    // the user nothing they would notice.
                    survey.refresh()
                    await monitor.monitor()
                }
        }
        .menuBarExtraStyle(.window)
    }
}
