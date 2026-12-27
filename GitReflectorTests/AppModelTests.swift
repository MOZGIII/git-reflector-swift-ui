import Foundation
import ReflectorKit
import Testing

@testable import GitReflector

@Suite struct Connecting {
    @Test func showsTheStateOnceItComes() async throws {
        let harness = Harness()
        let model = harness.model()
        #expect(model.connection == .connecting)
        #expect(model.state == nil)

        try await eventually { harness.reflector.streams.count == 1 }
        harness.reflector.send(Fixture.snapshot())
        try await eventually { model.isConnected }

        #expect(model.transfers.map(\.id) == ["t1", "t2"])
        #expect(model.prompts.map(\.id) == ["p1"])
        #expect(model.unknownKeys.map(\.id) == ["k1"])
        // The latest refused first.
        #expect(model.accessRefusals.map(\.id) == ["r1", "r2"])
        #expect(model.state?.settings.identities.count == 2)
    }

    /// With socket activation the socket is there before the reflector is: the connection is
    /// taken, and the state comes when the reflector has started. That isn't a failure.
    @Test func waitsForAReflectorThatIsStillStarting() async throws {
        let harness = Harness()
        let model = harness.model()
        try await eventually { harness.reflector.streams.count == 1 }

        try await Task.sleep(for: .milliseconds(50))
        #expect(model.connection == .connecting)
        #expect(harness.pauses.value.isEmpty)
        #expect(harness.reflector.streams.count == 1)

        harness.reflector.send(Fixture.snapshot())
        try await eventually { model.isConnected }
    }

    @Test func saysWhyItIsNotConnected() async throws {
        let harness = Harness()
        let model = harness.model()
        try await eventually { harness.reflector.streams.count == 1 }
        harness.reflector.close(with: ControlError.notListening(socketPath: "/tmp/none.sock"))

        try await eventually { harness.reflector.streams.count == 2 }
        #expect(harness.pauses.value == [.milliseconds(500)])
        // The second try is under way, with what the first one came to gone from the screen.
        #expect(model.connection == .connecting)
        harness.reflector.close()
        try await eventually { harness.reflector.streams.count == 3 }
        #expect(model.state == nil)
    }

    @Test func keepsTheReasonWhileItWaitsToTryAgain() async throws {
        var harness = Harness()
        let gate = Box<CheckedContinuation<Void, Never>?>(nil)
        var environment = harness.environment
        environment.pause = { _ in await withCheckedContinuation { gate.value = $0 } }
        harness.now = .now
        let model = AppModel(defaults: harness.defaults, environment: environment)
        try await eventually { harness.reflector.streams.count == 1 }
        harness.reflector.close(with: ControlError.notListening(socketPath: "/tmp/none.sock"))

        try await eventually { gate.value != nil }
        #expect(model.connection == .disconnected(reason: "Nothing is listening on /tmp/none.sock."))
        gate.value?.resume()
        try await eventually { harness.reflector.streams.count == 2 }

        // The next try keeps the reason at hand, for a view that would rather not blink.
        #expect(model.connection == .connecting)
        #expect(model.lastFailure == "Nothing is listening on /tmp/none.sock.")
        harness.reflector.send(Fixture.snapshot())
        try await eventually { model.isConnected }
        #expect(model.lastFailure == nil)
    }

    /// A reflector that can't start is not to be started over and over, which is what a
    /// connection does with socket activation: the waits grow, up to a limit.
    @Test func waitsLongerEachTimeItFails() async throws {
        let harness = Harness()
        _ = harness.model()
        for attempt in 1...7 {
            try await eventually { harness.reflector.streams.count == attempt }
            harness.reflector.close()
        }
        try await eventually { harness.pauses.value.count == 7 }
        #expect(
            harness.pauses.value == [
                .milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(5), .seconds(5), .seconds(5),
            ])
    }

    @Test func comesBackQuicklyToAReflectorThatWasThere() async throws {
        let harness = Harness()
        let model = harness.model()
        for attempt in 1...3 {
            try await eventually { harness.reflector.streams.count == attempt }
            harness.reflector.close()
        }
        try await eventually { harness.reflector.streams.count == 4 }
        harness.reflector.send(Fixture.snapshot())
        try await eventually { model.isConnected }
        harness.reflector.close()
        try await eventually { harness.reflector.streams.count == 5 }

        #expect(harness.pauses.value == [.milliseconds(500), .seconds(1), .seconds(2), .milliseconds(500)])
        #expect(model.state == nil)
    }

    @Test func tryingAgainStartsOverAtOnce() async throws {
        let harness = Harness()
        let model = harness.model()
        for attempt in 1...3 {
            try await eventually { harness.reflector.streams.count == attempt }
            harness.reflector.close()
        }
        try await eventually { harness.reflector.streams.count == 4 }

        model.reconnect()
        try await eventually { harness.reflector.streams.count == 5 }
        harness.reflector.close()
        try await eventually { harness.pauses.value.count == 4 }
        #expect(harness.pauses.value.last == .milliseconds(500))
    }

    @Test func asksForTheStateAgainAfterAMissedChange() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        harness.reflector.send(Fixture.promptClosed("p1", revision: 5))

        try await eventually { harness.reflector.streams.count == 2 }
        harness.reflector.send(Fixture.snapshot(revision: 5))
        try await eventually { model.isConnected }
        #expect(model.live?.revision == 5)
    }

    @Test func staysAwayFromTheReflectorWhenToldNotToConnect() async throws {
        let harness = Harness()
        let model = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.reflector.streams.isEmpty)
        #expect(harness.notifier.events.isEmpty)
        #expect(model.state == nil)
    }
}

@Suite struct Prompts {
    @Test func tellsTheReflectorOfEachPromptItHasNotSeen() async throws {
        let harness = Harness()
        _ = try await harness.connectedModel()
        try await eventually { harness.reflector.requests == ["seen p1"] }
        #expect(harness.notifier.events == ["authorize", "post p1"])

        harness.reflector.send(Fixture.promptOpened("p2", revision: 2))
        try await eventually { harness.reflector.requests == ["seen p1", "seen p2"] }
        #expect(harness.notifier.events == ["authorize", "post p1", "post p2"])
    }

    @Test func leavesAPromptThatAnotherClientHasAlone() async throws {
        let harness = Harness()
        var snapshot = Fixture.snapshot()
        if case .snapshot(var content) = snapshot {
            content.state.prompts["p1"]?.seen = true
            snapshot = .snapshot(content)
        }
        let model = try await harness.connectedModel(snapshot)
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.reflector.requests.isEmpty)
        #expect(harness.notifier.events == ["authorize"])
        #expect(model.prompts.count == 1)
    }

    @Test func doesNotClaimPromptsItWillNotAnswer() async throws {
        let harness = Harness()
        harness.defaults.set(false, forKey: "answersPrompts")
        let model = try await harness.connectedModel()
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.reflector.streams == [false])
        #expect(harness.reflector.requests.isEmpty)
        #expect(!harness.notifier.events.contains("post p1"))
        #expect(model.prompts.count == 1)
    }

    @Test func canAnswerWithoutNotifying() async throws {
        let harness = Harness()
        harness.defaults.set(false, forKey: "notifiesOfPrompts")
        _ = try await harness.connectedModel()
        try await eventually { harness.reflector.requests == ["seen p1"] }
        // It still asks macOS once, for the notifications of unknown keys and refusals.
        #expect(harness.notifier.events == ["authorize"])
    }

    @Test func takesTheNotificationAwayWhenThePromptCloses() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        harness.reflector.send(Fixture.promptClosed("p1", revision: 2))
        try await eventually { model.prompts.isEmpty }
        #expect(harness.notifier.events.last == "withdraw p1")
    }

    @Test func takesNotificationsAwayWhenTheReflectorGoes() async throws {
        let harness = Harness()
        _ = try await harness.connectedModel()
        harness.reflector.close()
        try await eventually { harness.notifier.events.last == "withdraw p1" }
    }

    @Test func answersFromTheWindowAndFromANotification() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        try await eventually { harness.reflector.requests == ["seen p1"] }

        model.answer(prompt: "p1", .allow)
        try await eventually { harness.reflector.requests.count == 2 }
        harness.reflector.send(Fixture.promptOpened("p2", revision: 2))
        try await eventually { harness.reflector.requests.contains("seen p2") }
        harness.notifier.press(.deny, on: "p2")
        try await eventually { harness.reflector.requests.contains("deny p2") }
        #expect(harness.reflector.requests == ["seen p1", "allow p1", "seen p2", "deny p2"])
    }
}

@Suite struct Transfers {
    @Test func keepsTheTransfersItSawEnd() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        harness.reflector.send(Fixture.transferEnded("t1", revision: 2))
        try await eventually { model.transfers.count == 1 }

        #expect(model.recent.map(\.id) == ["one/t1"])
        #expect(model.recent.first?.transfer.repository == "git@github.com:myorg/backend")
        #expect(model.recent.first?.relayed.toUpstream == 20_000_000)
        #expect(model.recent.first?.ending == .finished(exitStatus: 0))
        #expect(model.recent.first?.endedAt == harness.now)
    }

    @Test func keepsThemAcrossAReconnectionToTheSameReflector() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        harness.reflector.send(Fixture.transferEnded("t1", revision: 2))
        try await eventually { model.recent.count == 1 }

        harness.reflector.close()
        try await eventually { harness.reflector.streams.count == 2 }
        harness.reflector.send(Fixture.snapshot(revision: 9))
        try await eventually { model.isConnected }
        #expect(model.recent.count == 1)
    }

    /// Another run of the reflector counts from one again, and knows nothing of these.
    @Test func dropsThemWhenTheReflectorStartedAnew() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        harness.reflector.send(Fixture.transferEnded("t1", revision: 2))
        try await eventually { model.recent.count == 1 }

        harness.reflector.close()
        try await eventually { harness.reflector.streams.count == 2 }
        harness.reflector.send(Fixture.snapshot(instance: "two"))
        try await eventually { model.isConnected }
        #expect(model.recent.isEmpty)
    }

    @Test func terminatesAndForgets() async throws {
        let harness = Harness()
        harness.defaults.set(false, forKey: "answersPrompts")
        let model = try await harness.connectedModel()
        model.terminate(transfer: "t1")
        try await eventually { harness.reflector.requests.count == 1 }
        model.forget(unknownKey: "k1")
        try await eventually { harness.reflector.requests.count == 2 }
        model.forget(accessRefusal: "r1")
        try await eventually { harness.reflector.requests.count == 3 }
        #expect(harness.reflector.requests == ["terminate t1", "forget k1", "forget refusal r1"])
        #expect(model.actionError == nil)
    }

    @Test func saysWhatTheReflectorRefused() async throws {
        let harness = Harness()
        harness.defaults.set(false, forKey: "answersPrompts")
        let model = try await harness.connectedModel()
        harness.reflector.refuse(
            with: ControlError.api(status: 404, code: "no_such_transfer", message: "no transfer t9 is in progress"))
        model.terminate(transfer: "t9")
        try await eventually { model.actionError != nil }
        #expect(model.actionError == "no transfer t9 is in progress")
    }
}

@Suite struct Settings {
    @Test func startsFromTheDefaults() {
        let harness = Harness()
        let model = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        #expect(model.selected.socketPath == ControlClient.defaultSocketPath)
        #expect(model.answersPrompts)
        #expect(model.notifiesOfPrompts)
        #expect(model.editorKind == .system)
        #expect(model.editorApp == "")
        #expect(model.editorCommand == "")
    }

    @Test func keepsWhatIsSet() {
        let harness = Harness()
        let model = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        model.move(to: .here(socketPath: "/tmp/other.sock"))
        model.answersPrompts = false
        model.notifiesOfPrompts = false
        model.editorApp = "/Applications/Some Editor.app"
        model.editorCommand = "edit --wait {file}"
        model.editorKind = .command

        let again = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        #expect(again.selected.socketPath == "/tmp/other.sock")
        #expect(!again.answersPrompts)
        #expect(!again.notifiesOfPrompts)
        #expect(again.editorKind == .command)
        #expect(again.editorApp == "/Applications/Some Editor.app")
        #expect(again.editorCommand == "edit --wait {file}")
    }

    @Test func connectsAgainWhenTheSocketChanges() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        model.move(to: .here(socketPath: "/tmp/other.sock"))

        try await eventually { harness.reflector.streams.count == 2 }
        #expect(harness.paths.value.last == "/tmp/other.sock")
        #expect(model.connection == .connecting)
    }

    @Test func connectsAgainWhenItStopsAnsweringPrompts() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        model.answersPrompts = false
        try await eventually { harness.reflector.streams == [true, false] }
    }
}
