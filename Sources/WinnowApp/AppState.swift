import AppKit
import Observation
import SwiftUI
import WinnowKit

/// What the detail window is showing.
enum Pane: Hashable {
    case overview
    case projects
    case map
    case doctor
    case finding(String)

    static let projectsSymbol = "hammer"
}

/// Which pane is selected. Owned by the app so the menu bar popover can point
/// the window at an item before opening it.
@Observable
@MainActor
final class Navigation {
    var selection: Pane? = .overview
}

/// Everything that outlives a view: the models, and the one window.
///
/// The popover is torn down every time it closes and the window can be closed
/// and reopened, so neither can own state. This does.
@MainActor
final class AppState {
    /// The running app's state. The snapshot harness builds its own instead.
    static let shared = AppState()

    let monitor: SpaceMonitor
    let survey: SurveyModel
    let cleanup: CleanupModel
    let map = MapModel()
    let doctor = DoctorModel()
    let projects: ProjectsModel
    let navigation = Navigation()

    private(set) lazy var mainWindow = MainWindowController(state: self)

    init(
        monitor: SpaceMonitor = SpaceMonitor(),
        survey: SurveyModel = SurveyModel(),
        cleanup: CleanupModel = CleanupModel(),
        projects: ProjectsModel = ProjectsModel()
    ) {
        self.monitor = monitor
        self.survey = survey
        self.cleanup = cleanup
        self.projects = projects
    }

    /// No question is open and nothing is being removed, so another may begin.
    var isFree: Bool { cleanup.isIdle && projects.isIdle }

    /// Something is being removed right now.
    var isRemoving: Bool { cleanup.isRunning || projects.isRunning }

    private var accessWatch: Task<Void, Never>?

    /// Sends the user to Full Disk Access, and notices the grant by itself.
    ///
    /// macOS answers the switch with "Quit & Reopen", and that does not
    /// always manage to reopen a menu bar app, which leaves the user
    /// restarting it by hand. Access usually reaches the running process
    /// anyway, so rather than depend on the restart Winnow keeps trying the
    /// one place it could not read, and re-measures the moment it can.
    func requestFullDiskAccess() {
        SystemSettings.openFullDiskAccess()
        accessWatch?.cancel()
        accessWatch = Task { [weak self] in
            // Five minutes: long enough to find the switch and answer the
            // prompt that follows it, short enough not to poll forever.
            for _ in 0..<150 {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
                if SystemSettings.canReadTrash {
                    self?.fullDiskAccessArrived()
                    return
                }
            }
        }
    }

    private func fullDiskAccessArrived() {
        survey.refresh()
        map.accessArrived()
        // An open review was built without the Trash; build it again.
        if case .reviewing = cleanup.phase { cleanup.review() }
    }

    func openWindow(showing pane: Pane? = nil) {
        if let pane { navigation.selection = pane }
        mainWindow.show()
    }

    /// Opens the window and starts a review there. A deletion is confirmed in
    /// a sheet on a real window, never in the popover.
    func reviewCleanup() {
        mainWindow.show()
        guard isFree else { return }
        cleanup.review()
    }
}

/// The detail window, built on demand and kept.
///
/// Managed in AppKit rather than as a SwiftUI `Window` scene. A `Window` scene
/// opens itself at launch, and the modifier that suppresses that needs
/// macOS 15; this app runs on 14, and a menu bar app that throws a window at
/// the user on every login is not one.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private unowned let state: AppState
    private var window: NSWindow?

    init(state: AppState) {
        self.state = state
    }

    /// Builds the window without showing it. Separate from ``show()`` so the
    /// snapshot harness can draw the real window without putting it on screen.
    @discardableResult
    func makeWindowIfNeeded() -> NSWindow {
        if let window { return window }

        let host = NSHostingController(rootView: MainWindowView(state: state)
            // The snapshot harness cannot make its offscreen window active,
            // and an inactive window draws its buttons greyed out.
            .modifier(SnapshotActiveState())
        )
        // Lets the SwiftUI toolbar and title reach the window they are in.
        host.sceneBridgingOptions = [.toolbars, .title]

        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.title = "Winnow"
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 940, height: 620))
        // The narrowest sidebar plus the narrowest detail column the split
        // view declares, so the window cannot be made smaller than its
        // content can be laid out.
        window.contentMinSize = NSSize(width: 700, height: 480)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("WinnowMainWindow")
        self.window = window
        return window
    }

    func show() {
        let window = makeWindowIfNeeded()
        // A menu bar app has no Dock icon and no menus. With a window open it
        // behaves like any other app — Cmd-Tab, Cmd-W, a Window menu — and
        // goes back to being only a menu bar item when the window closes.
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

/// The two moments SwiftUI's scene API has no hook for.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// `open -a Winnow --args --window` opens straight to the window.
    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--window") {
            AppState.shared.openWindow()
        }
    }

    /// Launching Winnow again while it is running — from Spotlight, Finder or
    /// the Dock — is someone asking to see it. A menu bar app that answers
    /// that with nothing looks broken.
    /// A quit during a clean-up waits for it. The engine detaches entries
    /// before removing them; stopping in between leaves them detached, still
    /// taking space, and out of sight.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let state = AppState.shared
        let quit: @MainActor () -> Void = { sender.reply(toApplicationShouldTerminate: true) }
        // Only one of them can be running: each starts only when the other
        // is idle.
        if state.cleanup.isRunning {
            state.cleanup.whenRunEnds = quit
        } else if state.projects.isRunning {
            state.projects.whenRunEnds = quit
        } else {
            return .terminateNow
        }
        return .terminateLater
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppState.shared.openWindow()
        return true
    }
}
