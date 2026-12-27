import Foundation
import ReflectorKit
import Testing

@testable import GitReflector

/// The links the buttons of a Live Activity are.
@Suite struct LiveActivityLinks {
    @Test func saysWhichPromptAndWhichAnswer() throws {
        let allow = PromptActivityLink.url(prompt: "p1", allows: true, token: "secret")
        #expect(allow.absoluteString == "git-reflector-swift-ui://answer?prompt=p1&answer=allow&token=secret")
        let read = try #require(PromptActivityLink.answer(in: allow))
        #expect(read.prompt == "p1")
        #expect(read.allows)
        #expect(read.token == "secret")

        let deny = PromptActivityLink.url(prompt: "p 2&x=y", allows: false, token: "secret")
        let denied = try #require(PromptActivityLink.answer(in: deny))
        // Whatever the reflector names a prompt, the name comes back whole.
        #expect(denied.prompt == "p 2&x=y")
        #expect(!denied.allows)
    }

    @Test(arguments: [
        "https://answer?prompt=p1&answer=allow&token=secret",
        "git-reflector-swift-ui://other?prompt=p1&answer=allow&token=secret",
        "git-reflector-swift-ui://answer?answer=allow&token=secret",
        "git-reflector-swift-ui://answer?prompt=&answer=allow&token=secret",
        "git-reflector-swift-ui://answer?prompt=p1&token=secret",
        "git-reflector-swift-ui://answer?prompt=p1&answer=maybe&token=secret",
        "git-reflector-swift-ui://answer?prompt=p1&answer=allow",
        "git-reflector-swift-ui://answer",
    ])
    func readsNothingIntoOtherLinks(link: String) throws {
        #expect(PromptActivityLink.answer(in: try #require(URL(string: link))) == nil)
    }
}

/// Prompts shown as Live Activities, by the menu bar.
@MainActor
@Suite struct LiveActivities {
    private func harness(shows: Bool = true) -> Harness {
        let harness = Harness()
        harness.defaults.set(shows, forKey: "showsLiveActivity")
        return harness
    }

    @Test func areOffUnlessTurnedOn() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        try await eventually { harness.reflector.requests.contains("seen p1") }
        #expect(!model.showsLiveActivity)
        #expect(harness.activities.events == [])
    }

    @Test func showAPromptThatWaits() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        try await eventually { harness.activities.events == ["show p1"] }

        harness.reflector.send(Fixture.promptOpened("p2", revision: 2))
        try await eventually { harness.activities.events == ["show p1", "show p2"] }
        // Every one carries what its answers are known by.
        #expect(harness.activities.tokens == [model.activityToken, model.activityToken])
        #expect(model.liveActivityFailure == nil)
    }

    @Test func endWithThePrompt() async throws {
        let harness = harness()
        _ = try await harness.connectedModel()
        try await eventually { harness.activities.events == ["show p1"] }

        harness.reflector.send(Fixture.promptClosed("p1", revision: 2))
        try await eventually { harness.activities.events == ["show p1", "end p1"] }
    }

    @Test func endWithTheReflector() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        try await eventually { harness.activities.events == ["show p1"] }

        harness.reflector.close()
        try await eventually { !model.isConnected }
        try await eventually { harness.activities.events == ["show p1", "end p1"] }
    }

    /// What an earlier run of the app left up is nobody's to answer any more.
    @Test func startWithNoneLeftOver() async throws {
        let harness = harness()
        _ = harness.model()
        try await eventually { harness.activities.clearings == 1 }
    }

    @Test func allEndWhenTurnedOff() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        try await eventually { harness.activities.events == ["show p1"] }
        let before = harness.activities.clearings

        model.showsLiveActivity = false
        #expect(harness.activities.events.last == "end p1")
        // Those of unknown keys and refusals have switches of their own.
        #expect(harness.activities.clearings == before)
        #expect(harness.defaults.object(forKey: "showsLiveActivity") as? Bool == false)

        harness.reflector.send(Fixture.promptOpened("p2", revision: 2))
        try await eventually { harness.reflector.requests.contains("seen p2") }
        #expect(harness.activities.events == ["show p1", "end p1"])
    }

    /// Switched on while prompts wait, those show too, oldest first.
    @Test func showWhatWaitsAlreadyWhenTurnedOn() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        harness.reflector.send(Fixture.promptOpened("p2", revision: 2))
        try await eventually { model.prompts.count == 2 }
        #expect(harness.activities.events == [])

        model.showsLiveActivity = true
        #expect(Set(harness.activities.events) == ["show p1", "show p2"])
        #expect(harness.activities.events.count == 2)
        #expect(harness.activities.tokens == [model.activityToken, model.activityToken])

        // Set again to what it is, nothing shows twice.
        model.showsLiveActivity = true
        #expect(harness.activities.events.count == 2)
    }

    @Test func showNothingWhenTurnedOnWhereMacOSWont() async throws {
        let harness = Harness()
        harness.activities.trouble = .turnedOff
        let model = try await harness.connectedModel()
        model.showsLiveActivity = true
        #expect(harness.activities.events == [])
        #expect(model.liveActivityTrouble == .turnedOff)
    }

    @Test func areNotForAnAppThatDoesntAnswerPrompts() async throws {
        let harness = harness()
        harness.defaults.set(false, forKey: "answersPrompts")
        let model = try await harness.connectedModel()
        #expect(model.isConnected)
        #expect(harness.activities.events == [])
    }

    // MARK: - Answers

    @Test func answerWithTheButtonThatWasPressed() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        try await eventually { harness.activities.events == ["show p1"] }

        #expect(model.open(PromptActivityLink.url(prompt: "main/one/p1", allows: false, token: model.activityToken)))
        try await eventually { harness.reflector.requests.contains("deny p1") }
    }

    @Test func takeNoAnswerWithoutTheirToken() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        try await eventually { harness.activities.events == ["show p1"] }

        #expect(!model.open(PromptActivityLink.url(prompt: "main/one/p1", allows: true, token: "guessed")))
        #expect(!model.open(PromptActivityLink.url(prompt: "main/one/p1", allows: true, token: "")))
        // Nor for a prompt that doesn't wait, nor from a link that says something else.
        #expect(!model.open(PromptActivityLink.url(prompt: "main/one/p9", allows: true, token: model.activityToken)))
        #expect(!model.open(URL(string: "git-reflector-swift-ui://settings")!))
        try await Task.sleep(for: .milliseconds(100))
        #expect(!harness.reflector.requests.contains { $0.hasPrefix("allow") })
    }

    @Test func haveATokenOfTheirOwnEachRun() {
        #expect(Harness().model().activityToken != Harness().model().activityToken)
        #expect(Harness().model().activityToken.count >= 32)
    }

    // MARK: - When macOS won't

    @Test func sayWhenMacOSHasThemTurnedOff() async throws {
        let harness = harness()
        harness.activities.trouble = .turnedOff
        let model = try await harness.connectedModel()
        try await eventually { harness.reflector.requests.contains("seen p1") }
        #expect(model.liveActivityTrouble == .turnedOff)
        // None is asked for: macOS would only refuse it.
        #expect(harness.activities.events == [])

        // The user changes that in System Settings; the app sees it when it looks again.
        harness.activities.trouble = nil
        model.checkLiveActivities()
        #expect(model.liveActivityTrouble == nil)
        harness.reflector.send(Fixture.promptOpened("p2", revision: 2))
        try await eventually { harness.activities.events == ["show p2"] }
    }

    @Test func sayWhenMacOSIsTooOld() {
        let harness = harness()
        harness.activities.trouble = .needsNewerSystem
        #expect(harness.model().liveActivityTrouble == .needsNewerSystem)
    }

    @Test func keepWhyOneCouldntBeStarted() async throws {
        let harness = harness()
        harness.activities.fail(with: "Too many are up")
        let model = try await harness.connectedModel()
        try await eventually { model.liveActivityFailure == "Too many are up" }

        // The next one that starts clears it.
        harness.activities.fail(with: nil)
        harness.reflector.send(Fixture.promptOpened("p2", revision: 2))
        try await eventually { model.liveActivityFailure == nil }

        // And so does not wanting them any more.
        harness.activities.fail(with: "Too many are up")
        harness.reflector.send(Fixture.promptOpened("p3", revision: 3))
        try await eventually { model.liveActivityFailure != nil }
        model.showsLiveActivity = false
        #expect(model.liveActivityFailure == nil)
    }
}
