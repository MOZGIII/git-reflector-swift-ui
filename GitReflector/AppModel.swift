import AppKit
import Foundation
import Observation
import ReflectorKit
import os

/// Something the state keeps under a name.
struct Named<Value>: Identifiable {
    let id: String
    let value: Value
}

/// A transfer that is over, kept for the list of recent ones. The reflector's state has only
/// those in progress, so these are what this app saw end while it ran.
struct EndedTransfer: Identifiable {
    let id: String
    let transfer: Transfer
    let relayed: RelayedBytes
    let ending: Ending
    let endedAt: Date
}

@Observable
final class AppModel {
    enum Connection: Equatable {
        case connecting
        case connected
        case disconnected(reason: String)
    }

    private(set) var connection = Connection.connecting
    /// Why the last try to connect came to nothing, until one works or the user asks for another.
    private(set) var lastFailure: String?
    /// The reflector's state, while connected.
    private(set) var live: LiveState?
    private(set) var recent: [EndedTransfer] = []
    /// What went wrong with the last thing asked of the reflector, for an alert.
    var actionError: String?
    /// What the reflector counted, as of when it was last asked, and why it couldn't be asked.
    private(set) var counts: ReflectorCounts?
    private(set) var metrics: Metrics?
    private(set) var metricsFailure: String?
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

    var socketPath: String {
        didSet {
            guard socketPath != oldValue else { return }
            defaults.set(socketPath, forKey: Keys.socketPath)
            start()
        }
    }

    /// The reflector on another machine that the app talks to over ssh, or `nil` for one on this
    /// Mac, at `socketPath`.
    var remote: RemoteReflector? {
        didSet {
            guard remote != oldValue else { return }
            defaults.set(remote != nil, forKey: Keys.connectsOverSSH)
            // Kept when the app goes back to this Mac, for the next time.
            if let remote {
                lastRemote = remote
                defaults.set(remote.destination, forKey: Keys.sshDestination)
                defaults.set(remote.socketPath, forKey: Keys.remoteSocketPath)
            }
            start()
        }
    }
    /// The remote reflector last connected to, for Settings to offer.
    private(set) var lastRemote: RemoteReflector

    /// Where the reflector is, for the user: its socket's path, or the machine it is on.
    var reflectorPlace: String { remote?.destination ?? socketPath }

    /// Whether this app tells the reflector it answers prompts. With no such client, a request
    /// that needs confirming is refused at once.
    var answersPrompts: Bool {
        didSet {
            guard answersPrompts != oldValue else { return }
            defaults.set(answersPrompts, forKey: Keys.answersPrompts)
            start()
        }
    }

    var notifiesOfPrompts: Bool {
        didSet {
            defaults.set(notifiesOfPrompts, forKey: Keys.notifiesOfPrompts)
            if notifiesOfPrompts { askToNotify() } else { notifier?.withdrawAll() }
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
        /// Its name among notifications: see `Notice.name(ofUnknownKey:)`.
        var id: String
        var notice: Notice
        var kind: NoticeKind
        var pane: Pane { kind == .unknownKeys ? .unknownKeys : .refusals }
    }

    /// The latest first. More than a screenful is of no use, so the oldest go.
    private(set) var notices: [PendingNotice] = []
    static let noticeLimit = 20

    /// Those of them the panel is to show.
    var panelNotices: [PendingNotice] {
        notices.filter { choices(for: $0.kind).inPanel }
    }

    /// The user is done with a notice: it leaves the panel, the Live Activities and the
    /// notifications.
    func dismiss(notice id: String) {
        notices.removeAll { $0.id == id }
        notifier?.withdraw(id: id)
        activities?.end(id: id)
    }

    /// Shows what a notice is about in the main window, and with that the notice is done.
    func show(notice id: String) {
        if let pending = notices.first(where: { $0.id == id }) {
            requestedPane = pending.pane
        } else if id.hasPrefix(Notice.name(ofUnknownKey: "")) {
            requestedPane = .unknownKeys
        } else if id.hasPrefix(Notice.name(ofRefusal: "")) {
            requestedPane = .refusals
        } else {
            return
        }
        dismiss(notice: id)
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
                    for prompt in prompts { showLiveActivity(of: prompt.id, prompt.value) }
                }
            } else {
                activities?.endAll()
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

    var promptPanelPlace: PromptPanelPlace {
        didSet { defaults.set(promptPanelPlace.rawValue, forKey: Keys.promptPanelPlace) }
    }

    /// There is something for the panel to show, and the user wants it shown.
    var promptPanelIsWanted: Bool {
        promptsShowInPanel || noticesShowInPanel
    }

    var promptsShowInPanel: Bool { answersPrompts && showsPromptPanel && !prompts.isEmpty }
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

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    /// The way to the remote reflector, while there is one.
    @ObservationIgnored private var tunnel: (any ReflectorTunnel)?
    @ObservationIgnored private var notifier: (any PromptNotifying)?
    @ObservationIgnored private var activities: (any PromptActivityShowing)?
    /// What an answer from a Live Activity has to carry. It is made up anew with every start,
    /// so nothing else on the Mac can know it.
    @ObservationIgnored let activityToken = UUID().uuidString
    /// How many times in a row the reflector's state didn't come.
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let environment: Environment

    private enum Keys {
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
        static let editorKind = "editorKind"
        static let editorApp = "editorApp"
        static let editorCommand = "editorCommand"
    }

    /// What the model reaches outside itself for, so that a test can put something else there.
    struct Environment {
        /// The client for the socket at a path.
        var client: (_ socketPath: String) -> any ControlAPI = {
            ControlClient(socketPath: ($0 as NSString).expandingTildeInPath)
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
        var editor = EditorLauncher.ofThisMac
        var service = ServiceHost.ofThisMac
        /// Opens a file as Finder would.
        var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
        var loginItem = LoginItem.ofThisApp
    }

    private static let recentLimit = 100

    /// How long to wait before connecting again, by how many times in a row it has failed. The
    /// first wait is short, for a reflector that restarts. The later ones are longer, and that
    /// matters with socket activation: there a connection is what starts the reflector, so one
    /// that can't start would be started over and over.
    static let retryDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(5)]

    /// How long to wait before logging in over ssh again. Longer than for a socket: a server may
    /// shut out whoever keeps failing to log in.
    static let sshRetryDelays: [Duration] = [.seconds(1), .seconds(5), .seconds(15), .seconds(30), .seconds(60)]

    init(defaults: UserDefaults = .standard, environment: Environment = Environment(), connects: Bool = true) {
        self.defaults = defaults
        self.environment = environment
        loginItem = environment.loginItem.state()
        socketPath = defaults.string(forKey: Keys.socketPath) ?? ControlClient.defaultSocketPath
        let lastRemote = RemoteReflector(
            destination: defaults.string(forKey: Keys.sshDestination) ?? "",
            socketPath: defaults.string(forKey: Keys.remoteSocketPath) ?? "")
        self.lastRemote = lastRemote
        remote = defaults.bool(forKey: Keys.connectsOverSSH) && !lastRemote.destination.isEmpty ? lastRemote : nil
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
        editorKind = defaults.string(forKey: Keys.editorKind).flatMap(EditorKind.init) ?? .system
        editorApp = defaults.string(forKey: Keys.editorApp) ?? ""
        editorCommand = defaults.string(forKey: Keys.editorCommand) ?? ""
        guard connects else { return }
        notifier = environment.notifier(
            { [weak self] id, answer in
                Task { @MainActor in self?.answer(prompt: id, answer) }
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
        start()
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
            prompts.contains(where: { $0.id == answer.prompt })
        else {
            // Worth a line: it is either a prompt answered twice, or something trying its luck.
            Log.prompts.notice("A link that is no answer to a prompt that waits was left alone")
            return false
        }
        Log.prompts.info("Prompt \(answer.prompt, privacy: .public) is answered from its Live Activity")
        self.answer(prompt: answer.prompt, answer.allows ? .allow : .deny)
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

    // MARK: - What the views show

    var state: ReflectorState? { live?.state }

    var transfers: [Named<Transfer>] {
        named(state?.transfers) { ($0.startedAt, $0.repository) < ($1.startedAt, $1.repository) }
    }

    var prompts: [Named<Prompt>] {
        named(state?.prompts) { $0.askedAt < $1.askedAt }
    }

    var unknownKeys: [Named<UnknownKey>] {
        named(state?.unknownKeys) { $0.lastSeen > $1.lastSeen }
    }

    /// What the access rules refused, the latest first.
    var accessRefusals: [Named<AccessRefusal>] {
        named(state?.accessRefusals) { $0.lastSeen > $1.lastSeen }
    }

    var isConnected: Bool { connection == .connected }

    /// What to ask of the reflector with. With a remote one that is through the tunnel, and never
    /// the reflector on this Mac in its place.
    private func client() throws -> any ControlAPI {
        guard let remote else { return environment.client(socketPath) }
        guard let tunnel, tunnel.isOpen else { throw TunnelFailure.ended(remote.destination, said: "") }
        return environment.client(tunnel.socketPath)
    }

    private func named<Value>(
        _ items: [String: Value]?, by areInOrder: (Value, Value) -> Bool
    ) -> [Named<Value>] {
        (items ?? [:])
            .sorted { areInOrder($0.value, $1.value) || (!areInOrder($1.value, $0.value) && $0.key < $1.key) }
            .map { Named(id: $0.key, value: $0.value) }
    }

    // MARK: - Acting on the reflector

    func terminate(transfer id: String) {
        perform("terminate transfer \(id)") { try await $0.terminateTransfer(id: id) }
    }

    func answer(prompt id: String, _ answer: PromptAnswer) {
        perform("\(answer.rawValue) prompt \(id)") { try await $0.answerPrompt(id: id, answer) }
    }

    func forget(unknownKey id: String) {
        perform("forget unknown key \(id)") { try await $0.forgetUnknownKey(id: id) }
    }

    func forget(accessRefusal id: String) {
        perform("forget access refusal \(id)") { try await $0.forgetAccessRefusal(id: id) }
    }

    /// Asks the reflector what it counted. What it said before stays if it can't say now.
    func refreshMetrics() async {
        do {
            let metrics = try await client().metrics()
            // Only what changed: a pane that shows these is drawn anew when they are set.
            if metrics != self.metrics {
                self.metrics = metrics
                counts = ReflectorCounts(metrics)
            }
            metricsFailure = nil
        } catch {
            metricsFailure = error.localizedDescription
            Log.connection.error("No metrics: \(error.localizedDescription, privacy: .public)")
        }
    }

    func reconnect() {
        start()
    }

    /// Ends the connection for good, when the app quits.
    func disconnect() {
        generation += 1
        task?.cancel()
        closeTunnel()
    }

    private func closeTunnel() {
        tunnel?.close()
        tunnel = nil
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
        // A remote reflector's is a file on another machine.
        if configFile == nil, remote == nil, let running = self.state?.settings.configFile, !running.isEmpty {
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
            reconnect()
        }
    }

    /// - Parameter name: what is done, for the log. It names things by the reflector's ids.
    private func perform(_ name: String, _ action: @escaping @Sendable (any ControlAPI) async throws -> Void) {
        // The reflector that is there now, whichever the app has gone to by the time this runs.
        let client = Result { try client() }
        Task {
            do {
                try await action(client.get())
                Log.actions.notice("Done: \(name, privacy: .public)")
            } catch {
                Log.actions.error("Couldn't \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                actionError = error.localizedDescription
            }
        }
    }

    // MARK: - Keeping in step

    private func start() {
        // Whatever notifications there are, they are of prompts of a connection that is over.
        notices.removeAll()
        notifier?.withdrawAll()
        activities?.endAll()
        task?.cancel()
        closeTunnel()
        failures = 0
        lastFailure = nil
        generation += 1
        let generation = generation
        task = Task { await run(generation: generation) }
    }

    /// Follows the reflector's state for as long as this is the current run, connecting again
    /// whenever the stream ends.
    private func run(generation: Int) async {
        while generation == self.generation {
            connection = .connecting
            Log.connection.info("Connecting to the reflector at \(self.reflectorPlace)")
            var reason = String(localized: "The reflector closed the connection.")
            do {
                try await openTunnel(generation: generation)
                let client = try client()
                for try await message in client.stream(answersPrompts: answersPrompts) {
                    guard generation == self.generation else { return }
                    try handle(message, client: client)
                }
            } catch is LiveState.RevisionGap {
                reason = String(localized: "Missed a change; asking for the state again.")
            } catch {
                reason = error.localizedDescription
            }
            guard generation == self.generation else { return }
            // Over ssh, all the client sees is a socket that closed: ssh knows why.
            if let trouble = tunnel?.takeTrouble() { reason = trouble }
            for prompt in (state?.prompts ?? [:]).keys {
                notifier?.withdraw(id: prompt)
                activities?.end(id: prompt)
            }
            live = nil
            Log.connection.error(
                "Not connected, after \(self.failures) failures in a row: \(reason, privacy: .public)")
            connection = .disconnected(reason: reason)
            lastFailure = reason
            // A tunnel that is still there is used again, and costs no login.
            let logsIn = remote != nil && tunnel?.isOpen != true
            let delays = logsIn ? Self.sshRetryDelays : Self.retryDelays
            let delay = delays[min(failures, delays.count - 1)]
            failures += 1
            await environment.pause(delay)
        }
    }

    /// Makes the way to a remote reflector, unless it is there already.
    private func openTunnel(generation: Int) async throws {
        guard let remote, tunnel?.isOpen != true else { return }
        closeTunnel()
        let opened = try await environment.openTunnel(remote)
        guard generation == self.generation else {
            opened.close()
            throw CancellationError()
        }
        tunnel = opened
    }

    private func handle(_ message: Message, client: any ControlAPI) throws {
        switch message {
        case .snapshot(let snapshot):
            if let live, live.instance != snapshot.instance { recent.removeAll() }
            live = LiveState(snapshot)
            Log.connection.notice(
                "Connected: instance \(snapshot.instance, privacy: .public), \(snapshot.state.prompts.count) prompts, \(snapshot.state.transfers.count) transfers"
            )
            connection = .connected
            failures = 0
            lastFailure = nil
            for (id, prompt) in snapshot.state.prompts where !prompt.seen {
                received(prompt: id, prompt, client: client)
            }

        case .change(let change, let revision):
            guard var updated = live else { return }
            switch change {
            case .transferEnded(let id, let relayed, let ending):
                if let transfer = updated.state.transfers[id] {
                    recent.insert(
                        EndedTransfer(
                            id: "\(updated.instance)/\(id)", transfer: transfer, relayed: relayed,
                            ending: ending, endedAt: environment.now()),
                        at: 0)
                    if recent.count > Self.recentLimit { recent.removeLast() }
                }
            case .promptOpened(let id, let prompt):
                received(prompt: id, prompt, client: client)
            case .promptClosed(let id, let outcome):
                Log.prompts.notice(
                    "Prompt \(id, privacy: .public) closed: \(String(describing: outcome), privacy: .public)")
                notifier?.withdraw(id: id)
                activities?.end(id: id)
            // Once for each: the same key offered again, or the same request refused again,
            // is the one the user was already told of.
            case .unknownKeySeen(let id, let key):
                if updated.state.unknownKeys[id] == nil {
                    tell(
                        PendingNotice(
                            id: Notice.name(ofUnknownKey: id), notice: Self.notice(of: key), kind: .unknownKeys),
                        notifying: notifiesOfUnknownKeys)
                }
            case .unknownKeyForgotten(let id):
                dismiss(notice: Notice.name(ofUnknownKey: id))
            case .accessRefusalSeen(let id, let refusal):
                if updated.state.accessRefusals[id] == nil {
                    tell(
                        PendingNotice(
                            id: Notice.name(ofRefusal: id), notice: Self.notice(of: refusal), kind: .refusals),
                        notifying: notifiesOfRefusals)
                }
            case .accessRefusalForgotten(let id):
                dismiss(notice: Notice.name(ofRefusal: id))
            default:
                break
            }
            try updated.apply(change, revision: revision)
            live = updated
        }
    }

    /// A prompt came in: the reflector is told so, or it gives up on the prompt within seconds.
    private func received(prompt id: String, _ prompt: Prompt, client: any ControlAPI) {
        guard answersPrompts else { return }
        Log.prompts.notice(
            "Prompt \(id, privacy: .public): \(prompt.identity) wants \(prompt.service.rawValue, privacy: .public) of \(prompt.repository) from \(prompt.peer)"
        )
        Task {
            do {
                try await client.markPromptSeen(id: id)
            } catch {
                // The reflector gives up on a prompt nobody says they saw.
                Log.prompts.error(
                    "Couldn't say prompt \(id, privacy: .public) was seen: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
        if notifiesOfPrompts {
            notificationFailure = nil
            notifier?.post(id: id, prompt: prompt, offering: notificationActions)
        }
        showLiveActivity(of: id, prompt)
    }

    /// Something new the user may want to hear of: it goes wherever they asked for it.
    private func tell(_ pending: PendingNotice, notifying: Bool) {
        notices.insert(pending, at: 0)
        for dropped in notices.dropFirst(Self.noticeLimit) { activities?.end(id: dropped.id) }
        notices = Array(notices.prefix(Self.noticeLimit))
        if notifying { notifier?.post(id: pending.id, notice: pending.notice) }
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
        activities.show(id: pending.id, notice: pending.notice, token: activityToken) { [weak self] failure in
            Log.telling.error("No Live Activity for \(pending.id, privacy: .public): \(failure, privacy: .public)")
            Task { @MainActor in
                self?.liveActivityFailure = failure
                self?.checkLiveActivities()
            }
        }
    }

    private func showLiveActivity(of id: String, _ prompt: Prompt) {
        guard showsLiveActivity, let activities, activities.trouble == nil else { return }
        liveActivityFailure = nil
        activities.show(id: id, prompt: prompt, token: activityToken) { [weak self] failure in
            Log.telling.error(
                "No Live Activity for prompt \(id, privacy: .public): \(failure, privacy: .public)")
            Task { @MainActor in
                self?.liveActivityFailure = failure
                self?.checkLiveActivities()
            }
        }
    }
}
