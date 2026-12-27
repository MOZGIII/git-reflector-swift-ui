import AppKit
import ReflectorKit
import SwiftUI
import Testing

@testable import GitReflector

/// What the tabs of Settings say when something is amiss, and what their buttons change.
@Suite(.serialized) struct SettingsScreens {
    private func show(_ view: some View, of model: AppModel) -> Screen {
        Screen(view.environment(model).environment(model.selected), size: CGSize(width: 560, height: 900))
    }

    // MARK: - General

    @Test func startsAtLoginOnceMacOSLetsIt() async throws {
        let harness = Harness()
        harness.loginItemNeedsApproval.value = true
        let model = harness.model()
        let screen = show(GeneralSettings(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "Start at login")
        #expect(!screen.says("macOS waits for you to allow it"))
        try screen.flip(0)
        try await screen.waits(for: "macOS waits for you to allow it")
        try screen.press("Open Login Items Settings…")
        #expect(harness.opened.value == ["settings: \(LoginItem.settings.absoluteString)"])
    }

    @Test func saysWhyItCouldntBeSwitched() async throws {
        let harness = Harness()
        harness.loginItemFailure.value = "Operation not permitted"
        let screen = show(GeneralSettings(), of: harness.model())
        defer { screen.close() }
        try screen.flip(0)
        try await screen.waits(for: "Starting at login couldn't be switched")
        #expect(screen.says("Operation not permitted"))
    }

    // MARK: - Reflectors

    private func twoReflectors(_ harness: Harness) -> AppModel {
        harness.defaults.set(
            [
                ReflectorEntry(id: "main", name: "Laptop", place: .here(socketPath: "/tmp/a.sock")),
                ReflectorEntry(
                    id: "other", name: "Server", place: .overSSH(RemoteReflector(destination: "me@server.example"))),
            ].map(\.stored), forKey: "reflectors")
        return harness.model()
    }

    @Test func showsTheReflectorThatIsClicked() async throws {
        let model = twoReflectors(Harness())
        let screen = show(ConnectionSettings(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "Control socket")
        #expect(screen.says("/tmp/a.sock"))
        #expect(!screen.says("Control socket there"))
        let row = try #require(screen.texts.first { $0.contains("Server") })
        try screen.press(row)
        try await screen.waits(for: "Control socket there")
        // The window goes on with the one it shows.
        #expect(model.selected.title == "Laptop")
        #expect(!screen.isEnabled("Connect"))
        #expect(!screen.has(button: "Use Default"))
    }

    @Test func addsNoneUntilItIsSaidWhere() async throws {
        let model = twoReflectors(Harness())
        let screen = show(ConnectionSettings(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "Laptop")
        try screen.press("Add Reflector…")
        try await screen.waits(for: "New reflector")
        #expect(!screen.isEnabled("Connect"))
        #expect(!screen.has(button: "Remove…"))
        try screen.press("Cancel")
        try await eventually { !screen.says("New reflector") }
        #expect(model.reflectors.count == 2)
    }

    @Test func goesBackToTheDefaultSocket() async throws {
        let model = twoReflectors(Harness())
        let screen = show(ConnectionSettings(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "/tmp/a.sock")
        try screen.press("Use Default")
        try await eventually { model.reflectors[0].socketPath == ControlClient.defaultSocketPath }
        #expect(model.reflectors[0].title == "Laptop")
    }

    // MARK: - Prompts

    @Test func saysThatPromptsGoUnnoticed() async throws {
        let harness = Harness()
        harness.notifier.allows = .denied
        let model = harness.model()
        let screen = show(PromptSettings(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "macOS has notifications turned off for Git Reflector")
        try screen.press("Open Notification Settings…")
        #expect(harness.opened.value.count == 1)
        // With no notifications wanted there is nothing amiss.
        try screen.flip(1)
        try await eventually { !screen.says("macOS has notifications turned off") }
        #expect(!model.notifiesOfPrompts)
    }

    @Test func saysWhyANotificationWasntShown() async throws {
        let harness = Harness()
        let model = harness.model()
        let screen = show(PromptSettings(), of: model)
        defer { screen.close() }
        harness.notifier.fail(with: "No room")
        try await screen.waits(for: "The last prompt's notification couldn't be shown")
        #expect(screen.says("No room"))
    }

    @Test func switchesWhatTellsOfPrompts() async throws {
        let harness = Harness()
        let model = harness.model()
        let screen = show(PromptSettings(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "Answer prompts")
        try screen.flip(2)
        #expect(model.showsPromptPanel)
        try screen.flip(3)
        #expect(model.showsLiveActivity)
        try screen.flip(0)
        #expect(!model.answersPrompts)
    }

    @Test func saysWhatKeepsLiveActivitiesAway() async throws {
        let harness = Harness()
        harness.defaults.set(true, forKey: "showsLiveActivity")
        harness.activities.trouble = .needsNewerSystem
        let old = show(PromptSettings(), of: harness.model())
        try await old.waits(for: "Live Activities of apps need macOS 27.3 or later")
        old.close()

        harness.activities.trouble = .turnedOff
        let off = show(PromptSettings(), of: harness.model())
        try await off.waits(for: "macOS has Live Activities turned off for Git Reflector")
        off.close()

        let failing = Harness()
        failing.defaults.set(true, forKey: "showsLiveActivity")
        failing.activities.fail(with: "Too many")
        let model = try await failing.connectedModel()
        let screen = show(PromptSettings(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "The last prompt's Live Activity couldn't be started")
        #expect(screen.says("Too many"))
    }

    // MARK: - Unknown keys and access refusals

    @Test(arguments: NoticeKind.allCases)
    func eachKindHasItsOwnChoices(kind: NoticeKind) async throws {
        let harness = Harness()
        harness.notifier.allows = .denied
        harness.activities.trouble = .turnedOff
        let model = harness.model()
        let others = NoticeKind.allCases.first { $0 != kind }!
        let before = model.choices(for: others)
        let screen = show(NoticeSettings(kind: kind), of: model)
        defer { screen.close() }
        try await screen.waits(for: "macOS has notifications turned off for Git Reflector")
        try screen.press("Open Notification Settings…")
        #expect(harness.opened.value.count == 1)
        try screen.flip(1)
        #expect(model.choices(for: kind).inPanel)
        try screen.flip(2)
        #expect(model.choices(for: kind).asLiveActivity)
        try await screen.waits(for: "macOS has Live Activities turned off for Git Reflector")
        try screen.flip(0)
        #expect(!model.choices(for: kind).notifies)
        #expect(model.choices(for: others) == before)
    }

    @Test func saysThatNoticesNeedANewerSystem() async throws {
        let harness = Harness()
        harness.activities.trouble = .needsNewerSystem
        let screen = show(NoticeSettings(kind: .refusals), of: harness.model())
        defer { screen.close() }
        try await screen.waits(for: "Live Activities of apps need macOS 27.3 or later")
    }

    // MARK: - Editor and service

    @Test func explainsEachWayToOpenAFile() async throws {
        let harness = Harness()
        let model = harness.model()
        let screen = show(EditorSettings(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "as a double click in Finder would")
        #expect(!screen.has(button: "Choose…"))
        model.editorKind = .app
        try await screen.waits(for: "None chosen")
        #expect(screen.has(button: "Choose…"))
        model.editorApp = "/System/Applications/TextEdit.app"
        try await screen.waits(for: "TextEdit")
        model.editorKind = .command
        try await screen.waits(for: "Runs in your login shell.")
        #expect(!screen.has(button: "Choose…"))
    }

    @Test func showsTheProgramAndTheConfigurationChosen() async throws {
        let harness = Harness()
        let model = harness.model()
        model.serviceProgramChoice = "/opt/other/git-reflector"
        model.serviceConfigChoice = "~/reflector"
        let screen = show(ServiceSettings(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "/opt/other/git-reflector")
        #expect(screen.says("~/reflector"))
    }

    // MARK: - Metrics

    @Test func saysWhyThereAreNoMetrics() async throws {
        let harness = Harness()
        harness.reflector.refuse(with: ControlError.api(status: 404, code: nil, message: "No such thing"))
        let model = harness.model()
        try await eventually { harness.reflector.streams.count == 1 }
        harness.reflector.send(Fixture.snapshot())
        try await eventually { model.isConnected }
        let screen = show(MetricsView(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "No metrics")
        #expect(screen.says("No such thing"))
    }

    @Test func saysWhenNothingIsCountedAndShowsWhatIs() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        let screen = show(MetricsView(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "Nothing counted")
        harness.reflector.metrics = Fixture.metrics
        await model.refreshMetrics()
        try await eventually { !screen.says("Nothing counted") }
        #expect(screen.says("alice"))
    }
}
