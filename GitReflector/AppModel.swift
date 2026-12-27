import AppKit
import Foundation
import Observation
import ReflectorKit
import os

/// What the app has of its own: the reflectors it is connected to, what the user is told of and
/// how, the service of this Mac, and the settings.
@Observable
final class AppModel {
    /// The reflectors the user has set up, in their order. There is always one at least.
    private(set) var reflectors: [Reflector] = []

    /// The reflector the main window shows.
    var selectedID: Reflector.ID {
        didSet { if selectedID != oldValue, keepsReflectors { defaults.set(selectedID, forKey: Keys.selected) } }
    }
    var selected: Reflector { reflectors.first { $0.id == selectedID } ?? reflectors[0] }

    /// What went wrong with the last thing asked of a reflector, until the user has read it or it
    /// is old. The main window has an alert for it, and the menu bar item a line.
    var actionError: String? {
        didSet {
            guard actionError == nil, oldValue != nil else { return }
            showsFailureInPanel = false
            notifier?.withdraw(id: Self.failureName)
        }
    }
    /// Whether the panel says it too: with the main window closed the alert is nowhere.
    private(set) var showsFailureInPanel = false
    private static let failureName = "failure"
    /// How long something that went wrong is worth telling.
    static let failureLasts = Duration.seconds(300)
    @ObservationIgnored private var failureCount = 0

    /// Something asked of a reflector went wrong. The answer to a prompt is mostly given with the
    /// main window closed, so then the user is told where they were asked.
    func failed(_ message: String) {
        failureCount += 1
        let count = failureCount
        actionError = message
        if !environment.mainWindowIsOpen() {
            if showsPromptPanel {
                showsFailureInPanel = true
                promptsMoved()
            }
            if notifiesOfPrompts {
                notifier?.post(
                    id: Self.failureName,
                    notice: Notice(
                        title: String(localized: "The reflector didn't do that"), subtitle: "", body: message,
                        symbol: "exclamationmark.triangle"))
            }
        }
        let timer = environment.timer
        Task {
            await timer(Self.failureLasts)
            if count == failureCount { actionError = nil }
        }
    }

    /// When the prompts last changed place, or others came or went beside them.
    @ObservationIgnored private var promptsMovedAt: ContinuousClock.Instant?
    /// How long a click after that may still be meant for what was there before.
    static let settling = Duration.milliseconds(500)

    func promptsMoved() { promptsMovedAt = environment.clock() }

    var promptsAreStill: Bool {
        promptsMovedAt.map { environment.clock() - $0 >= Self.settling } ?? true
    }
    /// The reflector as a service of this user, as of when it was last looked at: `nil` until
    /// then.
    private(set) var service: ServiceState?
    /// The git-reflector the service is managed with, if there is one on this Mac.
    private(set) var serviceProgram: String?
    /// The configuration file the service runs with, or would.
    private(set) var serviceConfigFile: String?
    /// The git-reflector to manage the service with, if the user named one in Settings: empty
    /// for the one that is found.
    var serviceProgramChoice: String {
        didSet {
            guard serviceProgramChoice != oldValue else { return }
            defaults.set(serviceProgramChoice, forKey: Keys.serviceProgram)
            Task { await refreshService() }
        }
    }
    /// The configuration the service is to run with, if the user named one in Settings: a
    /// file, or the folder one is in. Empty for the one git-reflector finds.
    var serviceConfigChoice: String {
        didSet {
            guard serviceConfigChoice != oldValue else { return }
            defaults.set(serviceConfigChoice, forKey: Keys.serviceConfig)
            Task { await refreshService() }
        }
    }
    /// Whether something is being done to the service just now.
    private(set) var isChangingService = false
    /// What the last thing done to the service said, and whether it failed.
    private(set) var serviceReport: ServiceReport?
    /// Whether the control socket was turned on in the configuration since the reflector was
    /// last started from here: it takes a restart to be there.
    private(set) var controlSocketWaitsForRestart = false
    /// What went wrong with opening a file in the editor, for an alert.
    var editorError: String?
    /// Whether macOS lets the app show notifications, as of when it was last asked.
    private(set) var notificationPermission = NotificationPermission.undecided
    /// Why the last notification of a prompt couldn't be shown, until one can be.
    private(set) var notificationFailure: String?

    /// Whether this app tells the reflectors it answers prompts. With no such client, a request
    /// that needs confirming is refused at once.
    var answersPrompts: Bool {
        didSet {
            guard answersPrompts != oldValue else { return }
            defaults.set(answersPrompts, forKey: Keys.answersPrompts)
            for reflector in reflectors { reflector.start() }
        }
    }

    var notifiesOfPrompts: Bool {
        didSet {
            defaults.set(notifiesOfPrompts, forKey: Keys.notifiesOfPrompts)
            if notifiesOfPrompts {
                askToNotify()
            } else {
                // The prompts' alone: unknown keys and refusals have switches of their own.
                for prompt in waitingPrompts { notifier?.withdraw(id: prompt.id) }
            }
        }
    }

    /// How the user wants to be told of unknown keys, and of access refusals.
    var unknownKeyNotices: NoticeChoices {
        didSet { changed(.unknownKeys, from: oldValue) }
    }
    var refusalNotices: NoticeChoices {
        didSet { changed(.refusals, from: oldValue) }
    }

    func choices(for kind: NoticeKind) -> NoticeChoices {
        kind == .unknownKeys ? unknownKeyNotices : refusalNotices
    }

    var notifiesOfUnknownKeys: Bool {
        get { unknownKeyNotices.notifies }
        set { unknownKeyNotices.notifies = newValue }
    }
    var notifiesOfRefusals: Bool {
        get { refusalNotices.notifies }
        set { refusalNotices.notifies = newValue }
    }

    private func changed(_ kind: NoticeKind, from old: NoticeChoices) {
        let new = choices(for: kind)
        guard new != old else { return }
        Keys.store(new, of: kind, in: defaults)
        if new.notifies, !old.notifies { askToNotify() }
        guard new.asLiveActivity != old.asLiveActivity else { return }
        let waiting = notices.filter { $0.kind == kind }
        if new.asLiveActivity {
            checkLiveActivities()
            // Those the user hasn't looked at yet show too, not only those to come.
            for pending in waiting.reversed() { showLiveActivity(of: pending) }
        } else {
            for pending in waiting { activities?.end(id: pending.id) }
            liveActivityFailure = nil
        }
    }

    /// The user wants to hear of unknown keys or refused requests, and macOS won't show it.
    var noticesGoUnnoticed: Bool {
        (notifiesOfUnknownKeys || notifiesOfRefusals) && notificationPermission == .denied
    }

    /// The pane a notification that was clicked is about, until the main window shows it.
    var requestedPane: Pane?

    /// An unknown key or a refused request the user was told of and hasn't looked at or put
    /// away yet. The panel and the Live Activities show these.
    struct PendingNotice: Identifiable, Hashable {
        /// Its name among notifications: see `Reflector.name(of:)` and
        /// `Notice.name(ofUnknownKey:)`.
        var id: String
        /// The reflector it is of.
        var reflector: Reflector.ID
        var notice: Notice
        var kind: NoticeKind
        var pane: Pane { kind == .unknownKeys ? .unknownKeys : .refusals }
    }

    /// The latest first. More than a screenful is of no use, so the oldest go.
    private(set) var notices: [PendingNotice] = [] {
        // They are in the panel with the prompts.
        didSet { if notices != oldValue { promptsMoved() } }
    }
    static let noticeLimit = 20

    /// Those of them the panel is to show.
    var panelNotices: [PendingNotice] {
        notices.filter { choices(for: $0.kind).inPanel }
    }

    /// The user is done with a notice: it leaves the panel, the Live Activities and the
    /// notifications.
    func dismiss(notice id: String) {
        notices.removeAll { $0.id == id }
        takeBack(id)
    }

    /// Shows what a notification was about in the main window. For a notice that is all there is
    /// to do, and it is done with then; a prompt goes on waiting for its answer.
    func show(notice id: String) {
        guard let (reflector, name) = find(id) else { return }
        let pane: Pane =
            if name.hasPrefix(Notice.name(ofUnknownKey: "")) {
                .unknownKeys
            } else if name.hasPrefix(Notice.name(ofRefusal: "")) {
                .refusals
            } else {
                .prompts
            }
        selectedID = reflector.id
        requestedPane = pane
        if pane != .prompts { dismiss(notice: id) }
    }

    /// The user counts on a notification for a prompt, and macOS won't show one. Nothing else
    /// says so: a notification that isn't allowed is dropped without a word.
    var promptsGoUnnoticed: Bool {
        answersPrompts && notifiesOfPrompts && notificationPermission == .denied
    }

    /// What a prompt's notification offers. It holds for the notifications that come after.
    var notificationActions: PromptActions {
        didSet { defaults.set(notificationActions.rawValue, forKey: Keys.notificationActions) }
    }

    /// Whether macOS starts the app at login, as of when it was last asked. macOS keeps this,
    /// not the app: the user can change it in System Settings too.
    private(set) var loginItem: LoginItemState
    /// Why starting at login couldn't be switched, until it can be.
    private(set) var loginItemFailure: String?

    /// Whether the user has the app start at login, allowed by macOS yet or not.
    var startsAtLogin: Bool { loginItem == .on || loginItem == .needsApproval }

    /// Whether a prompt that waits shows as a Live Activity, by the menu bar.
    var showsLiveActivity: Bool {
        didSet {
            defaults.set(showsLiveActivity, forKey: Keys.showsLiveActivity)
            guard showsLiveActivity != oldValue else { return }
            if showsLiveActivity {
                checkLiveActivities()
                // The prompts that wait already show too, not only those to come.
                if answersPrompts {
                    for prompt in waitingPrompts { showLiveActivity(of: prompt) }
                }
            } else {
                for prompt in waitingPrompts { activities?.end(id: prompt.id) }
                liveActivityFailure = nil
            }
        }
    }

    /// Why prompts can't show as Live Activities on this Mac, as of when it was last asked.
    private(set) var liveActivityTrouble: LiveActivityTrouble?
    /// Why the last prompt's Live Activity couldn't be started, until one can be.
    private(set) var liveActivityFailure: String?

    /// Whether the prompts that wait show in a panel of the app's own, over other windows.
    var showsPromptPanel: Bool {
        didSet { defaults.set(showsPromptPanel, forKey: Keys.showsPromptPanel) }
    }

    /// How the sidebar shows the reflectors, when there is more than one.
    var reflectorsInSidebar: ReflectorsInSidebar {
        didSet { defaults.set(reflectorsInSidebar.rawValue, forKey: Keys.reflectorsInSidebar) }
    }

    var promptPanelPlace: PromptPanelPlace {
        didSet { defaults.set(promptPanelPlace.rawValue, forKey: Keys.promptPanelPlace) }
    }

    /// There is something for the panel to show, and the user wants it shown.
    var promptPanelIsWanted: Bool {
        promptsShowInPanel || noticesShowInPanel || showsFailureInPanel
    }

    /// Whether anything is set to show in the panel, whether there is any of it now or not.
    var usesPromptPanel: Bool {
        answersPrompts && showsPromptPanel || unknownKeyNotices.inPanel || refusalNotices.inPanel
    }

    var promptsShowInPanel: Bool { answersPrompts && showsPromptPanel && !waitingPrompts.isEmpty }
    var noticesShowInPanel: Bool { !panelNotices.isEmpty }

    /// What "Open in Editor" opens a file with.
    var editorKind: EditorKind {
        didSet { defaults.set(editorKind.rawValue, forKey: Keys.editorKind) }
    }

    /// The path of the app the user chose as the editor. It is kept while another kind is in
    /// use, and so is the command, so that going back to one finds it as it was left.
    var editorApp: String {
        didSet { defaults.set(editorApp, forKey: Keys.editorApp) }
    }

    /// The command the user wrote to open a file, with `{file}` for the file's path.
    var editorCommand: String {
        didSet { defaults.set(editorCommand, forKey: Keys.editorCommand) }
    }

    @ObservationIgnored private var notifier: (any PromptNotifying)?
    @ObservationIgnored private var activities: (any PromptActivityShowing)?
    /// What an answer from a Live Activity has to carry. It is made up anew with every start,
    /// so nothing else on the Mac can know it.
    @ObservationIgnored let activityToken = UUID().uuidString
    /// The names of what there may be a notification or a Live Activity of just now.
    @ObservationIgnored private var told: Set<String> = []
    /// Whether what the user changes about the reflectors is for the next start too. Not when
    /// this one was told on the command line which reflector to go to.
    @ObservationIgnored private let keepsReflectors: Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let environment: Environment

    private enum Keys {
        static let reflectors = "reflectors"
        static let selected = "selectedReflector"
        // How the one reflector was kept while there could be one only.
        static let socketPath = "socketPath"
        static let connectsOverSSH = "connectsOverSSH"
        static let sshDestination = "sshDestination"
        static let remoteSocketPath = "remoteSocketPath"
        static let answersPrompts = "answersPrompts"
        static let notifiesOfPrompts = "notifiesOfPrompts"
        static let notificationActions = "notificationActions"
        static let notifiesOfUnknownKeys = "notifiesOfUnknownKeys"
        static let notifiesOfRefusals = "notifiesOfRefusals"

        /// The names a kind's choices are kept under.
        static func names(of kind: NoticeKind) -> (notifies: String, inPanel: String, live: String, seconds: String) {
            switch kind {
            case .unknownKeys:
                (
                    notifiesOfUnknownKeys, "showsUnknownKeysInPanel", "showsUnknownKeysAsLiveActivities",
                    "unknownKeyLiveActivitySeconds"
                )
            case .refusals:
                (
                    notifiesOfRefusals, "showsRefusalsInPanel", "showsRefusalsAsLiveActivities",
                    "refusalLiveActivitySeconds"
                )
            }
        }

        static func choices(of kind: NoticeKind, in defaults: UserDefaults) -> NoticeChoices {
            let names = names(of: kind)
            return NoticeChoices(
                notifies: defaults.object(forKey: names.notifies) as? Bool ?? true,
                inPanel: defaults.bool(forKey: names.inPanel),
                asLiveActivity: defaults.bool(forKey: names.live),
                liveActivitySeconds: defaults.object(forKey: names.seconds) as? Int ?? 30)
        }

        static func store(_ choices: NoticeChoices, of kind: NoticeKind, in defaults: UserDefaults) {
            let names = names(of: kind)
            defaults.set(choices.notifies, forKey: names.notifies)
            defaults.set(choices.inPanel, forKey: names.inPanel)
            defaults.set(choices.asLiveActivity, forKey: names.live)
            defaults.set(choices.liveActivitySeconds, forKey: names.seconds)
        }
        static let showsPromptPanel = "showsPromptPanel"
        static let serviceProgram = "serviceProgram"
        static let serviceConfig = "serviceConfig"
        static let showsLiveActivity = "showsLiveActivity"
        static let promptPanelPlace = "promptPanelPlace"
        static let reflectorsInSidebar = "reflectorsInSidebar"
        static let editorKind = "editorKind"
        static let editorApp = "editorApp"
        static let editorCommand = "editorCommand"
    }

    /// What the model reaches outside itself for, so that a test can put something else there.
    struct Environment {
        /// The client for the socket at a path.
        var client: (_ socketPath: String) -> any ControlAPI = {
            ControlClient(socketPath: $0)
        }
        /// Makes the way to a reflector on another machine.
        var openTunnel: (RemoteReflector) async throws -> any ReflectorTunnel = { try await SSHTunnel.open($0) }
        /// What notifies of prompts, given what to do with an answer made in a notification.
        /// And what to do when a notification couldn't be shown, and when one was clicked.
        var notifier:
            (
                _ onAnswer: @escaping @Sendable (String, PromptAnswer) -> Void,
                _ onFailure: @escaping @Sendable (String) -> Void,
                _ onOpen: @escaping @Sendable (String) -> Void
            ) -> (any PromptNotifying)? = {
                PromptNotifier(onAnswer: $0, onFailure: $1, onOpen: $2)
            }
        /// What shows prompts as Live Activities.
        var activities: () -> (any PromptActivityShowing)? = { PromptLiveActivities() }
        /// Opens a page of System Settings.
        var openSettings: (URL) -> Void = { NSWorkspace.shared.open($0) }
        var pause: (Duration) async -> Void = { try? await Task.sleep(for: $0) }
        /// Waits out the time a Live Activity of a notice stays.
        var timer: (Duration) async -> Void = { try? await Task.sleep(for: $0) }
        var now: () -> Date = { .now }
        /// What short times are measured with.
        var clock: () -> ContinuousClock.Instant = { .now }
        /// Whether the user has the main window open, on the screen or minimized.
        var mainWindowIsOpen: () -> Bool = {
            NSApp.windows.contains { AppDelegate.isMain($0) && ($0.isVisible || $0.isMiniaturized) }
        }
        var editor = EditorLauncher.ofThisMac
        var service = ServiceHost.ofThisMac
        /// Opens a file as Finder would.
        var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
        var loginItem = LoginItem.ofThisApp
    }

    /// The reflectors as the settings have them.
    private static func entries(in defaults: UserDefaults) -> [ReflectorEntry] {
        // A socket named on the command line is the one to go to, whatever is set up.
        let named = defaults.volatileDomain(forName: UserDefaults.argumentDomain)[Keys.socketPath]
        if named == nil, let stored = defaults.array(forKey: Keys.reflectors) as? [[String: String]] {
            var ids = Set<String>()
            let entries = stored.compactMap(ReflectorEntry.init(stored:)).filter { ids.insert($0.id).inserted }
            if !entries.isEmpty { return entries }
        }
        // Nothing set up yet, or set up by a version that knew of one reflector.
        var place = ReflectorPlace.here(
            at: defaults.string(forKey: Keys.socketPath) ?? ControlClient.defaultSocketPath)
        if named == nil, defaults.bool(forKey: Keys.connectsOverSSH),
            let destination = defaults.string(forKey: Keys.sshDestination), !destination.isEmpty
        {
            place = .overSSH(
                RemoteReflector(
                    destination: destination, socketPath: defaults.string(forKey: Keys.remoteSocketPath) ?? ""))
        }
        return [ReflectorEntry(id: ReflectorEntry.firstID, place: place)]
    }

    init(defaults: UserDefaults = .standard, environment: Environment = Environment(), connects: Bool = true) {
        self.defaults = defaults
        self.environment = environment
        loginItem = environment.loginItem.state()
        keepsReflectors = defaults.volatileDomain(forName: UserDefaults.argumentDomain)[Keys.socketPath] == nil
        selectedID = defaults.string(forKey: Keys.selected) ?? ReflectorEntry.firstID
        answersPrompts = defaults.object(forKey: Keys.answersPrompts) as? Bool ?? true
        notifiesOfPrompts = defaults.object(forKey: Keys.notifiesOfPrompts) as? Bool ?? true
        notificationActions =
            defaults.string(forKey: Keys.notificationActions).flatMap(PromptActions.init) ?? .allowAndDeny
        unknownKeyNotices = Keys.choices(of: .unknownKeys, in: defaults)
        refusalNotices = Keys.choices(of: .refusals, in: defaults)
        showsLiveActivity = defaults.bool(forKey: Keys.showsLiveActivity)
        showsPromptPanel = defaults.bool(forKey: Keys.showsPromptPanel)
        serviceProgramChoice = defaults.string(forKey: Keys.serviceProgram) ?? ""
        serviceConfigChoice = defaults.string(forKey: Keys.serviceConfig) ?? ""
        promptPanelPlace = defaults.string(forKey: Keys.promptPanelPlace).flatMap(PromptPanelPlace.init) ?? .topRight
        reflectorsInSidebar =
            defaults.string(forKey: Keys.reflectorsInSidebar).flatMap(ReflectorsInSidebar.init) ?? .automatic
        editorKind = defaults.string(forKey: Keys.editorKind).flatMap(EditorKind.init) ?? .system
        editorApp = defaults.string(forKey: Keys.editorApp) ?? ""
        editorCommand = defaults.string(forKey: Keys.editorCommand) ?? ""
        reflectors = Self.entries(in: defaults).map { Reflector($0, app: self, environment: environment) }
        guard connects else { return }
        notifier = environment.notifier(
            { [weak self] id, answer in
                Task { @MainActor in self?.answer(id, answer) }
            },
            { [weak self] failure in
                Log.telling.error("A notification couldn't be shown: \(failure, privacy: .public)")
                Task { @MainActor in
                    self?.notificationFailure = failure
                    self?.checkNotificationPermission()
                }
            },
            { [weak self] name in
                Task { @MainActor in self?.show(notice: name) }
            })
        if notifiesOfPrompts || notifiesOfUnknownKeys || notifiesOfRefusals {
            askToNotify()
        } else {
            checkNotificationPermission()
        }
        // A notification left behind when the app quits would answer nothing, so they go.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [notifier] _ in notifier?.withdrawAll() }
        activities = environment.activities()
        checkLiveActivities()
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [activities] _ in activities?.endAll() }
        // Whatever is left of an earlier run answers nothing any more.
        notifier?.withdrawAll()
        activities?.endAll()
        for reflector in reflectors { reflector.start() }
    }

    // MARK: - The reflectors

    /// A prompt that waits, whichever reflector it is of.
    struct WaitingPrompt: Identifiable {
        let reflector: Reflector
        /// The reflector's name for it.
        let prompt: Named<Prompt>
        /// Its name among those of all reflectors.
        var id: String { reflector.name(of: prompt.id) }

        /// Whether it was answered, and the reflector is yet to say that it is closed.
        var isAnswered: Bool { reflector.answered.contains(prompt.id) }

        func click(_ answer: PromptAnswer) { reflector.click(answer, onPrompt: prompt.id) }
    }

    /// The prompts that wait at any reflector, in the order they were asked.
    var waitingPrompts: [WaitingPrompt] {
        reflectors.flatMap { reflector in
            reflector.prompts.map { WaitingPrompt(reflector: reflector, prompt: $0) }
        }
        .sorted { ($0.prompt.value.askedAt, $0.id) < ($1.prompt.value.askedAt, $1.id) }
    }

    /// The reflector the service of this Mac runs, as far as the app can tell: the one at the
    /// default socket, or else the first on this Mac.
    var serviceReflector: Reflector? {
        reflectors.first { $0.socketPath == ControlClient.defaultSocketPath }
            ?? reflectors.first { $0.socketPath != nil }
    }

    /// Up to this many reflectors are shown each by itself, where there is room for a few only.
    /// More of them are summed up.
    static let fewReflectors = 3
    var hasManyReflectors: Bool { reflectors.count > Self.fewReflectors }

    /// Whether the sidebar has the one that is shown, to pick another from, and not all of them.
    var sidebarHasSwitcher: Bool {
        switch reflectorsInSidebar {
        case .automatic: hasManyReflectors
        case .list: false
        case .switcher: true
        }
    }

    /// What to know of the reflectors other than the one shown, the most pressing first.
    enum Elsewhere: Equatable {
        case prompts(at: Int)
        case notConnected(Int)
        case nothing
    }

    var elsewhere: Elsewhere {
        let others = reflectors.filter { $0.id != selected.id }
        let asking = others.count { !$0.prompts.isEmpty }
        if asking > 0 { return .prompts(at: asking) }
        let away = others.count {
            if case .disconnected = $0.connection { true } else { $0.lastFailure != nil }
        }
        return away > 0 ? .notConnected(away) : .nothing
    }

    /// The name to say a reflector by, where there is more than one it could be.
    func label(of reflector: Reflector) -> String? {
        reflectors.count > 1 ? reflector.title : nil
    }

    /// What is said of something, with the reflector it is of before it. It is first because
    /// the end is what gets cut where there is little room.
    func labelled(_ text: String, of reflector: Reflector) -> String {
        label(of: reflector).map { "\($0) · \(text)" } ?? text
    }

    /// Whose a name is, and what that reflector knows it by. A name from an earlier run of the
    /// reflector is nobody's: there may be something else by that name in this one.
    private func find(_ name: String) -> (Reflector, String)? {
        let parts = name.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let reflector = reflectors.first(where: { $0.id == parts[0] }),
            reflector.run == parts[1]
        else { return nil }
        return (reflector, String(parts[2]))
    }

    private func answer(_ name: String, _ answer: PromptAnswer) {
        guard let (reflector, prompt) = find(name) else { return }
        reflector.answer(prompt: prompt, answer)
    }

    /// Adds a reflector and connects to it.
    func add(_ entry: ReflectorEntry) {
        let reflector = Reflector(entry, app: self, environment: environment)
        reflectors.append(reflector)
        storeReflectors()
        reflector.start()
    }

    /// Changes what the user calls a reflector, or where it is.
    func update(_ entry: ReflectorEntry) {
        guard let reflector = reflectors.first(where: { $0.id == entry.id }) else { return }
        reflector.update(entry)
        storeReflectors()
    }

    /// Leaves a reflector for good. The last one stays: with none there would be nothing to show.
    func remove(_ id: Reflector.ID) {
        guard reflectors.count > 1, let index = reflectors.firstIndex(where: { $0.id == id }) else { return }
        let reflector = reflectors[index]
        reflector.disconnect()
        takeBackAll(of: reflector)
        reflectors.remove(at: index)
        if selectedID == id { selectedID = reflectors[0].id }
        storeReflectors()
    }

    private func storeReflectors() {
        guard keepsReflectors else { return }
        defaults.set(reflectors.map(\.entry.stored), forKey: Keys.reflectors)
    }

    /// Ends the connections for good, when the app quits.
    func disconnect() {
        for reflector in reflectors { reflector.disconnect() }
    }

    // MARK: - Starting at login

    func setStartsAtLogin(_ starts: Bool) {
        do {
            try environment.loginItem.set(starts)
            loginItemFailure = nil
            Log.actions.notice("Starting at login switched \(starts ? "on" : "off", privacy: .public)")
        } catch {
            loginItemFailure = error.localizedDescription
            Log.actions.error(
                "Starting at login couldn't be switched \(starts ? "on" : "off", privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
        }
        loginItem = environment.loginItem.state()
    }

    /// Reads what macOS has now. The user changes that in System Settings, outside the app,
    /// so the views ask for this when they come to the front.
    func checkLoginItem() {
        loginItem = environment.loginItem.state()
        if loginItem == .on { loginItemFailure = nil }
    }

    func openLoginItemSettings() {
        environment.openSettings(LoginItem.settings)
    }

    // MARK: - Live Activities

    /// Reads whether macOS shows the app's Live Activities now. The user changes that in
    /// System Settings, outside the app, so the views ask for this when they come to the front.
    func checkLiveActivities() {
        liveActivityTrouble = activities?.trouble
        if liveActivityTrouble != nil { liveActivityFailure = nil }
    }

    /// A link the app was asked to open: an answer from a button of a Live Activity, if it
    /// carries this run's token and names a prompt that waits. Anything else is nobody's answer.
    /// - Returns: whether it was an answer.
    @discardableResult
    func open(_ url: URL) -> Bool {
        if let notice = PromptActivityLink.notice(in: url) {
            guard notice.token == activityToken else {
                Log.prompts.notice("A link about a notice that isn't this app's was left alone")
                return false
            }
            if notice.shows {
                show(notice: notice.name)
                // The app comes to the front for this one: it is no answer made in passing.
                return false
            }
            dismiss(notice: notice.name)
            return true
        }
        guard let answer = PromptActivityLink.answer(in: url), answer.token == activityToken,
            waitingPrompts.contains(where: { $0.id == answer.prompt })
        else {
            // Worth a line: it is either a prompt answered twice, or something trying its luck.
            Log.prompts.notice("A link that is no answer to a prompt that waits was left alone")
            return false
        }
        Log.prompts.info("Prompt \(answer.prompt, privacy: .public) is answered from its Live Activity")
        self.answer(answer.prompt, answer.allows ? .allow : .deny)
        return true
    }

    // MARK: - Notifications

    private func askToNotify() {
        notifier?.requestAuthorization { [weak self] in
            Task { @MainActor in self?.checkNotificationPermission() }
        }
    }

    /// Reads what macOS allows now. The user changes that in System Settings, outside the
    /// app, so the views ask for this when they come to the front.
    func checkNotificationPermission() {
        guard let notifier else { return }
        Task {
            let permission = await notifier.permission()
            if permission != notificationPermission {
                Log.telling.notice("macOS has notifications \(String(describing: permission), privacy: .public)")
            }
            notificationPermission = permission
            if permission != .allowed { notificationFailure = nil }
        }
    }

    /// What is said of a key that was offered and that no identity has.
    static func notice(of key: UnknownKey) -> Notice {
        Notice(
            title: String(localized: "An unknown key was offered"),
            subtitle: key.fingerprint,
            body: String(localized: "As \(key.lastUser), from \(key.lastPeer)"), symbol: "key")
    }

    /// What is said of a request the access rules refused.
    static func notice(of refusal: AccessRefusal) -> Notice {
        // The reason first: where there is little room, the end is what gets cut.
        let why = RefusalRow.why(refusal)
        return Notice(
            title: String(localized: "\(RefusalRow.what(refusal)) for \(refusal.identity)"),
            subtitle: refusal.repository,
            body: String(localized: "\(why.prefix(1).uppercased() + why.dropFirst()), from \(refusal.lastPeer)"),
            symbol: "nosign")
    }

    /// The page of System Settings where the user allows the app's notifications.
    static var notificationSettings: URL {
        let app = Bundle.main.bundleIdentifier ?? ""
        return URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(app)")!
    }

    func openNotificationSettings() {
        environment.openSettings(Self.notificationSettings)
    }

    // MARK: - The editor

    /// Opens a file the way the user set. An app that was never chosen, or a command that
    /// was never written, leaves it to macOS.
    func openInEditor(_ path: String) {
        let file = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let done: EditorLauncher.Done = { [weak self] failure in
            if let failure { Log.actions.error("The editor couldn't open a file: \(failure, privacy: .public)") }
            self?.editorError = failure
        }
        Log.actions.info(
            "Opening \(file.path) in the editor, as \(String(describing: self.editorKind), privacy: .public)")
        switch editorKind {
        case .app where !editorApp.isEmpty:
            environment.editor.openInApp(file, URL(fileURLWithPath: editorApp), done)
        case .command:
            guard let line = EditorCommand.line(editorCommand, file: file.path) else { fallthrough }
            environment.editor.run(line, done)
        default:
            environment.editor.openWithSystem(file, done)
        }
    }

    // MARK: - The service

    /// What was done to the service, for the pane to show.
    nonisolated struct ServiceReport: Sendable, Equatable {
        var said: String
        var failed: Bool
    }

    /// Looks at the service anew: launchd and the files are outside the app, and change there.
    func refreshService() async {
        let host = environment.service
        let state = await host.state()
        // What Settings name goes before what is found.
        let chosenProgram = Self.path(serviceProgramChoice)
        let program: String? = if let chosenProgram { chosenProgram } else { await host.findProgram() }
        var configFile = Self.path(serviceConfigChoice).map(ServiceHost.configFile(at:))
        // Never that of a remote reflector, which is a file on another machine.
        if configFile == nil, let running = serviceReflector?.state?.settings.configFile, !running.isEmpty {
            configFile = running
        }
        if configFile == nil { configFile = state.agent?.configFile }
        if configFile == nil, let program { configFile = await host.configFile(of: program) }
        // Only what changed: the pane is drawn anew when these are set.
        if service != state { service = state }
        if serviceProgram != program { serviceProgram = program }
        if serviceConfigFile != configFile { serviceConfigFile = configFile }
    }

    /// A path as the user wrote it in Settings, with `~` for the home folder; `nil` if none.
    private static func path(_ written: String) -> String? {
        let written = written.trimmingCharacters(in: .whitespaces)
        return written.isEmpty ? nil : (written as NSString).expandingTildeInPath
    }

    /// Installs the service, or installs it again with other sockets, and starts it.
    func installService(keepsSockets: Bool) {
        changeService(String(localized: "Installing the service")) { host, program, configFile in
            guard let program else { throw ServiceFailure.noProgram }
            return await host.install(with: program, configFile: configFile, keepsSockets: keepsSockets)
        }
    }

    func uninstallService() {
        changeService(String(localized: "Removing the service")) { host, program, _ in
            guard let program else { throw ServiceFailure.noProgram }
            return await host.uninstall(with: program)
        }
    }

    func restartService() {
        changeService(String(localized: "Restarting the reflector")) { host, _, _ in await host.restart() }
    }

    /// Turns the control socket on in the configuration file. The reflector reads that when
    /// it starts, so it is not on yet.
    func turnOnControlSocket() {
        guard !isChangingService, let configFile = serviceConfigFile else { return }
        let host = environment.service
        let program = serviceProgram
        isChangingService = true
        Task {
            do {
                if try await host.turnOnControlSocket(in: configFile, checkingWith: program) {
                    serviceReport = ServiceReport(
                        said: String(localized: "control_socket = true is now in \(configFile)."), failed: false)
                    Log.actions.notice("The control socket was turned on in the configuration")
                } else {
                    serviceReport = ServiceReport(
                        said: String(localized: "\(configFile) has the control socket on already."), failed: false)
                }
                controlSocketWaitsForRestart = true
            } catch {
                serviceReport = ServiceReport(said: error.localizedDescription, failed: true)
                Log.actions.error(
                    "The control socket couldn't be turned on: \(error.localizedDescription, privacy: .public)")
            }
            isChangingService = false
        }
    }

    func openServiceLog() {
        guard let log = service?.agent?.logFile else { return }
        environment.open(URL(fileURLWithPath: log))
    }

    /// Does one thing to the service at a time, says how it went, and looks at what there is
    /// after it.
    private func changeService(
        _ name: String,
        _ change:
            @escaping @Sendable (ServiceHost, _ program: String?, _ configFile: String?) async throws
            -> CommandResult
    ) {
        guard !isChangingService else { return }
        let host = environment.service
        let program = serviceProgram
        let configFile = serviceConfigFile
        isChangingService = true
        Log.actions.notice("\(name, privacy: .public)")
        Task {
            do {
                let result = try await change(host, program, configFile)
                let said = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                serviceReport = ServiceReport(
                    said: said.isEmpty && !result.succeeded
                        ? String(localized: "The command exited with status \(result.status).") : said,
                    failed: !result.succeeded)
                if result.succeeded {
                    controlSocketWaitsForRestart = false
                } else {
                    Log.actions.error("\(name, privacy: .public) failed: \(said, privacy: .public)")
                }
            } catch {
                serviceReport = ServiceReport(said: error.localizedDescription, failed: true)
            }
            await refreshService()
            isChangingService = false
            // The reflector is another one now, or gone: no waiting out the pause between tries.
            serviceReflector?.start()
        }
    }

    // MARK: - Telling the user

    /// A prompt that waits: it goes wherever the user asked for prompts.
    func tell(ofPrompt id: String, _ prompt: Prompt, of reflector: Reflector) {
        let waiting = WaitingPrompt(reflector: reflector, prompt: Named(id: id, value: prompt))
        if notifiesOfPrompts {
            notificationFailure = nil
            told.insert(waiting.id)
            notifier?.post(id: waiting.id, prompt: prompt, of: label(of: reflector), offering: notificationActions)
        }
        showLiveActivity(of: waiting)
    }

    /// Takes back what told of one thing, once that is over.
    func takeBack(_ name: String) {
        told.remove(name)
        notifier?.withdraw(id: name)
        activities?.end(id: name)
    }

    /// Takes back all that told of a reflector's, and of no other's.
    func takeBackAll(of reflector: Reflector) {
        notices.removeAll { $0.reflector == reflector.id }
        for name in told where name.hasPrefix("\(reflector.id)/") { takeBack(name) }
    }

    /// Takes back the notices of a reflector that has started anew: it knows nothing of them.
    func dropNotices(of reflector: Reflector) {
        for pending in notices where pending.reflector == reflector.id { dismiss(notice: pending.id) }
    }

    /// Ends the Live Activities before the app quits. Their buttons would answer nothing after.
    /// - Returns: what to wait for, if there may be any.
    func endLiveActivities() -> Task<Void, Never>? {
        told.isEmpty ? nil : activities?.endAll()
    }

    /// Something new the user may want to hear of: it goes wherever they asked for it.
    func tell(_ notice: Notice, _ kind: NoticeKind, name: String, of reflector: Reflector) {
        var notice = notice
        notice.body = labelled(notice.body, of: reflector)
        notice.reflector = label(of: reflector)
        let pending = PendingNotice(
            id: reflector.name(of: name), reflector: reflector.id, notice: notice, kind: kind)
        notices.insert(pending, at: 0)
        for dropped in notices.dropFirst(Self.noticeLimit) { activities?.end(id: dropped.id) }
        notices = Array(notices.prefix(Self.noticeLimit))
        if choices(for: kind).notifies {
            told.insert(pending.id)
            notifier?.post(id: pending.id, notice: pending.notice)
        }
        showLiveActivity(of: pending)
    }

    private func showLiveActivity(of pending: PendingNotice) {
        let choices = choices(for: pending.kind)
        guard choices.asLiveActivity, let activities, activities.trouble == nil else { return }
        liveActivityFailure = nil
        // Like a notification, it goes by itself after a while, if the user wants that. Only
        // the Live Activity: what it was about stays in the app, and in the panel.
        if choices.liveActivitySeconds > 0 {
            let timer = environment.timer
            Task {
                await timer(.seconds(choices.liveActivitySeconds))
                activities.end(id: pending.id)
            }
        }
        told.insert(pending.id)
        activities.show(id: pending.id, notice: pending.notice, token: activityToken) { [weak self] failure in
            Log.telling.error("No Live Activity for \(pending.id, privacy: .public): \(failure, privacy: .public)")
            Task { @MainActor in
                self?.liveActivityFailure = failure
                self?.checkLiveActivities()
            }
        }
    }

    private func showLiveActivity(of waiting: WaitingPrompt) {
        guard showsLiveActivity, let activities, activities.trouble == nil else { return }
        liveActivityFailure = nil
        let id = waiting.id
        told.insert(id)
        activities.show(
            id: id, prompt: waiting.prompt.value, of: label(of: waiting.reflector), token: activityToken
        ) { [weak self] failure in
            Log.telling.error(
                "No Live Activity for prompt \(id, privacy: .public): \(failure, privacy: .public)")
            Task { @MainActor in
                self?.liveActivityFailure = failure
                self?.checkLiveActivities()
            }
        }
    }
}
