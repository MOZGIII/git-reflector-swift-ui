import Foundation
import ReflectorKit
import ReflectorMock
import Testing

/// The client against a server: the mock reflector, on a socket of its own for each test.
@Suite struct AgainstAReflector {
    let reflector: MockReflector
    let client: ControlClient

    init() throws {
        // A socket's path can't be long, and the temporary directory's is.
        let path = "/tmp/gr-\(UUID().uuidString.prefix(8)).sock"
        reflector = MockReflector(socketPath: path, state: MockReflector.scene())
        try reflector.start()
        client = ControlClient(socketPath: path)
    }

    @Test func followsTheState() async throws {
        defer { reflector.stop() }
        var messages = client.stream(answersPrompts: false).makeAsyncIterator()

        guard case .snapshot(let snapshot) = try await messages.next() else {
            Issue.record("the stream didn't start with the state")
            return
        }
        var live = LiveState(snapshot)
        #expect(live.state.transfers.keys.sorted() == ["t1"])
        #expect(live.state.prompts["p1"]?.seen == false)
        #expect(live.state.unknownKeys["k1"]?.attempts == 3)
        #expect(live.state.accessRefusals["r1"]?.reason == .unknownRepository)
        #expect(live.state.settings.repositories.count == 2)

        let started = reflector.startTransfer(identity: "ci-runner", repository: "git@github.com:myorg/frontend")
        guard case .change(let change, let revision) = try await messages.next() else {
            Issue.record("the change didn't come")
            return
        }
        try live.apply(change, revision: revision)
        #expect(live.state.transfers[started]?.repository == "git@github.com:myorg/frontend")
    }

    @Test func asksAndIsAnswered() async throws {
        defer { reflector.stop() }
        var messages = client.stream(answersPrompts: true).makeAsyncIterator()
        guard case .snapshot(let snapshot) = try await messages.next() else { return }
        var live = LiveState(snapshot)

        try await client.markPromptSeen(id: "p1")
        try await client.answerPrompt(id: "p1", .deny)
        try await client.terminateTransfer(id: "t1")
        try await client.forgetUnknownKey(id: "k1")
        try await client.forgetAccessRefusal(id: "r1")

        var changes: [Change] = []
        while changes.count < 5, case .change(let change, let revision) = try await messages.next() {
            try live.apply(change, revision: revision)
            changes.append(change)
        }
        #expect(
            changes == [
                .promptSeen(id: "p1"), .promptClosed(id: "p1", PromptOutcome(rawValue: "denied")),
                .transferEnded(id: "t1", RelayedBytes(toUpstream: 14_500_000, toClient: 3100), .terminated),
                .unknownKeyForgotten(id: "k1"), .accessRefusalForgotten(id: "r1"),
            ])
        #expect(live.state.transfers.isEmpty && live.state.prompts.isEmpty && live.state.unknownKeys.isEmpty)
        #expect(live.state.accessRefusals.isEmpty)
        #expect(
            reflector.requests == [
                "POST /prompts/p1/seen", #"POST /prompts/p1 {"answer":"deny"}"#, "DELETE /transfers/t1",
                "DELETE /unknown-keys/k1", "DELETE /access-refusals/r1",
            ])
    }

    @Test func anAllowedRequestBecomesATransfer() async throws {
        defer { reflector.stop() }
        var messages = client.stream(answersPrompts: true).makeAsyncIterator()
        _ = try await messages.next()
        try await client.answerPrompt(id: "p1", .allow)

        #expect(
            try await messages.next()
                == .change(.promptClosed(id: "p1", PromptOutcome(rawValue: "allowed")), revision: 1))
        guard case .change(.transferStarted(_, let transfer), revision: 2) = try await messages.next() else {
            Issue.record("no transfer started")
            return
        }
        #expect(transfer.identity == "ci-runner")
        #expect(transfer.repository == "git@github.com:someone/their-lib")
    }

    /// The mock's own: a transfer it starts gets a name of its own, and the one the scene
    /// has in progress stays.
    @Test func aNewTransferTakesNoOnesName() async throws {
        defer { reflector.stop() }
        var messages = client.stream(answersPrompts: false).makeAsyncIterator()
        _ = try await messages.next()
        let id = reflector.startTransfer(identity: "ci-runner", repository: "git@example.com:one/more")

        #expect(id != "t1")
        guard case .change(.transferStarted(let started, let transfer), revision: 1) = try await messages.next() else {
            Issue.record("no transfer started")
            return
        }
        #expect(started == id)
        #expect(transfer.repository == "git@example.com:one/more")
        // The one that was there can still be cut off, so it is still there.
        try await client.terminateTransfer(id: "t1")
    }

    /// And a mock that is told to refuse does, with the error it was given, until told to stop.
    @Test func readsWhatTheReflectorCounted() async throws {
        defer { reflector.stop() }
        let metrics = try await client.metrics()
        #expect(metrics.value("git_reflector_connections_open") == 3)
        #expect(metrics.label("version", of: "git_reflector_build_info") == "0.4.2")
        // Asked for over and over, it isn't kept among what the mock was asked.
        #expect(reflector.requests.isEmpty)

        reflector.metrics = "git_reflector_connections_open 0\n"
        #expect(try await client.metrics().value("git_reflector_connections_open") == 0)
    }

    /// Nobody waits for the answer any more, which is no failure of the reflector's.
    @Test func saysThatItWasCancelled() async throws {
        defer { reflector.stop() }
        reflector.beginStarting()
        let asking = Task { try await client.metrics() }
        try await Task.sleep(for: .milliseconds(100))
        asking.cancel()
        await #expect(throws: CancellationError.self) { try await asking.value }
    }

    @Test func givesTheErrorAReflectorThatRefusesGives() async throws {
        defer { reflector.stop() }
        reflector.refuse(with: (500, "internal", "the reflector is out of sorts"))
        await #expect(throws: ControlError.api(status: 500, code: "internal", message: "the reflector is out of sorts"))
        {
            try await client.terminateTransfer(id: "t1")
        }
        #expect(reflector.requests == ["DELETE /transfers/t1"])

        reflector.refuse(with: nil)
        try await client.terminateTransfer(id: "t1")
    }

    @Test func givesTheErrorTheReflectorGave() async throws {
        defer { reflector.stop() }
        await #expect(
            throws: ControlError.api(status: 404, code: "no_such_transfer", message: "no transfer a/b c is in progress")
        ) {
            try await client.terminateTransfer(id: "a/b c")
        }
        await #expect(
            throws: ControlError.api(status: 404, code: "no_such_prompt", message: "no prompt p9 waits for an answer")
        ) {
            try await client.answerPrompt(id: "p9", .allow)
        }
        // A name goes into the path as one segment of it, whatever is in the name.
        #expect(reflector.requests.first == "DELETE /transfers/a%2Fb%20c")
    }

    /// A name goes into the path as one segment, whatever is in it: with a slash or a question
    /// mark let through, one request would become another.
    @Test func asksOfNoOtherThanTheOneNamed() async throws {
        defer { reflector.stop() }
        for id in ["p1/seen", "p1?x", "p1#x", "../prompts/p1", "p 1%2F"] {
            await #expect(throws: ControlError.self) { try await client.answerPrompt(id: id, .allow) }
        }
        #expect(reflector.requests.count == 5)
        #expect(reflector.requests.allSatisfy { !$0.contains("p1/") && !$0.contains("?") && !$0.contains("#") })
    }

    @Test func tellsWhetherItAnswersPrompts() async throws {
        defer { reflector.stop() }
        var watching = client.stream(answersPrompts: false).makeAsyncIterator()
        _ = try await watching.next()
        var answering = client.stream(answersPrompts: true).makeAsyncIterator()
        _ = try await answering.next()
        #expect(reflector.followerCount == 2)
        #expect(reflector.answeringFollowerCount == 1)
    }

    /// A reflector that restarts ends the stream without an error, and is another run after.
    @Test func seesAReflectorRestart() async throws {
        defer { reflector.stop() }
        var messages = client.stream(answersPrompts: false).makeAsyncIterator()
        guard case .snapshot(let before) = try await messages.next() else { return }

        reflector.restart(with: MockReflector.state())
        #expect(try await messages.next() == nil)

        var again = client.stream(answersPrompts: false).makeAsyncIterator()
        guard case .snapshot(let after) = try await again.next() else { return }
        #expect(after.instance != before.instance)
        #expect(after.revision == 0)
        #expect(after.state.transfers.isEmpty)
    }

    /// With socket activation the service manager holds the socket: a connection is taken
    /// while the reflector is still starting, and the answer comes when it is up.
    @Test func waitsForAReflectorThatIsStarting() async throws {
        defer { reflector.stop() }
        reflector.beginStarting()
        let client = client
        let first = Task { () -> Message? in
            var messages = client.stream(answersPrompts: false).makeAsyncIterator()
            return try await messages.next()
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(reflector.followerCount == 0)

        reflector.finishStarting()
        guard case .snapshot = try await first.value else {
            Issue.record("the state didn't come once the reflector was up")
            return
        }
    }

    @Test func saysWhenNothingListens() async throws {
        reflector.stop()
        // The socket is gone with the reflector.
        await #expect(throws: ControlError.notListening(socketPath: reflector.socketPath)) {
            try await client.terminateTransfer(id: "t1")
        }
        await #expect(throws: ControlError.notListening(socketPath: reflector.socketPath)) {
            for try await _ in client.stream(answersPrompts: false) {}
        }
    }

    /// A reflector that was killed leaves its socket's file, with nothing behind it.
    @Test func saysWhenASocketIsLeftBehind() async throws {
        reflector.stop()
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(reflector.socketPath.utf8)) }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        close(descriptor)
        defer { unlink(reflector.socketPath) }
        try #require(bound == 0)

        await #expect(throws: ControlError.notListening(socketPath: reflector.socketPath)) {
            try await client.forgetUnknownKey(id: "k1")
        }
    }
}
