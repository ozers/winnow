import SwiftUI

@main
struct WinnowApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var state: AppState { AppState.shared }

    init() {
        // Checked before the scene exists so the app renders and exits without
        // ever installing a menu bar item. See `AppSnapshots`.
        if let directory = ProcessInfo.processInfo.environment["WINNOW_SNAPSHOT_DIR"] {
            MainActor.assumeIsolated { AppSnapshots.write(to: directory) }
            exit(0)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView(state: state)
        } label: {
            MenuBarLabelView(monitor: state.monitor)
                // Attached to the label because the label is the one view that
                // exists for the whole life of the app; the popover's contents
                // are torn down every time it closes.
                .task {
                    // The clean-up outlives the views, so what it changed has to
                    // be re-measured from out here too.
                    state.cleanup.didClean = { state.survey.refresh() }
                    // One survey at launch, so opening the popover shows an
                    // answer rather than a button. The scan only reads, and it
                    // runs off the main actor, so paying for it unasked costs
                    // the user nothing they would notice.
                    state.survey.refresh()
                    await state.monitor.monitor()
                }
        }
        .menuBarExtraStyle(.window)
    }
}
