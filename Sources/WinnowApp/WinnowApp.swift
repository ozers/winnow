import SwiftUI

@main
struct WinnowApp: App {
    @State private var monitor = SpaceMonitor()
    @State private var survey = SurveyModel()

    var body: some Scene {
        MenuBarExtra {
            PopoverView(monitor: monitor, survey: survey)
        } label: {
            MenuBarLabelView(monitor: monitor)
                // Attached to the label because the label is the one view that
                // exists for the whole life of the app; the popover's contents
                // are torn down every time it closes.
                .task {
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
