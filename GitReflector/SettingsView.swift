import AppKit
import ReflectorKit
import SwiftUI
import UniformTypeIdentifiers

/// The settings, a tab for each thing they are about.
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
            Tab("Reflectors", systemImage: "point.3.connected.trianglepath.dotted") { ConnectionSettings() }
            Tab("Prompts", systemImage: "hand.raised") { PromptSettings() }
            Tab("Unknown Keys", systemImage: "key") { NoticeSettings(kind: .unknownKeys) }
            Tab("Access Refusals", systemImage: "nosign") { NoticeSettings(kind: .refusals) }
            Tab("Editor", systemImage: "pencil.and.outline") { EditorSettings() }
            Tab("Service", systemImage: "gearshape.2") { ServiceSettings() }
        }
        .frame(width: 560)
        .background(KeptOnScreen())
    }
}

/// Where the reflector is.
struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        SettingsPage {
            PaneSection {
                PaneToggle(
                    "Start at login",
                    isOn: Binding(get: { model.startsAtLogin }, set: { model.setStartsAtLogin($0) })
                )
                LoginItemTrouble().paneRowPadding()
            } footer: {
                PaneNote("Started at login, the app is in the menu bar and opens no window.")
            }

        }
        .onAppear {
            model.checkLoginItem()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.checkLoginItem()
        }
    }
}

/// How the user is told of unknown keys, or of access refusals: the same choices for each.
struct NoticeSettings: View {
    @Environment(AppModel.self) private var model
    var kind: NoticeKind

    private var choices: Binding<NoticeChoices> {
        Binding(
            get: { model.choices(for: kind) },
            set: { if kind == .unknownKeys { model.unknownKeyNotices = $0 } else { model.refusalNotices = $0 } })
    }

    var body: some View {
        let choices = choices
        SettingsPage {
            PaneSection {
                PaneToggle(
                    kind == .unknownKeys ? "Notify of unknown keys" : "Notify of access refusals",
                    isOn: choices.notifies)
                if choices.wrappedValue.notifies, model.notificationPermission == .denied {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("macOS has notifications turned off for Git Reflector", systemImage: "bell.slash.fill")
                            .foregroundStyle(.orange)
                        Button("Open Notification Settings…") { model.openNotificationSettings() }
                    }
                    .accessibilityElement(children: .contain)
                    .paneRowPadding()
                }
            } footer: {
                PaneNote(
                    "Once for each, not every time it comes again. Click the notification to see it in the app.")
            }

            PaneSection {
                PaneToggle("Show in the panel", isOn: choices.inPanel)
            } footer: {
                PaneNote(
                    "With a button to show it in the app and one to dismiss it. The panel is where Prompts puts it.")
            }

            PaneSection {
                PaneToggle("Show as a Live Activity", isOn: choices.asLiveActivity)
                    .disabled(model.liveActivityTrouble == .needsNewerSystem)
                PanePicker("It goes away after", selection: choices.liveActivitySeconds) {
                    Text("10 seconds").tag(10)
                    Text("30 seconds").tag(30)
                    Text("1 minute").tag(60)
                    Text("5 minutes").tag(300)
                    Text("Only when dismissed").tag(0)
                }
                .disabled(!choices.wrappedValue.asLiveActivity)
                if model.liveActivityTrouble == .needsNewerSystem {
                    Label(
                        "Live Activities of apps need macOS 27.3 or later", systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.secondary)
                    .paneRowPadding()
                } else if model.liveActivityTrouble == .turnedOff, choices.wrappedValue.asLiveActivity {
                    Label(
                        "macOS has Live Activities turned off for Git Reflector",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)
                    .paneRowPadding()
                }
            } footer: {
                PaneNote("By the menu bar, with the same two buttons. What it was about stays in the app.")
            }
        }
        .onAppear {
            model.checkNotificationPermission()
            model.checkLiveActivities()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.checkNotificationPermission()
            model.checkLiveActivities()
        }
    }
}

/// Says so when the app won't start at login though it is to. It shows nothing while all is well.
struct LoginItemTrouble: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.loginItem == .needsApproval {
            VStack(alignment: .leading, spacing: 6) {
                Label("macOS waits for you to allow it", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Button("Open Login Items Settings…") { model.openLoginItemSettings() }
            }
            .accessibilityElement(children: .contain)
        } else if let failure = model.loginItemFailure {
            VStack(alignment: .leading, spacing: 6) {
                Label("Starting at login couldn't be switched", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(failure)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .contain)
        }
    }
}

/// The reflectors the app connects to, all at once, and where the one picked among them is: at a
/// socket on this Mac, or one that ssh reaches. What is written takes effect with
/// Connect, and not with every letter.
struct ConnectionSettings: View {
    @Environment(AppModel.self) private var model
    /// The one whose settings show, or `nil` for one that is yet to be added.
    @State private var edited: Reflector.ID?
    @State private var asksToRemove = false
    @State private var isRemote = false
    @State private var name = ""
    @State private var socketPath = ""
    @State private var destination = ""
    @State private var remoteSocketPath = ""

    private var reflector: Reflector? { model.reflectors.first { $0.id == edited } }

    private var written: ReflectorEntry {
        func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespaces) }
        let place: ReflectorPlace =
            isRemote
            ? .overSSH(RemoteReflector(destination: trimmed(destination), socketPath: trimmed(remoteSocketPath)))
            : .here(at: trimmed(socketPath))
        var entry = ReflectorEntry(name: trimmed(name), place: place)
        if let edited { entry.id = edited }
        return entry
    }

    private var isComplete: Bool {
        !(isRemote ? destination : socketPath).trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Connected to twice, a reflector would have every one of its prompts shown twice.
    private var isThereAlready: Bool {
        isComplete && model.reflectors.contains { $0.id != edited && $0.entry.place == written.place }
    }

    private var canApply: Bool { isComplete && !isThereAlready && written != reflector?.entry }

    var body: some View {
        @Bindable var model = model
        SettingsPage {
            PaneSection {
                list
                HStack {
                    if edited == nil {
                        Text("New reflector").foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel") { edit(model.selected) }
                    } else {
                        Spacer()
                        Button("Add Reflector…") { edit(nil) }
                    }
                }
                .paneRowPadding()
                // With one the sidebar has nothing to pick from.
                if model.reflectors.count > 1 {
                    PanePicker("In the sidebar", selection: $model.reflectorsInSidebar) {
                        Text("Automatic").tag(ReflectorsInSidebar.automatic)
                        Text("A list").tag(ReflectorsInSidebar.list)
                        Text("A switcher").tag(ReflectorsInSidebar.switcher)
                    }
                }
            } footer: {
                if model.reflectors.count > 1 {
                    PaneNote("The app is connected to all of them at once, and tells you of the prompts of each.")
                } else {
                    PaneNote("The app can be connected to several at once.")
                }
            }

            PaneSection {
                field("Name", text: $name, prompt: Text(verbatim: isComplete ? unnamed : ""), isCode: false)
                PanePicker("Reflector", selection: $isRemote) {
                    Text("Local socket").tag(false)
                    Text("Over SSH").tag(true)
                }
                if isRemote {
                    field("SSH destination", text: $destination, prompt: Text("user@host"))
                    field(
                        "Control socket there", text: $remoteSocketPath, prompt: Text("Where git-reflector puts it"))
                } else {
                    field("Control socket", text: $socketPath, prompt: Text(verbatim: ""))
                }
                HStack {
                    if model.reflectors.count > 1, edited != nil {
                        Button("Remove…", role: .destructive) { asksToRemove = true }
                    }
                    if !isRemote {
                        Button("Use Default") {
                            socketPath = ControlClient.defaultSocketPath
                            if edited != nil { apply() }
                        }
                    }
                    Spacer()
                    Button(onlyRenames ? "Save" : "Connect", action: apply)
                        .disabled(!canApply)
                }
                .paneRowPadding()
            } footer: {
                if isThereAlready {
                    PaneNote("The app is connected to this reflector already.")
                } else if isRemote {
                    PaneNote(
                        "Connects as `ssh` does in Terminal, with your ssh configuration and keys, and forwards the reflector's `control_socket`. Log in as the user the reflector runs as. ssh has to know the host already, and to log in without asking for a password."
                    )
                } else {
                    PaneNote(
                        "The `control_socket` of the reflector's configuration. With `control_socket = true` it is at the default path."
                    )
                }
            }
        }
        .onAppear { edit(model.selected) }
        .confirmationDialog(
            "Remove \(reflector?.title ?? "") from the app?", isPresented: $asksToRemove
        ) {
            Button("Remove", role: .destructive) {
                guard let edited else { return }
                model.remove(edited)
                edit(model.selected)
            }
        } message: {
            Text("The reflector itself goes on running. The app no longer answers its prompts.")
        }
    }

    /// What the reflector is called with no name given.
    private var unnamed: String {
        var entry = written
        entry.name = ""
        return entry.title
    }

    private var onlyRenames: Bool {
        guard let reflector else { return false }
        return written.place == reflector.entry.place && written.name != reflector.entry.name
    }

    private static let rowHeight: CGFloat = 34
    /// More reflectors than this scroll: the window has to leave room for the fields under them.
    private static let rowLimit = 5

    private var list: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.reflectors) { reflector in
                        row(reflector)
                        if reflector.id != model.reflectors.last?.id {
                            Divider().padding(.horizontal, PaneRowMetrics.inset)
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            // Half a row more says that there are more.
            .frame(
                height: model.reflectors.count > Self.rowLimit
                    ? (CGFloat(Self.rowLimit) + 0.5) * (Self.rowHeight + 1)
                    : CGFloat(model.reflectors.count) * (Self.rowHeight + 1) - 1
            )
            .onChange(of: edited, initial: true) { _, edited in
                if let edited { scroll.scrollTo(edited) }
            }
        }
    }

    private func row(_ reflector: Reflector) -> some View {
        Button {
            edit(reflector)
        } label: {
            HStack(spacing: 8) {
                ConnectionDot(connection: reflector.connection)
                Text(reflector.title)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                if reflector.title != reflector.location {
                    Text(reflector.location)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                if reflector.id == edited, model.reflectors.count > 1 {
                    Image(systemName: "checkmark").foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, PaneRowMetrics.inset)
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(reflector.id == edited ? .isSelected : [])
    }

    private func field(_ title: LocalizedStringKey, text: Binding<String>, prompt: Text, isCode: Bool = true)
        -> some View
    {
        PaneRow(title) {
            TextField(title, text: text, prompt: prompt)
                .labelsHidden()
                .accessibilityLabel(title)
                .textFieldStyle(.plain)
                .font(isCode ? .body.monospaced() : .body)
                .multilineTextAlignment(.trailing)
                .onSubmit(apply)
        }
    }

    /// Fills the fields with what a reflector has, or for a new one with nothing.
    private func edit(_ reflector: Reflector?) {
        edited = reflector?.id
        name = reflector?.entry.name ?? ""
        socketPath = reflector?.socketPath ?? (reflector == nil ? "" : ControlClient.defaultSocketPath)
        destination = reflector?.remote?.destination ?? ""
        remoteSocketPath = reflector?.remote?.socketPath ?? ""
        // The first is mostly the one on this Mac, and one that is added is somewhere else.
        isRemote = reflector.map { $0.remote != nil } ?? true
    }

    private func apply() {
        guard canApply else { return }
        let entry = written
        if edited == nil {
            model.add(entry)
            edited = entry.id
        } else {
            model.update(entry)
        }
    }
}

/// Whether the app answers prompts, and what tells the user of one besides its window and
/// its item in the menu bar.
struct PromptSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        SettingsPage {
            PaneSection {
                PaneToggle("Answer prompts", isOn: $model.answersPrompts)
            } footer: {
                PaneNote("Without a client that answers, a request that needs confirming is refused at once.")
            }

            PaneSection {
                PaneToggle("Notify of prompts", isOn: $model.notifiesOfPrompts)
                    .disabled(!model.answersPrompts)
                PanePicker("A notification offers", selection: $model.notificationActions) {
                    Text("Allow and Deny, in a menu").tag(PromptActions.allowAndDeny)
                    Text("Allow, as a button").tag(PromptActions.allowOnly)
                }
                .disabled(!model.answersPrompts || !model.notifiesOfPrompts)
                NotificationTrouble().paneRowPadding()
            } footer: {
                PaneNote(
                    "macOS shows two actions as a menu named Options, and no notification while the screen is shared or in a Focus."
                )
            }

            PaneSection {
                PaneToggle("Show prompts in a panel", isOn: $model.showsPromptPanel)
                    .disabled(!model.answersPrompts)
                PanePicker("The panel shows", selection: $model.promptPanelPlace) {
                    Text("At the top right").tag(PromptPanelPlace.topRight)
                    Text("At the top, in the middle").tag(PromptPanelPlace.topCenter)
                    Text("At the bottom right").tag(PromptPanelPlace.bottomRight)
                }
                .disabled(!model.usesPromptPanel)
            } footer: {
                PaneNote(
                    "The app's own, with a button for each answer, over other windows until the prompt is answered.")
            }

            PaneSection {
                PaneToggle("Show prompts as Live Activities", isOn: $model.showsLiveActivity)
                    .disabled(!model.answersPrompts || model.liveActivityTrouble == .needsNewerSystem)
                LiveActivityTrouble.Note().paneRowPadding()
            } footer: {
                PaneNote(
                    "By the menu bar, with a button for each answer, the way macOS shows what an app is in the middle of."
                )
            }
        }
        .onAppear {
            model.checkNotificationPermission()
            model.checkLiveActivities()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.checkNotificationPermission()
            model.checkLiveActivities()
        }
    }
}

extension LiveActivityTrouble {
    /// Says so when prompts won't show as Live Activities. It shows nothing while all is well.
    struct Note: View {
        @Environment(AppModel.self) private var model

        var body: some View {
            if model.liveActivityTrouble == .needsNewerSystem {
                Label("Live Activities of apps need macOS 27.3 or later", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.secondary)
            } else if model.liveActivityTrouble == .turnedOff, model.showsLiveActivity {
                Label(
                    "macOS has Live Activities turned off for Git Reflector",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .foregroundStyle(.orange)
            } else if let failure = model.liveActivityFailure, model.showsLiveActivity {
                VStack(alignment: .leading, spacing: 6) {
                    Label(
                        "The last prompt's Live Activity couldn't be started",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)
                    Text(failure)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .contain)
            }
        }
    }
}

/// What "Open in Editor" opens a file with.
struct EditorSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        SettingsPage {
            PaneSection {
                PanePicker("Open files with", selection: $model.editorKind) {
                    Text("The app macOS picks").tag(EditorKind.system)
                    Text("An app I choose").tag(EditorKind.app)
                    Text("A command").tag(EditorKind.command)
                }
                switch model.editorKind {
                case .system:
                    EmptyView()
                case .app:
                    PaneRow("App") {
                        Text(
                            model.editorApp.isEmpty
                                ? "None chosen" : FileManager.default.displayName(atPath: model.editorApp)
                        )
                        .foregroundStyle(model.editorApp.isEmpty ? .secondary : .primary)
                        .help(model.editorApp)
                        Button("Choose…", action: chooseEditor)
                    }
                case .command:
                    PaneRow("Command") {
                        TextField("Command", text: $model.editorCommand, prompt: Text("code {file}"))
                            .labelsHidden()
                            .accessibilityLabel("Command")
                            .textFieldStyle(.plain)
                            .font(.body.monospaced())
                            .multilineTextAlignment(.trailing)
                    }
                }
            } footer: {
                switch model.editorKind {
                case .system:
                    PaneNote("\"Open in Editor\" opens the configuration file as a double click in Finder would.")
                case .app:
                    PaneNote(
                        "\"Open in Editor\" opens the configuration file in this app. Until one is chosen, macOS picks."
                    )
                case .command:
                    PaneNote(
                        "Runs in your login shell. `{file}` stands for the file's path, quoted as one word; without it the path goes at the end."
                    )
                }
            }
        }
    }

    /// Where to look for an app: where the one that is chosen is, or with the others.
    static func folderOfApps(for chosen: String) -> URL {
        chosen.isEmpty
            ? URL(fileURLWithPath: "/Applications") : URL(fileURLWithPath: chosen).deletingLastPathComponent()
    }

    private func chooseEditor() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.directoryURL = Self.folderOfApps(for: model.editorApp)
        panel.prompt = "Choose"
        panel.message = String(localized: "The app to open the reflector's configuration file in")
        if panel.runModal() == .OK, let app = panel.url {
            model.editorApp = app.path
        }
    }
}

/// Which git-reflector the Service pane runs, and which configuration it installs the service
/// with, where those aren't the ones that are found.
struct ServiceSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        SettingsPage {
            PaneSection {
                PaneRow("git-reflector") {
                    TextField("git-reflector", text: $model.serviceProgramChoice, prompt: Text("The one that is found"))
                        .labelsHidden()
                        .accessibilityLabel("git-reflector")
                        .textFieldStyle(.plain)
                        .font(.body.monospaced())
                        .multilineTextAlignment(.trailing)
                    Button("Choose…") {
                        choose(
                            String(localized: "The git-reflector to manage the service with"), folders: false,
                            from: model.serviceProgramChoice
                        ) { model.serviceProgramChoice = $0 }
                    }
                    .accessibilityIdentifier("choose-program")
                }
                PaneRow("Configuration") {
                    TextField(
                        "Configuration", text: $model.serviceConfigChoice, prompt: Text("The one git-reflector finds")
                    )
                    .labelsHidden()
                    .accessibilityLabel("Configuration")
                    .textFieldStyle(.plain)
                    .font(.body.monospaced())
                    .multilineTextAlignment(.trailing)
                    Button("Choose…") {
                        choose(
                            String(localized: "The reflector's configuration file, or the folder it is in"),
                            folders: true, from: model.serviceConfigChoice
                        ) { model.serviceConfigChoice = $0 }
                    }
                    .accessibilityIdentifier("choose-config")
                }
            } footer: {
                PaneNote(
                    "Left empty, the Service pane runs the git-reflector the service has, or the one on the `PATH` of your login shell, and the service runs with the configuration git-reflector finds by itself. A configuration is a file, or the folder one is in."
                )
            }
        }
    }

    private func choose(_ message: String, folders: Bool, from current: String, then take: (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = folders
        panel.allowsMultipleSelection = false
        // A configuration is often in a folder whose name starts with a dot.
        panel.showsHiddenFiles = true
        if !current.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: (current as NSString).expandingTildeInPath)
                .deletingLastPathComponent()
        }
        panel.prompt = "Choose"
        panel.message = message
        if panel.runModal() == .OK, let chosen = panel.url { take(chosen.path) }
    }
}

/// Says so when prompts won't reach the user as notifications, and where to change that.
/// It shows nothing while all is well.
struct NotificationTrouble: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.promptsGoUnnoticed {
            VStack(alignment: .leading, spacing: 6) {
                Label("macOS has notifications turned off for Git Reflector", systemImage: "bell.slash.fill")
                    .foregroundStyle(.orange)
                Text("Prompts show in the app and in the menu bar only. A prompt nobody answers in time is refused.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Notification Settings…") { model.openNotificationSettings() }
            }
            .accessibilityElement(children: .contain)
        } else if let failure = model.notificationFailure, model.notifiesOfPrompts {
            VStack(alignment: .leading, spacing: 6) {
                Label("The last prompt's notification couldn't be shown", systemImage: "bell.badge.slash.fill")
                    .foregroundStyle(.orange)
                Text(failure)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .contain)
        }
    }
}

/// Keeps the window it is in on the screen as the window grows. A tab taller than the one
/// before it grows the window downwards, which on a small screen is under the Dock: the window
/// moves up by as much as it takes, and no further than the top.
struct KeptOnScreen: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Watcher() }
    func updateNSView(_ view: NSView, context: Context) {}

    /// Where a window of a frame goes to be on a screen whose visible part is given.
    nonisolated static func place(_ frame: CGRect, within visible: CGRect) -> CGRect {
        var frame = frame
        if frame.minY < visible.minY { frame.origin.y = visible.minY }
        if frame.maxY > visible.maxY { frame.origin.y = visible.maxY - frame.height }
        return frame
    }

    private final class Watcher: NSView {
        private var observer: (any NSObjectProtocol)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification, object: window, queue: .main
            ) { [weak window] _ in
                MainActor.assumeIsolated {
                    guard let window, let visible = window.screen?.visibleFrame else { return }
                    let placed = KeptOnScreen.place(window.frame, within: visible)
                    if placed != window.frame { window.setFrame(placed, display: true) }
                }
            }
        }
    }
}
