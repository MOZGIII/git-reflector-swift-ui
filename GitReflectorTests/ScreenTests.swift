import AppKit
import ReflectorKit
import SwiftUI
import Testing

@testable import GitReflector

/// What the screens say, and what their buttons do.
@Suite(.serialized) struct Screens {
    private func show(_ view: some View, of model: AppModel) -> Screen {
        Screen(view.environment(model).environment(model.selected))
    }

    // MARK: - The menu bar

    @Test func theMenuBarSaysWhatGoesOnAndAnswersAPrompt() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        let screen = show(MenuBarView(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "dev-box wants to fetch")
        for text in ["git@github.com:myorg/backend", "dev-box · push", "1 unknown key offered", "2 access refusals"] {
            #expect(screen.says(text), "\(text)")
        }
        #expect(!screen.says("reflectors connected"))
        try screen.press("Deny")
        try await eventually { harness.reflector.requests.contains("deny p1") }
        #expect(!harness.reflector.requests.contains("allow p1"))
        harness.reflector.send(Fixture.promptClosed("p1", revision: 2))
        try await eventually { !screen.says("wants to fetch") }
    }

    /// The button of a prompt answers that prompt's reflector, which both have a "p1".
    @Test func theMenuBarTellsTwoReflectorsApart() async throws {
        let harness = Harness()
        let model = try await several(2, in: harness)
        let screen = show(MenuBarView(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "Server 2")
        #expect(screen.says("Server 1"))
        // Two transfers of each are shown, under its name.
        #expect(screen.texts.filter { $0 == "dev-box · push" }.count == 2)
        // The buttons are in the order of the prompts, so it is known whose the first one is.
        let first = try #require(model.waitingPrompts.first)
        let isMain = first.reflector.id == model.reflectors[0].id
        let (asked, unasked) = isMain ? (harness.reflector, harness.other) : (harness.other, harness.reflector)
        try screen.press("Allow")
        try await eventually { asked.requests.contains("allow p1") }
        #expect(!unasked.requests.contains("allow p1"))
    }

    @Test func theMenuBarSumsManyUp() async throws {
        let harness = Harness()
        let model = try await several(5, in: harness)
        let screen = show(MenuBarView(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "5 of 5 reflectors connected")
        #expect(screen.says("and 1 more, in the app"))
        // Ten transfers, six of them shown, each with whose it is.
        #expect(screen.says("and 4 more"))
        #expect(screen.says(" · dev-box · push") || screen.says(" · ci-runner · fetch"))
        #expect(screen.says("5 unknown keys offered"))
        #expect(screen.says("10 access refusals"))

        harness.other.refuse(with: ControlError.notListening(socketPath: "/s"))
        harness.other.close(with: ControlError.notListening(socketPath: "/s"))
        try await screen.waits(for: "4 of 5 reflectors connected")
        #expect(screen.says("Not connected: Server 2"))
    }

    @Test func theMenuBarSaysThatThereIsNoReflector() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        harness.reflector.close(with: ControlError.notListening(socketPath: "/s"))
        try await eventually { !model.isConnected }
        let screen = show(MenuBarView(), of: model)
        defer { screen.close() }
        #expect(screen.has(button: "Open Git Reflector"))
        #expect(!screen.has(button: "Allow"))
        #expect(!screen.says("git@github.com:myorg/backend"))
    }

    // MARK: - Finding a reflector among many

    @Test func theSwitcherSaysWhatIsWantedElsewhere() async throws {
        let harness = Harness()
        let model = try await several(5, in: harness)
        let screen = show(ReflectorSwitcher { _ in }, of: model)
        defer { screen.close() }
        try await screen.waits(for: "Prompts at 4 others")
        #expect(screen.says("Server 1"))
        model.selectedID = "r3"
        try await screen.waits(for: "Server 3")
    }

    @Test func thePickerPicks() async throws {
        let harness = Harness()
        let model = try await several(5, in: harness)
        let picked = Box<String?>(nil)
        let screen = show(ReflectorPicker { picked.value = $0?.title }, of: model)
        defer { screen.close() }
        try await screen.waits(for: "Server 5")
        let row = try #require(screen.texts.first { $0.contains("Server 4") })
        try screen.press(row)
        #expect(picked.value == "Server 4")
    }

    @Test func aRowOfTheSidebarPicksItsReflector() async throws {
        let harness = Harness()
        let model = try await several(2, in: harness)
        let isPicked = Box(false)
        let screen = show(
            SidebarReflector(reflector: model.reflectors[1], isSelected: false) { isPicked.value = true }, of: model)
        defer { screen.close() }
        try await screen.waits(for: "Server 2")
        let row = try #require(screen.texts.first { $0.contains("Server 2") })
        try screen.press(row)
        #expect(isPicked.value)
    }

    // MARK: - The live panes

    @Test func thePromptsPaneAnswers() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        let screen = show(PromptsView(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "dev-box wants to fetch")
        #expect(screen.says("From 192.0.2.77:50123 · refused in"))
        try screen.press("Allow")
        try await eventually { harness.reflector.requests.contains("allow p1") }
        harness.reflector.send(Fixture.promptClosed("p1", revision: 2))
        try await screen.waits(for: "Nothing to confirm")
        #expect(screen.says("confirm = true"))
    }

    @Test func thePromptsPaneSaysThatNotificationsAreOff() async throws {
        let harness = Harness()
        harness.notifier.allows = .denied
        let model = try await harness.connectedModel()
        let screen = show(PromptsView(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "macOS has notifications turned off")
        try screen.press("Open Notification Settings…")
        #expect(harness.opened.value.contains { $0.hasPrefix("settings: ") })
    }

    @Test func thePromptsPaneSaysThatTheAppDoesntAnswer() async throws {
        let harness = Harness()
        harness.defaults.set(false, forKey: "answersPrompts")
        let model = try await harness.connectedModel()
        harness.reflector.send(Fixture.promptClosed("p1", revision: 2))
        let screen = show(PromptsView(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "This app doesn't answer prompts.")
    }

    @Test func theActivityPaneCutsATransferOffAndKeepsWhatEnded() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        let screen = show(ActivityView(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "git@github.com:myorg/backend")
        try screen.press("Terminate")
        try await eventually { harness.reflector.requests.contains { $0.hasPrefix("terminate t") } }
        harness.reflector.send(Fixture.transferEnded("t1", revision: 2))
        try await screen.waits(for: "Ended since the app started")
        #expect(screen.says("Finished"))
    }

    // MARK: - The commands to copy

    @Test func theCommandForAKeyWantsAnIdentity() async throws {
        let harness = Harness()
        let model = harness.model()
        let screen = show(AddKeyPopover(key: "ssh-ed25519 AAAA me@laptop", identities: ["ci"]), of: model)
        defer { screen.close() }
        try await screen.waits(for: "Add this key to an identity")
        #expect(screen.says("NAME"))
        #expect(!screen.isEnabled("Copy Command"))
    }

    @Test func theCommandForARefusalIsCopied() async throws {
        let kept = NSPasteboard.general.string(forType: .string)
        defer {
            NSPasteboard.general.clearContents()
            if let kept { NSPasteboard.general.setString(kept, forType: .string) }
        }
        let model = try await Harness().connectedModel()
        let refusals = model.accessRefusals.map(\.value)

        // One credential there is, and so it is the one.
        let unknown = try #require(refusals.first { $0.reason == .unknownRepository })
        let adding = show(AllowPopover(refusal: unknown, credentials: ["me"]), of: model)
        try await adding.waits(for: "Add a rule that allows this")
        try adding.press("Copy Command")
        try await adding.waits(for: "Copied")
        let command = Shell.allowCommand(
            identity: "ci-runner", repository: "git@github.com:myorg/secrets", credential: "me", push: false)
        #expect(NSPasteboard.general.string(forType: .string) == command)
        // Another command isn't the one that was copied.
        try adding.flip(0)
        try await adding.waits(for: "Copy Command")
        adding.close()

        let unsure = show(AllowPopover(refusal: unknown, credentials: ["me", "deploy"]), of: model)
        try await unsure.waits(for: "NAME")
        #expect(!unsure.isEnabled("Copy Command"))
        unsure.close()

        let notAllowed = try #require(refusals.first { $0.reason == .notAllowed })
        let changing = show(AllowPopover(refusal: notAllowed, credentials: []), of: model)
        defer { changing.close() }
        try await changing.waits(for: "Change its rule")
        #expect(changing.isEnabled("Copy Command"))
        #expect(!changing.says("Let it push too"))
    }

    // MARK: - No reflector

    @Test func saysWhyThereIsNoReflectorAndLeadsToTheService() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        harness.reflector.close(with: ControlError.notListening(socketPath: "/tmp/gone.sock"))
        try await eventually { !model.isConnected }
        let pane = Box<Pane?>(.activity)
        let screen = show(
            DisconnectedView(pane: Binding(get: { pane.value }, set: { pane.value = $0 })), of: model)
        defer { screen.close() }
        // Tried anew at once in a test, and the reason stays while a try isn't a long one.
        try await screen.waits(for: "/tmp/gone.sock")
        #expect(screen.says("control_socket = true"))
        try screen.press("Service…")
        #expect(pane.value == .service)
        let tries = harness.reflector.streams.count
        try screen.press("Try Again")
        try await eventually { harness.reflector.streams.count > tries }
        try await screen.waits(for: "Connecting…")
        #expect(screen.says("Waiting for the reflector at"))
    }

    // MARK: - The panel and the Live Activity

    @Test func thePanelCountsWhatItHasNoRoomFor() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        model.showsPromptPanel = true
        model.unknownKeyNotices.inPanel = true
        for number in 2...5 {
            harness.reflector.send(Fixture.promptOpened("p\(number)", revision: 2 * number - 2))
            harness.reflector.send(Fixture.unknownKeySeen("n\(number)", revision: 2 * number - 1))
        }
        try await eventually { model.panelNotices.count == 4 && model.waitingPrompts.count == 5 }
        let screen = show(PromptPanelView(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "and 2 more, in the app")
        #expect(screen.says("and 1 more of these, in the app"))
    }

    @Test func thePanelTellsTwoReflectorsApart() async throws {
        let harness = Harness()
        let model = try await several(2, in: harness)
        model.showsPromptPanel = true
        let screen = show(PromptPanelView(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "Server 2")
        #expect(screen.says("Server 1"))
        #expect(screen.texts.filter { $0 == "Allow" }.count == 2)
    }

    /// The buttons of a Live Activity are links: each is to say what it is labelled with, of
    /// its own prompt.
    @available(macOS 27.3, *)
    @Test(arguments: [("Allow", true), ("Deny", false)])
    func theLiveActivityAnswersAsItsButtonSays(button: String, allows: Bool) async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        let prompt = try #require(model.prompts.first)
        let name = model.selected.name(of: prompt.id)
        let opened = Box<URL?>(nil)
        let card = PromptActivityView(
            attributes: PromptActivityAttributes(
                prompt: name, identity: prompt.value.identity, verb: prompt.value.service.verb,
                repository: prompt.value.repository, peer: prompt.value.peer, reflector: "Server",
                token: model.activityToken),
            state: .init(expiresAt: .now + 60))
        let screen = Screen(
            card.environment(
                \.openURL,
                OpenURLAction {
                    opened.value = $0
                    return .handled
                }))
        defer { screen.close() }
        try await screen.waits(for: "dev-box wants to fetch")
        #expect(screen.says("Server · From 192.0.2.77:50123"))
        try screen.press(button)
        let link = try #require(opened.value)
        #expect(PromptActivityLink.answer(in: link)?.allows == allows)
        #expect(model.open(link))
        try await eventually { harness.reflector.requests.contains(allows ? "allow p1" : "deny p1") }
        #expect(!harness.reflector.requests.contains(allows ? "deny p1" : "allow p1"))
    }

    @available(macOS 27.3, *)
    @Test(arguments: [("Show", true), ("Dismiss", false)])
    func theLiveActivityOfANoticeDoesAsItsButtonSays(button: String, shows: Bool) async throws {
        let opened = Box<URL?>(nil)
        let card = NoticeActivityView(
            attributes: NoticeActivityAttributes(
                name: "main/key/k2", symbol: "key", title: "Unknown key", subtitle: "SHA256:abc", body: "From here",
                token: "secret"))
        let screen = Screen(
            card.environment(
                \.openURL,
                OpenURLAction {
                    opened.value = $0
                    return .handled
                }))
        defer { screen.close() }
        try await screen.waits(for: "SHA256:abc")
        try screen.press(button)
        let link = try #require(opened.value)
        let read = try #require(PromptActivityLink.notice(in: link))
        #expect(read.name == "main/key/k2")
        #expect(read.shows == shows)
        #expect(read.token == "secret")
    }

    // MARK: - The service

    @Test func theServicePaneInstalls() async throws {
        let harness = Harness()
        try Data("x = 1\n".utf8).write(to: harness.service.configFile)
        harness.defaults.set(harness.service.configFile.path, forKey: "serviceConfig")
        let model = harness.model()
        let screen = show(ServiceView(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "Not installed")
        #expect(screen.says(FakeService.program))
        #expect(screen.says("No reflector answers at"))
        try screen.flip(0)
        try screen.press("Install")
        try await screen.waits(for: "Running, as process")
        #expect(screen.has(button: "Restart"))
        #expect(harness.service.commands.contains { $0.contains("service install") })
    }

    @Test func theServicePaneRestarts() async throws {
        let harness = Harness()
        harness.service.install(running: false)
        let model = harness.model()
        let screen = show(ServiceView(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "Installed, not running")
        #expect(screen.has(button: "Uninstall…"))
        #expect(screen.says("/Users/me/Library/Logs/git-reflector.log"))
        try screen.press("Restart")
        try await eventually { !harness.service.commands.filter { $0.contains("kickstart") }.isEmpty }
    }

    @Test func theServicePaneSaysThatThereIsNoGitReflector() async throws {
        let harness = Harness()
        harness.service.inShell = nil
        let model = harness.model()
        let screen = show(ServiceView(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "git-reflector wasn't found")
        #expect(screen.says("Install git-reflector first"))
        #expect(!screen.isEnabled("Install"))
    }

    @Test func theServicePaneTurnsTheControlSocketOn() async throws {
        let harness = Harness()
        try Data("listen = \"127.0.0.1:2222\"\n".utf8).write(to: harness.service.configFile)
        let model = harness.model()
        let screen = show(ServiceView(), of: model)
        defer { screen.close() }
        try await screen.waits(for: harness.service.configFile.path)
        try screen.press("Turn On in the Configuration")
        try await screen.waits(for: "On in the configuration, from the next start")
        #expect(screen.says("control_socket = true is now in"))
        #expect(!screen.has(button: "Turn On in the Configuration"))
    }

    @Test func theServicePaneSaysThatTheReflectorAnswers() async throws {
        let model = try await Harness().connectedModel()
        let screen = show(ServiceView(), of: model)
        defer { screen.close() }
        try await screen.waits(for: "On, at ")
        #expect(!screen.has(button: "Turn On in the Configuration"))
    }

    // MARK: -

    /// Reflectors by the names "Server 1" and on, all connected: the second is `harness.other`.
    private func several(_ count: Int, in harness: Harness) async throws -> AppModel {
        harness.defaults.set(
            (1...count).map {
                ReflectorEntry(
                    id: "r\($0)", name: "Server \($0)",
                    place: .here(socketPath: $0 == 2 ? Harness.otherSocket : "/tmp/r\($0).sock"))
            }.map(\.stored), forKey: "reflectors")
        let model = harness.model()
        try await eventually {
            harness.reflector.streams.count == count - 1 && harness.other.streams.count == 1
        }
        harness.reflector.sendToAll(Fixture.snapshot())
        harness.other.sendToAll(Fixture.snapshot())
        try await eventually { model.reflectors.allSatisfy(\.isConnected) }
        return model
    }
}
