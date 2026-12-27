import Foundation
import ReflectorKit
import Testing

@testable import GitReflector

/// The machine that `Scripts/test-remote` starts, if it did.
private nonisolated enum OtherMachine {
    private static func named(_ name: String) -> String? {
        ProcessInfo.processInfo.environment["GIT_REFLECTOR_OTHER_MACHINE" + name]
    }
    /// ssh's configuration, with "other-machine" to log in to, and "client" and "stranger" to
    /// come to the reflector there as.
    static let configFile = named("")
    static let process = named("_PROCESS").flatMap(pid_t.init)
    static let destination = "other-machine"
}

/// A real git-reflector on a machine that isn't this one, reached the way a user's is. The
/// tests pass over without that machine.
@Suite(.serialized, .enabled(if: OtherMachine.configFile != nil, "Scripts/test-remote runs these"))
struct AnotherMachine {
    /// The app's model with the real ssh and the real client, connected.
    private func connected() async throws -> AppModel {
        let harness = Harness()
        harness.defaults.set(
            [
                ReflectorEntry(
                    id: "main", name: "", place: .overSSH(RemoteReflector(destination: OtherMachine.destination)))
            ].map(\.stored), forKey: "reflectors")
        var environment = harness.environment
        environment.client = { ControlClient(socketPath: $0) }
        environment.openTunnel = {
            try await SSHTunnel.open($0, with: SSHTunnel.Program(configFile: OtherMachine.configFile))
        }
        environment.pause = { try? await Task.sleep(for: $0) }
        let model = AppModel(defaults: harness.defaults, environment: environment)
        try await soon("to connect", within: 60) { model.isConnected }
        return model
    }

    private func soon(_ what: Comment, within seconds: Int = 30, _ holds: () -> Bool) async throws {
        for _ in 0..<(seconds * 20) {
            if holds() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record(what)
        throw NeverHappened()
    }

    /// Runs ssh as one of the hosts of the configuration.
    private nonisolated func ssh(_ host: String, _ command: String) async -> CommandResult {
        await ServiceHost.run(
            "/usr/bin/ssh",
            ["-F", OtherMachine.configFile ?? "", "-o", "BatchMode=yes", "-o", "ConnectTimeout=30", host, command])
    }

    /// The socket is found where the reflector there put it, and what comes is that reflector's.
    @Test func followsTheReflectorThere() async throws {
        let model = try await connected()
        defer { model.disconnect() }
        #expect(model.state?.settings.configFile == "/home/tester/.git-reflector/config.toml")
        #expect(model.state?.settings.identities.keys.sorted() == ["client"])

        let refused = await ssh("stranger", "git-upload-pack '/here/asks-first'")
        #expect(!refused.succeeded)
        try await soon("the key to be told of") { !model.unknownKeys.isEmpty }
        let key = try #require(model.unknownKeys.first)
        #expect(key.value.key.contains("ssh-ed25519"))
        model.forget(unknownKey: key.id)
        try await soon("the key to be forgotten") { model.unknownKeys.isEmpty }
        #expect(model.actionError == nil)
    }

    /// A client asks, the reflector there asks the app, and the client gets what the app said.
    @Test func answersTheClientsOfTheReflectorThere() async throws {
        let model = try await connected()
        defer { model.disconnect() }

        async let denied = ssh("client", "git-upload-pack '/here/asks-first'")
        try await soon("the prompt") { !model.prompts.isEmpty }
        let first = try #require(model.prompts.first)
        #expect(first.value.identity == "client")
        #expect(first.value.repository.hasSuffix("/srv/asks-first"))
        model.answer(prompt: first.id, .deny)
        let refusal = await denied
        #expect(!refusal.succeeded)
        #expect(!refusal.output.contains("served"))
        try await soon("the prompt to go") { model.prompts.isEmpty }

        async let allowed = ssh("client", "git-upload-pack '/here/asks-first'")
        try await soon("the second prompt") { !model.prompts.isEmpty }
        model.answer(prompt: try #require(model.prompts.first).id, .allow)
        let served = await allowed
        #expect(served.succeeded, "\(served.output)")
        #expect(served.output.contains("served /srv/asks-first on Linux"))
        try await soon("the transfer to be over") { !model.recent.isEmpty }
        #expect(model.recent.first?.ending == .finished(exitStatus: 0))
        #expect(model.actionError == nil)
    }

    @Test func comesBackToAReflectorThatRestarts() async throws {
        let model = try await connected()
        defer { model.disconnect() }
        async let restarted = ssh(OtherMachine.destination, "systemctl --user restart git-reflector")
        try await soon("the app to notice") { !model.isConnected }
        let result = await restarted
        #expect(result.succeeded, "\(result.output)")
        try await soon("to connect again", within: 60) { model.isConnected }
    }

    /// The machine stands still: nothing closes the connection, and nothing answers either, as
    /// with a laptop put to sleep or a cable pulled. ssh gives up within a minute, and the app
    /// says so, and connects when the machine is there again.
    @Test(.enabled(if: OtherMachine.process != nil)) func noticesThatTheMachineIsGoneAndComesBack() async throws {
        let model = try await connected()
        defer { model.disconnect() }
        let machine = try #require(OtherMachine.process)
        kill(machine, SIGSTOP)
        defer { kill(machine, SIGCONT) }
        try await soon("the app to notice", within: 90) { !model.isConnected }
        kill(machine, SIGCONT)
        try await soon("to connect again", within: 120) { model.isConnected }
    }
}
