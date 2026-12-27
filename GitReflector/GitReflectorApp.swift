import AppKit
import SwiftUI
import os

@main
struct GitReflectorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    // As the host of the unit tests the app stays off the user's reflector and notifications.
    static let model = AppModel(
        defaults: settings,
        connects: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil)
    @State private var model = GitReflectorApp.model

    /// The settings: the user's own, or those by the name the UI tests give, which are the tests'.
    private static var settings: UserDefaults {
        ProcessInfo.processInfo.environment["GIT_REFLECTOR_SETTINGS"].flatMap(UserDefaults.init(suiteName:))
            ?? .standard
    }

    var body: some Scene {
        Window("Git Reflector", id: "main") {
            MainWindow()
                .environment(model)
        }
        .defaultSize(width: 920, height: 580)

        MenuBarExtra {
            MenuBarView()
                .environment(model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        SwiftUI.Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var promptPanel: PromptPanelController?

    /// Links come here and nowhere else: left to SwiftUI, one would open the main window.
    func applicationWillFinishLaunching(_ notification: Notification) {
        // The pictures in the README are of the app in light and in dark, whichever the Mac
        // is in when they are taken: `Scripts/screenshot` says which with this.
        switch ProcessInfo.processInfo.environment["GIT_REFLECTOR_APPEARANCE"] {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        // And where its window is, clear of whatever macOS shows at the edges of the screen:
        // "x,y,width,height", from the top left. macOS keeps a window's place itself, and
        // gives nothing outside the app a say in it.
        let numbers = (ProcessInfo.processInfo.environment["GIT_REFLECTOR_WINDOW_FRAME"] ?? "")
            .split(separator: ",").compactMap { Double($0) }
        if numbers.count == 4 {
            for change in [NSWindow.didBecomeMainNotification, NSWindow.didBecomeKeyNotification] {
                NotificationCenter.default.addObserver(forName: change, object: nil, queue: .main) { _ in
                    // After macOS has put the window where it remembers it.
                    Task { @MainActor in
                        for window in NSApp.windows where window.canBecomeMain && !(window is NSPanel) {
                            guard let screen = window.screen ?? NSScreen.main else { continue }
                            let frame = CGRect(
                                x: numbers[0], y: screen.frame.height - numbers[1] - numbers[3], width: numbers[2],
                                height: numbers[3])
                            if window.frame != frame { window.setFrame(frame, display: true) }
                        }
                    }
                }
            }
        }
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(open(event:reply:)), forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL))
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                // What draws the Live Activity is in front while it is clicked: it is no app
                // of the user's, and not where they were.
                guard let self, let app else { return }
                if app == .current {
                    // Whether it is in the Dock just now or not.
                    self.cameToFront = .now
                    self.stayBehindAfterAnAnswer()
                } else if app.activationPolicy == .regular {
                    self.lastApp = app
                }
            }
        }
    }

    /// The app is in the Dock while it has a window there, and only in the menu bar the rest
    /// of the time.
    private func watchWindows() {
        let changes = [
            NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification,
        ]
        for change in changes {
            NotificationCenter.default.addObserver(forName: change, object: nil, queue: .main) { [weak self] note in
                // Only a window that closes takes the app out of the Dock. While the app
                // starts, other windows come before its own, and out of the Dock then, macOS
                // wouldn't open that one.
                let closes = note.name == NSWindow.willCloseNotification
                // A window that is about to close is still there now, and gone a moment later.
                Task { @MainActor in self?.showInDockWhileThereIsAWindow(mayLeave: closes) }
            }
        }
    }

    private func showInDockWhileThereIsAWindow(mayLeave: Bool) {
        let policy: NSApplication.ActivationPolicy =
            NSApp.windows.contains(where: Self.keepsTheAppInTheDock) ? .regular : .accessory
        guard NSApp.activationPolicy() != policy, policy == .regular || mayLeave else { return }
        Log.actions.info("\(policy == .regular ? "Into" : "Out of", privacy: .public) the Dock")
        NSApp.setActivationPolicy(policy)
        // An app that has just got its place in the Dock isn't in front by that alone, and its
        // window was opened to be used.
        if policy == .regular { NSApp.activate() }
    }

    /// Whether a window is one the user would look for in the Dock: the main window or
    /// Settings, open or minimized. The menu bar item's window and the panel of prompts are
    /// not, they are there without the app being in front.
    static func keepsTheAppInTheDock(_ window: NSWindow) -> Bool {
        !(window is NSPanel) && window.styleMask.contains(.titled) && (window.isVisible || window.isMiniaturized)
    }

    /// The app the user was last in other than this one.
    private var lastApp: NSRunningApplication?
    private var cameToFront = Date.distantPast
    private var answered = Date.distantPast

    /// macOS brings an app to the front to open a link. An answer from a Live Activity is
    /// given from wherever the user is, and that is where they stay: when the app came to the
    /// front and an answer came in at the same moment, in either order, the app steps back.
    private func stayBehindAfterAnAnswer() {
        guard abs(cameToFront.timeIntervalSince(answered)) < 1, let lastApp, !lastApp.isTerminated else { return }
        answered = .distantPast
        NSApp.yieldActivation(to: lastApp)
        lastApp.activate(from: .current)
    }

    @objc private func open(event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let link = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: link)
        else { return }
        guard GitReflectorApp.model.open(url) else { return }
        answered = .now
        stayBehindAfterAnAnswer()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        promptPanel = PromptPanelController(model: GitReflectorApp.model)
        watchWindows()
        // Started by macOS at login, the app is there for when it is needed: in the menu bar,
        // with no window put before a user who asked for none.
        if Self.wasStartedAtLogin(by: NSAppleEventManager.shared().currentAppleEvent) {
            Log.actions.notice("Started at login: the window stays closed")
            NSApp.setActivationPolicy(.accessory)
            DispatchQueue.main.async {
                for window in NSApp.windows where Self.isMain(window) { window.close() }
            }
        } else {
            // Started without being brought to the front, as `open -g` does it, an app gets no
            // window from SwiftUI. In the menu bar alone it would look as if it hadn't started,
            // so it is asked for the window the way macOS asks when the app is opened again.
            DispatchQueue.main.async {
                guard !NSApp.windows.contains(where: Self.isMain) else { return }
                Log.actions.notice("Started with no window: opening it")
                _ = NSApp.delegate?.applicationOpenUntitledFile?(NSApp)
            }
        }
    }

    static func isMain(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue.hasPrefix("main") == true
    }

    /// Whether the event that opened the app says macOS did it, at login.
    static func wasStartedAtLogin(by event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// The Live Activities go before the app does, or their buttons would stay by the menu bar with
    /// nobody behind them. macOS gets a moment for that, and not more. The main thread waits for
    /// it: the app may be quitting from something that runs on the main queue, and then nothing
    /// else gets to run there.
    func applicationWillTerminate(_ notification: Notification) {
        GitReflectorApp.model.disconnect()
        guard let ending = GitReflectorApp.model.endLiveActivities() else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await ending.value
            done.signal()
        }
        if done.wait(timeout: .now() + 1) == .timedOut {
            Log.telling.error("The Live Activities may outlast the app: macOS took too long to end them")
        }
    }

    // The menu bar item stays when the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
