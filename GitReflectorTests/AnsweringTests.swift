import Foundation
import ReflectorKit
import Testing

@testable import GitReflector

/// That an answer goes to the prompt the user read, once, and that they hear of it when it doesn't.
@Suite struct Answering {
    private let refusal = ControlError.api(status: 500, code: "internal", message: "out of sorts")

    /// When a prompt goes, the next takes its place, and its button is under the pointer.
    @Test func aClickAsThePromptsMoveAnswersNothing() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        harness.reflector.send(Fixture.promptOpened("p2", revision: 2))
        try await eventually { model.waitingPrompts.count == 2 }

        harness.timePasses.value = false
        harness.reflector.send(Fixture.promptClosed("p1", revision: 3))
        try await eventually { model.waitingPrompts.count == 1 }
        let next = try #require(model.waitingPrompts.first)
        next.click(.allow)
        model.selected.click(.allow, onPrompt: "p2")
        try await Task.sleep(for: .milliseconds(50))
        #expect(!harness.reflector.requests.contains("allow p2"))
        #expect(!next.isAnswered)

        harness.timePasses.value = true
        next.click(.allow)
        try await eventually { harness.reflector.requests.contains("allow p2") }
    }

    /// The notices are in the panel with the prompts, and move them too.
    @Test func aClickAsANoticeComesAnswersNothing() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        #expect(model.promptsAreStill)
        harness.timePasses.value = false
        harness.reflector.send(Fixture.unknownKeySeen("k2", revision: 2))
        try await eventually { model.notices.count == 1 }
        #expect(!model.promptsAreStill)
    }

    @Test func aPromptIsAnsweredOnce() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        let prompt = try #require(model.waitingPrompts.first)
        prompt.click(.allow)
        #expect(prompt.isAnswered)
        prompt.click(.deny)
        harness.notifier.press(.deny, on: "p1")
        try await eventually { harness.reflector.requests.contains("allow p1") }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!harness.reflector.requests.contains("deny p1"))
        #expect(model.actionError == nil)
    }

    /// The reflector counts from one again when it starts: its "p1" is another request now.
    @Test func anOldNotificationAnswersNoPromptOfALaterRun() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        harness.reflector.close()
        try await eventually { harness.reflector.streams.count == 2 }
        harness.reflector.send(Fixture.snapshot(instance: "two"))
        try await eventually { model.isConnected }

        harness.notifier.press(.allow, on: "main/one/p1")
        #expect(!model.open(PromptActivityLink.url(prompt: "main/one/p1", allows: true, token: model.activityToken)))
        try await Task.sleep(for: .milliseconds(50))
        #expect(!harness.reflector.requests.contains("allow p1"))
        harness.notifier.press(.allow, on: "main/two/p1")
        try await eventually { harness.reflector.requests.contains("allow p1") }
    }

    /// The reflector has the prompt as seen, by this app: it is still this app's to tell of.
    @Test func aPromptThatStillWaitsAfterAReconnectionIsToldOfAgain() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        try await eventually { harness.notifier.events.contains("post p1") }
        harness.reflector.close()
        try await eventually { harness.reflector.streams.count == 2 }
        #expect(harness.notifier.events.last == "withdraw p1")

        guard case .snapshot(var content) = Fixture.snapshot(revision: 5) else { return }
        content.state.prompts["p1"]?.seen = true
        harness.reflector.send(.snapshot(content))
        try await eventually { model.isConnected }
        #expect(harness.notifier.events.last == "post p1")
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.reflector.requests == ["seen p1"])
    }

    /// Its keys and refusals are counted from one again too.
    @Test func noticesGoWithTheRunTheyAreOf() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        harness.reflector.send(Fixture.unknownKeySeen("k2", revision: 2))
        try await eventually { model.notices.count == 1 }
        harness.reflector.close()
        try await eventually { harness.reflector.streams.count == 2 }
        #expect(model.notices.count == 1)
        harness.reflector.send(Fixture.snapshot(instance: "two"))
        try await eventually { model.notices.isEmpty }
        harness.reflector.send(Fixture.unknownKeySeen("k2", revision: 2))
        try await eventually { model.notices.map(\.id) == ["main/two/key/k2"] }
    }

    @Test func anAnswerThatFailsIsToldOfWhereTheUserIs() async throws {
        let harness = Harness()
        harness.defaults.set(true, forKey: "showsPromptPanel")
        harness.mainWindowIsOpen.value = false
        let model = try await harness.connectedModel()
        try await eventually { harness.reflector.requests == ["seen p1"] }
        harness.reflector.refuse(with: refusal)
        harness.notifier.press(.allow, on: "p1")
        try await eventually { model.actionError != nil }
        #expect(
            model.actionError
                == "Your answer to dev-box for git@github.com:someone/their-lib didn't arrive. out of sorts")
        #expect(model.showsFailureInPanel)
        #expect(harness.notifier.notices.last?.body == model.actionError)
        // It can be answered again.
        #expect(model.waitingPrompts.first?.isAnswered == false)

        model.actionError = nil
        #expect(!model.showsFailureInPanel)
        #expect(harness.notifier.events.last == "withdraw failure")
    }

    @Test func aFailureIsLeftToTheMainWindowWhileThatIsOpen() async throws {
        let harness = Harness()
        harness.defaults.set(true, forKey: "showsPromptPanel")
        let model = try await harness.connectedModel()
        harness.reflector.refuse(with: refusal)
        model.answer(prompt: "p1", .allow)
        try await eventually { model.actionError != nil }
        #expect(!model.showsFailureInPanel)
        #expect(harness.notifier.notices.isEmpty)
        try await eventually { harness.timers.value == [AppModel.failureLasts] }
    }

    @Test func anOldFailureIsDropped() async throws {
        let harness = Harness()
        harness.mainWindowIsOpen.value = false
        harness.timersRunOut.value = true
        let model = try await harness.connectedModel()
        harness.reflector.refuse(with: refusal)
        model.answer(prompt: "p1", .allow)
        try await eventually { harness.notifier.events.last == "withdraw failure" }
        #expect(model.actionError == nil)
    }
}

@Suite struct ReflectorPlaces {
    /// The reflector of the service is known by its socket, however the user wrote the path.
    @Test func haveOneSpelling() {
        let harness = Harness()
        let home = NSHomeDirectory()
        harness.defaults.set(
            [
                ["id": "dev", "name": "", "socketPath": "/tmp/dev.sock"],
                ["id": "mine", "name": "", "socketPath": "~/.git-reflector/control.sock"],
            ], forKey: "reflectors")
        let model = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        #expect(model.reflectors[1].socketPath == home + "/.git-reflector/control.sock")
        if ControlClient.defaultSocketPath == home + "/.git-reflector/control.sock" {
            #expect(model.serviceReflector?.id == "mine")
        }
    }

    /// Return picks what was typed, and nothing while nothing is.
    @Test func arePickedByNameFirst() {
        let harness = Harness()
        harness.defaults.set(
            [
                ["id": "a", "name": "Server 13", "socketPath": "/tmp/gr-15ab.sock"],
                ["id": "b", "name": "Server 15", "socketPath": "/tmp/gr-cdef.sock"],
            ], forKey: "reflectors")
        let model = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        func picked(_ search: String) -> String? {
            ReflectorPicker.picked(by: search, among: model.reflectors)?.id
        }
        #expect(picked("15") == "b")
        #expect(picked("15ab") == "a")
        #expect(picked("server") == "a")
        #expect(picked(" ") == nil)
        #expect(picked("nobody") == nil)
        #expect(ReflectorPicker.matching("15", among: model.reflectors).map(\.id) == ["b", "a"])
    }

    /// The user has a popover open on a row, with something typed in it.
    @Test func aListHoldsItsOrderWhileAskedTo() {
        let items = ["c", "a", "b"].map { Named(id: $0, value: 0) }
        #expect(SteadyList<Int, Never>.order(items, as: nil).map(\.id) == ["c", "a", "b"])
        #expect(SteadyList<Int, Never>.order(items, as: ["b", "a", "gone"]).map(\.id) == ["b", "a", "c"])
    }

    @Test func anEditorIsLookedForWithTheOtherApps() {
        #expect(EditorSettings.folderOfApps(for: "").path == "/Applications")
        #expect(EditorSettings.folderOfApps(for: "/Users/me/Apps/Some Editor.app").path == "/Users/me/Apps")
    }

    /// Notices alone can have the panel to themselves, and it has a place then too.
    @Test func thePanelIsInUseForNoticesAlone() {
        let harness = Harness()
        let model = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        #expect(!model.usesPromptPanel)
        model.refusalNotices.inPanel = true
        #expect(model.usesPromptPanel)
        model.refusalNotices.inPanel = false
        model.showsPromptPanel = true
        #expect(model.usesPromptPanel)
        model.answersPrompts = false
        #expect(!model.usesPromptPanel)
    }
}
