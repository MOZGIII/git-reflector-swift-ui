import Foundation
import ReflectorKit
import Testing

@testable import GitReflector

/// Two reflectors at once. Each names its prompts, keys and refusals by itself, so here both have
/// a "p1", and nothing of one may end up at the other.
@Suite struct SeveralReflectors {
    private static let second = ReflectorEntry(
        id: "other", name: "Server", place: .here(socketPath: Harness.otherSocket))

    private func harness() -> Harness {
        let harness = Harness()
        harness.defaults.set(
            [ReflectorEntry(id: "main", place: .here(socketPath: "/tmp/first.sock")), Self.second].map(\.stored),
            forKey: "reflectors")
        return harness
    }

    /// Connected to both.
    private func connected(_ harness: Harness) async throws -> (AppModel, first: Reflector, second: Reflector) {
        let model = harness.model()
        try #require(model.reflectors.count == 2)
        try await eventually { harness.reflector.streams.count == 1 && harness.other.streams.count == 1 }
        harness.reflector.send(Fixture.snapshot())
        harness.other.send(Fixture.snapshot(instance: "two"))
        try await eventually { model.reflectors.allSatisfy(\.isConnected) }
        return (model, model.reflectors[0], model.reflectors[1])
    }

    @Test func areBothConnectedAndBothTold() async throws {
        let harness = harness()
        let (model, _, _) = try await connected(harness)
        try await eventually {
            harness.reflector.requests.contains("seen p1") && harness.other.requests.contains("seen p1")
        }
        #expect(Set(harness.notifier.events.filter { $0.hasPrefix("post") }) == ["post p1", "post other/p1"])
        #expect(Set(harness.notifier.reflectors) == ["/tmp/first.sock", "Server"])
        #expect(Set(model.waitingPrompts.map(\.id)) == ["main/one/p1", "other/two/p1"])
    }

    @Test func answersGoToTheOneThatAsked() async throws {
        let harness = harness()
        let (model, _, _) = try await connected(harness)
        harness.notifier.press(.allow, on: "other/p1")
        try await eventually { harness.other.requests.contains("allow p1") }
        #expect(model.open(PromptActivityLink.url(prompt: "main/one/p1", allows: false, token: model.activityToken)))
        try await eventually { harness.reflector.requests.contains("deny p1") }
        harness.other.send(Fixture.promptOpened("p2", revision: 2))
        try await eventually { model.waitingPrompts.count == 3 }
        try #require(model.waitingPrompts.first { $0.id == "other/two/p2" }).click(.deny)
        try await eventually { harness.other.requests.contains("deny p2") }
        #expect(!harness.reflector.requests.contains("allow p1"))

        // Nobody's name is nobody's prompt.
        #expect(!model.open(PromptActivityLink.url(prompt: "p1", allows: true, token: model.activityToken)))
        #expect(!model.open(PromptActivityLink.url(prompt: "third/p1", allows: true, token: model.activityToken)))
    }

    @Test func aPromptThatClosesAtOneStaysAtTheOther() async throws {
        let harness = harness()
        harness.defaults.set(true, forKey: "showsLiveActivity")
        harness.defaults.set(true, forKey: "showsPromptPanel")
        let (model, _, _) = try await connected(harness)
        harness.other.send(Fixture.promptClosed("p1", revision: 2))
        try await eventually { model.waitingPrompts.count == 1 }
        #expect(model.waitingPrompts.map(\.id) == ["main/one/p1"])
        #expect(model.promptPanelIsWanted)
        #expect(harness.notifier.events.contains("withdraw other/p1"))
        #expect(!harness.notifier.events.contains("withdraw p1"))
        #expect(harness.activities.events.contains("end other/p1"))
        #expect(!harness.activities.events.contains("end p1"))
    }

    @Test func oneThatGoesAwayTakesOnlyItsOwn() async throws {
        let harness = harness()
        let (model, first, second) = try await connected(harness)
        harness.reflector.send(Fixture.unknownKeySeen("k2", revision: 2))
        harness.other.send(Fixture.unknownKeySeen("k2", revision: 2))
        try await eventually { model.notices.count == 2 }

        harness.other.close()
        try await eventually { harness.other.streams.count == 2 }
        #expect(first.isConnected && !second.isConnected)
        #expect(harness.reflector.streams.count == 1)
        #expect(model.waitingPrompts.map(\.id) == ["main/one/p1"])
        #expect(!harness.notifier.events.contains("withdraw p1"))

        second.start()
        #expect(model.notices.map(\.id) == ["main/one/key/k2"])
        #expect(harness.notifier.events.contains("withdraw other/key/k2"))
        #expect(!harness.notifier.events.contains("withdraw key/k2"))
    }

    @Test func noticesSayWhoseTheyAreAndLeadThere() async throws {
        let harness = harness()
        let (model, _, _) = try await connected(harness)
        harness.other.send(Fixture.accessRefusalSeen("r3", revision: 2))
        try await eventually { model.notices.count == 1 }
        let notice = try #require(harness.notifier.notices.last)
        #expect(notice.body.hasPrefix("Server · "))
        #expect(notice.reflector == "Server")

        #expect(model.selected.id == "main")
        harness.notifier.click("other/refusal/r3")
        try await eventually { model.requestedPane == .refusals }
        #expect(model.selected.id == "other")
        #expect(model.notices.isEmpty)

        harness.notifier.click("p1")
        try await eventually { model.requestedPane == .prompts }
        #expect(model.selected.id == "main")
    }

    /// With one, there is nobody to tell it from.
    @Test func oneAloneIsNotNamed() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        try await eventually { harness.notifier.events.contains("post p1") }
        #expect(harness.notifier.reflectors == [nil])
        #expect(model.labelled("From here", of: model.selected) == "From here")
    }

    @Test func aFailureSaysWhoseItIs() async throws {
        let harness = harness()
        let (model, _, second) = try await connected(harness)
        harness.other.refuse(with: Failure(description: "no such key"))
        second.forget(unknownKey: "k1")
        try await eventually { model.actionError != nil }
        #expect(model.actionError == "Server · no such key")
    }

    @Test func areAddedRenamedAndRemoved() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        // The last one stays.
        model.remove("main")
        #expect(model.reflectors.count == 1)

        model.add(Self.second)
        try await eventually { harness.other.streams.count == 1 }
        harness.other.send(Fixture.snapshot(instance: "two"))
        try await eventually { model.reflectors[1].isConnected && harness.notifier.events.contains("post other/p1") }
        // The first was left as it is.
        #expect(harness.reflector.streams.count == 1)

        var renamed = Self.second
        renamed.name = "Box"
        model.update(renamed)
        #expect(model.reflectors[1].title == "Box")
        #expect(harness.other.streams.count == 1)
        model.selectedID = "other"

        let again = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        #expect(again.reflectors.map(\.entry) == model.reflectors.map(\.entry))
        #expect(again.selected.id == "other")

        model.remove("other")
        #expect(model.reflectors.map(\.id) == ["main"])
        #expect(model.selected.id == "main")
        #expect(harness.notifier.events.last == "withdraw other/p1")
        harness.other.send(Fixture.promptOpened("p2", revision: 2))
        try await Task.sleep(for: .milliseconds(50))
        #expect(!harness.notifier.events.contains("post other/p2"))
    }

    @Test func areReadBackAsTheyWereKept() {
        let entries = [
            ReflectorEntry(place: .here(socketPath: "/tmp/a.sock")),
            ReflectorEntry(name: "Far", place: .overSSH(RemoteReflector(destination: "me@far", socketPath: "~/c"))),
            ReflectorEntry(place: .overSSH(RemoteReflector(destination: "me@far"))),
        ]
        #expect(entries.compactMap { ReflectorEntry(stored: $0.stored) } == entries)
        for broken in [[:], ["id": "a"], ["id": "a/b", "socketPath": "/c"], ["socketPath": "/c"]] {
            #expect(ReflectorEntry(stored: broken) == nil)
        }
    }

    /// What the sidebar says of those the window doesn't show, with too many to list.
    @Test func manyAreSummedUp() async throws {
        let harness = harness()
        let (model, _, second) = try await connected(harness)
        #expect(!model.hasManyReflectors)
        #expect(model.elsewhere == .prompts(at: 1))
        harness.other.send(Fixture.promptClosed("p1", revision: 2))
        try await eventually { second.prompts.isEmpty }
        // The one that is shown has a prompt too, and that isn't elsewhere.
        #expect(model.elsewhere == .nothing)
        harness.other.close()
        try await eventually { model.elsewhere == .notConnected(1) }

        for number in 3...15 { model.add(ReflectorEntry(place: .here(socketPath: "/tmp/r\(number).sock"))) }
        #expect(model.reflectors.count == 15)
        #expect(model.hasManyReflectors)
        model.disconnect()
    }

    /// The sidebar has all of them while they are few, unless the user has it another way.
    @Test func theUserSaysHowTheSidebarShowsThem() {
        let harness = Harness()
        let model = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        for number in 2...3 { model.add(ReflectorEntry(place: .here(socketPath: "/tmp/r\(number).sock"))) }
        #expect(model.reflectorsInSidebar == .automatic)
        #expect(!model.sidebarHasSwitcher)
        model.reflectorsInSidebar = .switcher
        #expect(model.sidebarHasSwitcher)
        model.add(ReflectorEntry(place: .here(socketPath: "/tmp/r4.sock")))
        model.reflectorsInSidebar = .automatic
        #expect(model.sidebarHasSwitcher)
        model.reflectorsInSidebar = .list
        #expect(!model.sidebarHasSwitcher)

        let next = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        #expect(next.reflectorsInSidebar == .list)
    }

    /// The buttons under what the menu bar opens stay on the screen, small ones too.
    @Test func theMenuLeavesRoomForItsButtons() {
        #expect(MenuBarView.room(on: 850) == 730)
        #expect(MenuBarView.room(on: 250) == 200)
        #expect(MenuBarView.room(on: nil) == 680)
    }

    @Test func theServiceIsThatOfTheOneOnThisMac() async throws {
        let harness = Harness()
        harness.defaults.set(
            [
                ReflectorEntry(id: "far", place: .overSSH(RemoteReflector(destination: "me@far"))),
                ReflectorEntry(id: "near", place: .here(socketPath: "/tmp/a.sock")),
                ReflectorEntry(id: "main", place: .here(socketPath: ControlClient.defaultSocketPath)),
            ].map(\.stored), forKey: "reflectors")
        let model = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        #expect(model.serviceReflector?.id == "main")
        model.remove("main")
        #expect(model.serviceReflector?.id == "near")
        model.remove("near")
        #expect(model.serviceReflector == nil)
    }
}
