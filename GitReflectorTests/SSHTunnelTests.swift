import Foundation
import ReflectorKit
import ReflectorMock
import Testing

@testable import GitReflector

/// The tunnel itself: this Mac's ssh, to a server of the test's own on this Mac.
@Suite struct SSHTunnels {
    let server: MockSSHServer
    let program: SSHTunnel.Program

    init() throws {
        server = try MockSSHServer()
        try server.start()
        program = SSHTunnel.Program(configFile: server.configFile.path)
    }

    private func reflector(at socket: URL) throws -> MockReflector {
        try FileManager.default.createDirectory(
            at: socket.deletingLastPathComponent(), withIntermediateDirectories: true)
        let reflector = MockReflector(socketPath: socket.path, state: MockReflector.scene())
        try reflector.start()
        return reflector
    }

    private func open(_ socketPath: String = "") async throws -> SSHTunnel {
        try await SSHTunnel.open(
            RemoteReflector(destination: MockSSHServer.host, socketPath: socketPath), with: program)
    }

    private func gone(_ comment: Comment) async throws {
        for _ in 0..<200 where server.connectionCount > 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(server.connectionCount == 0, comment)
    }

    @Test func leadsToTheReflectorAndGoesWhenClosed() async throws {
        let reflector = try reflector(at: server.folder.appending(path: "c.sock"))
        defer { reflector.stop() }
        let tunnel = try await open(reflector.socketPath)
        #expect(tunnel.isOpen)
        #expect(server.connectionCount == 1)
        #expect(tunnel.socketPath != reflector.socketPath)

        let client = ControlClient(socketPath: tunnel.socketPath)
        var stream = client.stream(answersPrompts: false).makeAsyncIterator()
        #expect(try await stream.next() != nil)
        #expect(try await !client.metrics().samples.isEmpty)
        #expect(tunnel.takeTrouble() == nil)

        // The socket is as private as the reflector's own.
        let folder = (tunnel.socketPath as NSString).deletingLastPathComponent
        let mode = try FileManager.default.attributesOfItem(atPath: folder)[.posixPermissions] as? Int
        #expect(mode == 0o700)

        tunnel.close()
        #expect(!tunnel.isOpen)
        #expect(!FileManager.default.fileExists(atPath: folder))
        try await gone("ssh stayed after the tunnel was closed")
    }

    @Test func findsTheSocketInTheRuntimeFolder() async throws {
        let reflector = try reflector(at: server.runtime.appending(path: "git-reflector/control.sock"))
        defer { reflector.stop() }
        let tunnel = try await open()
        defer { tunnel.close() }
        #expect(try await !ControlClient(socketPath: tunnel.socketPath).metrics().samples.isEmpty)
    }

    /// Looked for, and named with `~/`.
    @Test(arguments: ["", "~/.git-reflector/control.sock"])
    func findsTheSocketInTheHomeFolder(path: String) async throws {
        let reflector = try reflector(at: server.home.appending(path: ".git-reflector/control.sock"))
        defer { reflector.stop() }
        let tunnel = try await open(path)
        defer { tunnel.close() }
        #expect(try await !ControlClient(socketPath: tunnel.socketPath).metrics().samples.isEmpty)
    }

    /// Neither a shell nor ssh reads anything into a path.
    @Test func takesAPathAsItIs() async throws {
        let reflector = try reflector(at: server.folder.appending(path: "a b:%h'$HOME.sock"))
        defer { reflector.stop() }
        let tunnel = try await open(reflector.socketPath)
        defer { tunnel.close() }
        #expect(try await !ControlClient(socketPath: tunnel.socketPath).metrics().samples.isEmpty)
    }

    @Test(arguments: ["", "/tmp/no-such.sock"])
    func saysThatThereIsNoSocket(path: String) async throws {
        await #expect(throws: TunnelFailure.noSocket(MockSSHServer.host, path: path)) { try await open(path) }
        try await gone("ssh stayed with nothing to lead to")
    }

    @Test func trustsNoHostByItself() async throws {
        try server.trust(hostKey: nil)
        await #expect(throws: TunnelFailure.unknownHost(MockSSHServer.host)) { try await open() }
        // Nor does it remember one.
        let known = server.folder.appending(path: "known")
        #expect(try String(contentsOf: known, encoding: .utf8).isEmpty)
        try server.trust(hostKey: "other")
        await #expect(throws: TunnelFailure.changedHost(MockSSHServer.host)) { try await open() }
    }

    @Test func saysThatItWasNotLetIn() async throws {
        try server.useKey("other")
        let failure = await #expect(throws: TunnelFailure.self) { try await open() }
        guard case .notLetIn(MockSSHServer.host, let said) = failure else {
            Issue.record("\(String(describing: failure))")
            return
        }
        #expect(said.contains("Permission denied"))
    }

    /// A reflector that restarts costs no new login: the tunnel is there still.
    @Test func outlastsTheReflector() async throws {
        let socket = server.folder.appending(path: "c.sock")
        let first = try reflector(at: socket)
        let tunnel = try await open(socket.path)
        defer { tunnel.close() }
        let client = ControlClient(socketPath: tunnel.socketPath)
        _ = try await client.metrics()

        first.stop()
        await #expect(throws: (any Error).self) { _ = try await client.metrics() }
        #expect(tunnel.isOpen)
        let trouble = try #require(tunnel.takeTrouble())
        #expect(trouble.contains("doesn't answer on its control socket"))
        #expect(tunnel.takeTrouble() == nil)

        let second = try reflector(at: socket)
        defer { second.stop() }
        #expect(try await !client.metrics().samples.isEmpty)
    }

    @Test func knowsWhenTheConnectionIsGone() async throws {
        let reflector = try reflector(at: server.folder.appending(path: "c.sock"))
        defer { reflector.stop() }
        let tunnel = try await open(reflector.socketPath)
        defer { tunnel.close() }
        server.dropConnections()
        for _ in 0..<200 where tunnel.isOpen { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!tunnel.isOpen)
        #expect(try #require(tunnel.takeTrouble()).contains("The ssh connection to mock-host ended"))
    }

    @Test func canBeGivenUpOn() async throws {
        let reflector = try reflector(at: server.folder.appending(path: "c.sock"))
        defer { reflector.stop() }
        let opening = Task { try await open(reflector.socketPath) }
        // Once ssh is on its way, and before it is there: the server takes a moment to let it in.
        for _ in 0..<500 where server.connectionCount == 0 { try await Task.sleep(for: .milliseconds(2)) }
        try #require(server.connectionCount == 1)
        opening.cancel()
        await #expect(throws: (any Error).self) { try await opening.value }
        try await gone("ssh stayed after it was given up on")
    }

    /// ssh doesn't say that this is why, so the message names it beside the other cause.
    @Test func saysWhatMayBeWrongWhereForwardingIsForbidden() async throws {
        server.stop()
        let server = try MockSSHServer()
        try server.start(forwards: false)
        defer { server.stop() }
        let reflector = try reflector(at: server.folder.appending(path: "c.sock"))
        defer { reflector.stop() }
        let tunnel = try await SSHTunnel.open(
            RemoteReflector(destination: MockSSHServer.host, socketPath: reflector.socketPath),
            with: SSHTunnel.Program(configFile: server.configFile.path))
        defer { tunnel.close() }
        await #expect(throws: (any Error).self) { try await ControlClient(socketPath: tunnel.socketPath).metrics() }
        #expect(try #require(tunnel.takeTrouble()).contains("AllowStreamLocalForwarding"))
    }

    /// ssh would put the variable's value in the path, for the other machine to see.
    @Test func leadsToNoPathWithAVariableInIt() async throws {
        let reflector = try reflector(at: server.folder.appending(path: "${HOME}.sock"))
        defer { reflector.stop() }
        await #expect(throws: TunnelFailure.unusableSocket(MockSSHServer.host, path: reflector.socketPath)) {
            try await open(reflector.socketPath)
        }
        try await gone("ssh stayed after its path was turned down")
    }

    /// What ssh would take for an option, or for nothing at all, never gets to it.
    @Test(arguments: ["", "-oProxyCommand=true", "a b"])
    func turnsDownWhatIsNoDestination(destination: String) async {
        await #expect(throws: TunnelFailure.badDestination(destination)) {
            try await SSHTunnel.open(
                RemoteReflector(destination: destination), with: SSHTunnel.Program(path: "/nonexistent"))
        }
    }

    @Test func wantsAFullPath() async {
        await #expect(throws: TunnelFailure.badSocketPath("control.sock")) { try await open("control.sock") }
    }
}

/// The model with a reflector on another machine, and a tunnel that is none.
@Suite struct RemoteReflectors {
    private static let remote = RemoteReflector(destination: "me@server")

    private func harness(remote: Bool = true) -> Harness {
        let harness = Harness()
        harness.defaults.set("/tmp/here.sock", forKey: "socketPath")
        harness.defaults.set(remote, forKey: "connectsOverSSH")
        harness.defaults.set("me@server", forKey: "sshDestination")
        return harness
    }

    @Test func connectThroughATunnel() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        #expect(harness.tunnels.asked.value == [Self.remote])
        #expect(harness.paths.value.allSatisfy { $0 == "/tunnel/1" })
        #expect(model.selected.location == "me@server")
        // What is asked of the reflector goes the same way.
        model.forget(unknownKey: "k1")
        try await eventually { harness.reflector.requests.contains("forget k1") }
        #expect(harness.paths.value.allSatisfy { $0 == "/tunnel/1" })
    }

    @Test func areNotAskedForUnlessWanted() async throws {
        let harness = harness(remote: false)
        let model = try await harness.connectedModel()
        #expect(model.selected.remote == nil)
        #expect(harness.tunnels.asked.value.isEmpty)
        #expect(harness.paths.value.allSatisfy { $0 == "/tmp/here.sock" })
    }

    /// With no way there, the app doesn't turn to the reflector on this Mac. And it logs in less
    /// and less often.
    @Test func sayWhyThereIsNoWay() async throws {
        let harness = harness()
        harness.tunnels.failure.value = TunnelFailure.unknownHost("me@server")
        let model = harness.model()
        try await eventually { harness.pauses.value.count >= 6 }
        #expect(
            Array(harness.pauses.value.prefix(6)) == [
                .seconds(1), .seconds(5), .seconds(15), .seconds(30), .seconds(60), .seconds(60),
            ])
        #expect(model.lastFailure == TunnelFailure.unknownHost("me@server").localizedDescription)
        #expect(harness.paths.value.isEmpty)
        model.forget(unknownKey: "k1")
        try await eventually { model.actionError != nil }
        #expect(harness.paths.value.isEmpty)
        model.disconnect()
    }

    @Test func logInOnceForAReflectorThatRestarts() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        harness.tunnels.made.value[0].trouble.value = "it doesn't answer"
        harness.reflector.close()
        try await eventually { harness.reflector.streams.count == 2 }
        #expect(model.lastFailure == "it doesn't answer")
        #expect(harness.tunnels.asked.value.count == 1)
        #expect(harness.pauses.value == [.milliseconds(500)])
    }

    /// The reflector may have come back with its socket elsewhere, which only a login finds.
    @Test func lookForTheSocketAgainAfterAWhile() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        for failure in 1...Reflector.failuresBeforeLookingAgain {
            try await eventually { harness.reflector.streams.count == failure }
            #expect(harness.tunnels.asked.value.count == 1)
            harness.reflector.close()
        }
        try await eventually { harness.tunnels.asked.value.count == 2 }
        #expect(!harness.tunnels.made.value[0].isOpen)
        #expect(harness.pauses.value.count >= Reflector.failuresBeforeLookingAgain)
        model.disconnect()
    }

    /// A machine whose clock is an hour behind: its prompts have as long to go as they do there.
    @Test func countDownByThisMacsClock() async throws {
        var harness = harness()
        let now = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down))
        harness.now = now
        let model = try await harness.connectedModel()
        harness.reflector.send(Fixture.promptOpened("p2", revision: 2, now: now.addingTimeInterval(-3600)))
        try await eventually { model.prompts.count == 2 }
        let prompt = try #require(model.prompts.first { $0.id == "p2" }?.value)
        #expect(prompt.askedAt == UInt64(now.timeIntervalSince1970))
        #expect(prompt.expiresAt > prompt.askedAt)
    }

    @Test func logInAgainWhenTheConnectionIsGone() async throws {
        let harness = harness()
        _ = try await harness.connectedModel()
        harness.tunnels.made.value[0].close()
        harness.reflector.close()
        try await eventually { harness.reflector.streams.count == 2 }
        #expect(harness.tunnels.asked.value.count == 2)
        #expect(harness.pauses.value == [.seconds(1)])
        #expect(harness.paths.value.last == "/tunnel/2")
    }

    @Test func areLeftForTheReflectorOnThisMac() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        model.move(to: .here(socketPath: "/tmp/here.sock"))
        #expect(!harness.tunnels.made.value[0].isOpen)
        #expect(model.state == nil)
        try await eventually { harness.paths.value.last == "/tmp/here.sock" }

        let other = RemoteReflector(destination: "other", socketPath: "~/c.sock")
        model.move(to: .overSSH(other))
        try await eventually { harness.tunnels.asked.value.last == other }
        let next = harness.model()
        #expect(next.selected.remote == other)
        next.disconnect()
    }

    /// A login takes a while, and the user may have gone elsewhere by the time it is through.
    @Test func closeAWayThatCameTooLate() async throws {
        let harness = harness()
        harness.tunnels.waits.value = true
        let model = harness.model()
        try await eventually { harness.tunnels.waiting.value != nil }
        model.move(to: .here(socketPath: "/tmp/here.sock"))
        harness.tunnels.waiting.value?.resume()
        try await eventually { harness.tunnels.made.value.first?.isOpen == false }
        #expect(!harness.paths.value.contains { $0.hasPrefix("/tunnel") })
    }

    /// What was asked just before the app went elsewhere isn't asked of the next reflector.
    @Test func areAskedWhatWasMeantForThem() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        harness.paths.value = []
        model.forget(unknownKey: "k1")
        model.move(to: .here(socketPath: "/tmp/here.sock"))
        try await eventually { harness.reflector.requests.contains("forget k1") }
        #expect(harness.paths.value.first == "/tunnel/1")
    }

    @Test func endWithTheApp() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        model.disconnect()
        #expect(!harness.tunnels.made.value[0].isOpen)
    }

    /// The file the reflector names is on the other machine, and no file for the service here.
    @Test func keepTheirConfigurationToThemselves() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        let theirs = try #require(model.state?.settings.configFile)
        await model.refreshService()
        #expect(model.serviceConfigFile != theirs)
    }
}
