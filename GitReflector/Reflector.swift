import Foundation
import Observation
import ReflectorKit
import os

/// Something the state keeps under a name.
struct Named<Value>: Identifiable {
    let id: String
    let value: Value
}

/// A transfer that is over, kept for the list of recent ones. The reflector's state has only
/// those in progress, so these are what this app saw end while it ran.
struct EndedTransfer: Identifiable {
    let id: String
    let transfer: Transfer
    let relayed: RelayedBytes
    let ending: Ending
    let endedAt: Date
}

/// Where a reflector is.
nonisolated enum ReflectorPlace: Hashable, Sendable {
    /// On this Mac, at a control socket.
    case here(socketPath: String)
    /// On another machine, reached over ssh.
    case overSSH(RemoteReflector)

    /// The place at a path as the user wrote it, which may start with `~`. One socket is to have
    /// one spelling: places are compared.
    static func here(at written: String) -> ReflectorPlace {
        .here(socketPath: (written as NSString).expandingTildeInPath)
    }
}

/// A reflector as the user set it up, and as the settings keep it.
nonisolated struct ReflectorEntry: Identifiable, Hashable, Sendable {
    /// Made up here and never shown. It has no slash in it: see `Reflector.name(of:)`.
    var id = UUID().uuidString
    /// What the user calls it. Empty to go by where it is.
    var name = ""
    var place: ReflectorPlace

    /// The one there is before the user adds any.
    static let firstID = "main"

    var title: String {
        if !name.isEmpty { return name }
        switch place {
        case .overSSH(let remote): return remote.destination
        case .here(ControlClient.defaultSocketPath): return String(localized: "This Mac")
        case .here(let socketPath): return socketPath
        }
    }

    var stored: [String: String] {
        var stored = ["id": id, "name": name]
        switch place {
        case .here(let socketPath):
            stored["socketPath"] = socketPath
        case .overSSH(let remote):
            stored["sshDestination"] = remote.destination
            stored["socketPath"] = remote.socketPath
        }
        return stored
    }
}

extension ReflectorEntry {
    nonisolated init?(stored: [String: String]) {
        guard let id = stored["id"], !id.isEmpty, !id.contains("/") else { return nil }
        let socketPath = stored["socketPath"] ?? ""
        if let destination = stored["sshDestination"], !destination.isEmpty {
            place = .overSSH(RemoteReflector(destination: destination, socketPath: socketPath))
        } else if !socketPath.isEmpty {
            place = .here(at: socketPath)
        } else {
            return nil
        }
        self.id = id
        name = stored["name"] ?? ""
    }
}

/// One reflector the app is connected to, or tries to be: its state, and what is asked of it.
/// What the user is told of, and how, is the app's to say: see `AppModel`.
@Observable
final class Reflector: Identifiable {
    enum Connection: Equatable {
        case connecting
        case connected
        case disconnected(reason: String)
    }

    let id: String
    private(set) var entry: ReflectorEntry
    private(set) var connection = Connection.connecting
    /// Why the last try to connect came to nothing, until one works or the user asks for another.
    private(set) var lastFailure: String?
    /// The reflector's state, while connected.
    private(set) var live: LiveState?
    private(set) var recent: [EndedTransfer] = []
    /// What the reflector counted, as of when it was last asked, and why it couldn't be asked.
    private(set) var counts: ReflectorCounts?
    private(set) var metrics: Metrics?
    private(set) var metricsFailure: String?

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let environment: AppModel.Environment
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    /// The way to a reflector on another machine, while there is one.
    @ObservationIgnored private var tunnel: (any ReflectorTunnel)?
    /// How many times in a row the reflector's state didn't come, and how many of these were over
    /// the tunnel there is.
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var failuresOverTunnel = 0

    /// The run of the reflector the app last had the state of. It stays when the connection ends,
    /// to tell whether the reflector that is there next is the same.
    private(set) var instance = ""
    /// The prompts of this run the user was told of. The reflector has them as seen, which alone
    /// would look as if another client had them.
    @ObservationIgnored private var announced: Set<String> = []
    /// The prompts that were answered and are not closed yet. An answer is given once.
    private(set) var answered: Set<String> = []
    /// How far this Mac's clock is ahead of the reflector's, in seconds.
    private var clockSkew: Int64 = 0

    private static let recentLimit = 100

    /// How long to wait before connecting again, by how many times in a row it has failed. The
    /// first wait is short, for a reflector that restarts. The later ones are longer, and that
    /// matters with socket activation: there a connection is what starts the reflector, so one
    /// that can't start would be started over and over.
    static let retryDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(5)]

    /// How long to wait before logging in over ssh again. Longer than for a socket: a server may
    /// shut out whoever keeps failing to log in.
    static let sshRetryDelays: [Duration] = [.seconds(1), .seconds(5), .seconds(15), .seconds(30), .seconds(60)]

    /// After this many failures over a tunnel that stays up, the socket is looked for again, with
    /// a new login: the reflector may have come back with it elsewhere.
    static let failuresBeforeLookingAgain = 10

    init(_ entry: ReflectorEntry, app: AppModel, environment: AppModel.Environment) {
        id = entry.id
        self.entry = entry
        self.app = app
        self.environment = environment
    }

    /// What the user calls it.
    var title: String { entry.title }

    var remote: RemoteReflector? {
        if case .overSSH(let remote) = entry.place { remote } else { nil }
    }

    /// The path of its control socket, for one on this Mac.
    var socketPath: String? {
        if case .here(let socketPath) = entry.place { socketPath } else { nil }
    }

    /// Where the reflector is, for the user: its socket's path, or the machine it is on.
    var location: String {
        switch entry.place {
        case .here(let socketPath): socketPath
        case .overSSH(let remote): remote.destination
        }
    }

    /// The name among those of all reflectors of what this one has under a name. Each run of each
    /// reflector counts its prompts from one, so outside it, "p1" alone could be anyone's: an
    /// answer has to go to the reflector that asked, and to no later run of it.
    func name(of local: String) -> String { "\(id)/\(run)/\(local)" }

    /// The run as the names have it, which slashes divide.
    var run: String { instance.replacingOccurrences(of: "/", with: "-") }

    // MARK: - What the views show

    var state: ReflectorState? { live?.state }

    var transfers: [Named<Transfer>] {
        named(state?.transfers) { ($0.startedAt, $0.repository) < ($1.startedAt, $1.repository) }
    }

    var prompts: [Named<Prompt>] {
        named(state?.prompts.mapValues(byThisClock)) { $0.askedAt < $1.askedAt }
    }

    /// A prompt with its times as this Mac's clock has them. That of another machine may be off,
    /// and a countdown by it would end too early or too late.
    private func byThisClock(_ prompt: Prompt) -> Prompt {
        guard clockSkew != 0 else { return prompt }
        func moved(_ time: UInt64) -> UInt64 { UInt64(max(0, Int64(clamping: time) + clockSkew)) }
        var prompt = prompt
        prompt.askedAt = moved(prompt.askedAt)
        prompt.expiresAt = moved(prompt.expiresAt)
        return prompt
    }

    var unknownKeys: [Named<UnknownKey>] {
        named(state?.unknownKeys) { $0.lastSeen > $1.lastSeen }
    }

    /// What the access rules refused, the latest first.
    var accessRefusals: [Named<AccessRefusal>] {
        named(state?.accessRefusals) { $0.lastSeen > $1.lastSeen }
    }

    var isConnected: Bool { connection == .connected }

    private func named<Value>(
        _ items: [String: Value]?, by areInOrder: (Value, Value) -> Bool
    ) -> [Named<Value>] {
        (items ?? [:])
            .sorted { areInOrder($0.value, $1.value) || (!areInOrder($1.value, $0.value) && $0.key < $1.key) }
            .map { Named(id: $0.key, value: $0.value) }
    }

    // MARK: - Acting on the reflector

    /// What to ask of the reflector with. With a remote one that is through the tunnel, and never
    /// the reflector on this Mac in its place.
    private func client() throws -> any ControlAPI {
        switch entry.place {
        case .here(let socketPath):
            return environment.client(socketPath)
        case .overSSH(let remote):
            guard let tunnel, tunnel.isOpen else { throw TunnelFailure.ended(remote.destination, said: "") }
            return environment.client(tunnel.socketPath)
        }
    }

    func terminate(transfer id: String) {
        perform("terminate transfer \(id)") { try await $0.terminateTransfer(id: id) }
    }

    /// Answers a prompt that waits, once. Anything else is no answer: what the button was of may
    /// be over by the time the click gets here.
    func answer(prompt id: String, _ answer: PromptAnswer) {
        guard let prompt = state?.prompts[id], !answered.contains(id) else {
            Log.prompts.notice("An answer to \(id, privacy: .public), which waits for none, was left alone")
            return
        }
        answered.insert(id)
        let failing = { [self] (why: String) in
            answered.remove(id)
            return String(
                localized: "Your answer to \(prompt.identity) for \(prompt.repository) didn't arrive. \(why)")
        }
        perform("\(answer.rawValue) prompt \(id)", failing: failing) { try await $0.answerPrompt(id: id, answer) }
    }

    /// Answers a prompt whose button was clicked. A click just after the prompts moved was meant
    /// for what was under the pointer before.
    func click(_ answer: PromptAnswer, onPrompt id: String) {
        guard app.promptsAreStill else {
            Log.prompts.notice("A click on \(id, privacy: .public) as the prompts moved was left alone")
            return
        }
        self.answer(prompt: id, answer)
    }

    func forget(unknownKey id: String) {
        perform("forget unknown key \(id)") { try await $0.forgetUnknownKey(id: id) }
    }

    func forget(accessRefusal id: String) {
        perform("forget access refusal \(id)") { try await $0.forgetAccessRefusal(id: id) }
    }

    /// - Parameters:
    ///   - name: what is done, for the log. It names things by the reflector's ids.
    ///   - failing: what to tell the user when it fails, given why.
    private func perform(
        _ name: String, failing: @escaping (String) -> String = { $0 },
        _ action: @escaping @Sendable (any ControlAPI) async throws -> Void
    ) {
        // The reflector that is there now, whichever place this one has gone to by the time this
        // runs.
        let client = Result { try client() }
        Task {
            do {
                try await action(client.get())
                Log.actions.notice("Done: \(name, privacy: .public)")
            } catch {
                Log.actions.error("Couldn't \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                app.failed(app.labelled(failing(error.localizedDescription), of: self))
            }
        }
    }

    /// Asks the reflector what it counted. What it said before stays if it can't say now.
    func refreshMetrics() async {
        do {
            let metrics = try await client().metrics()
            // Only what changed: a pane that shows these is drawn anew when they are set.
            if metrics != self.metrics {
                self.metrics = metrics
                counts = ReflectorCounts(metrics)
            }
            metricsFailure = nil
        } catch is CancellationError {
            // Nobody waits for them any more: the reflector failed at nothing.
        } catch {
            metricsFailure = error.localizedDescription
            Log.connection.error("No metrics: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Keeping in step

    /// Takes what the user changed of it. Only another place takes another connection.
    func update(_ entry: ReflectorEntry) {
        let moves = entry.place != self.entry.place
        self.entry = entry
        guard moves else { return }
        // Nothing of the one that was there is this one's.
        live = nil
        forgetRun()
        clockSkew = 0
        metrics = nil
        counts = nil
        metricsFailure = nil
        start()
    }

    /// What is known of the run there was is of no use for the next, which counts from one again.
    private func forgetRun() {
        instance = ""
        recent.removeAll()
        announced.removeAll()
        answered.removeAll()
    }

    /// Connects, or connects anew.
    func start() {
        // Whatever the user was told of, it is of a connection that is over.
        app.takeBackAll(of: self)
        task?.cancel()
        closeTunnel()
        failures = 0
        lastFailure = nil
        generation += 1
        let generation = generation
        task = Task { await run(generation: generation) }
    }

    /// Ends the connection for good.
    func disconnect() {
        generation += 1
        task?.cancel()
        closeTunnel()
    }

    private func closeTunnel() {
        tunnel?.close()
        tunnel = nil
    }

    /// Follows the reflector's state for as long as this is the current run, connecting again
    /// whenever the stream ends.
    private func run(generation: Int) async {
        while generation == self.generation {
            connection = .connecting
            Log.connection.info("Connecting to the reflector at \(self.location)")
            var reason = String(localized: "The reflector closed the connection.")
            do {
                try await openTunnel(generation: generation)
                let client = try client()
                for try await message in client.stream(answersPrompts: app.answersPrompts) {
                    guard generation == self.generation else { return }
                    try handle(message, client: client)
                }
            } catch is LiveState.RevisionGap {
                reason = String(localized: "Missed a change; asking for the state again.")
            } catch {
                reason = error.localizedDescription
            }
            guard generation == self.generation else { return }
            // Over ssh, all the client sees is a socket that closed: ssh knows why.
            if let trouble = tunnel?.takeTrouble() { reason = trouble }
            let waited = (state?.prompts ?? [:]).keys
            for prompt in waited { app.takeBack(name(of: prompt)) }
            if !waited.isEmpty { app.promptsMoved() }
            live = nil
            Log.connection.error(
                "Not connected to \(self.location), after \(self.failures) failures in a row: \(reason, privacy: .public)"
            )
            connection = .disconnected(reason: reason)
            lastFailure = reason
            if let remote, remote.socketPath.isEmpty, tunnel?.isOpen == true {
                failuresOverTunnel += 1
                if failuresOverTunnel >= Self.failuresBeforeLookingAgain { closeTunnel() }
            }
            // A tunnel that is still there is used again, and costs no login.
            let logsIn = remote != nil && tunnel?.isOpen != true
            let delays = logsIn ? Self.sshRetryDelays : Self.retryDelays
            let delay = delays[min(failures, delays.count - 1)]
            failures += 1
            await environment.pause(delay)
        }
    }

    /// Makes the way to a remote reflector, unless it is there already.
    private func openTunnel(generation: Int) async throws {
        guard let remote, tunnel?.isOpen != true else { return }
        closeTunnel()
        let opened = try await environment.openTunnel(remote)
        guard generation == self.generation else {
            opened.close()
            throw CancellationError()
        }
        tunnel = opened
        failuresOverTunnel = 0
    }

    private func handle(_ message: Message, client: any ControlAPI) throws {
        switch message {
        case .snapshot(let snapshot):
            if instance != snapshot.instance {
                if !instance.isEmpty { app.dropNotices(of: self) }
                forgetRun()
                instance = snapshot.instance
            }
            answered.removeAll()
            live = LiveState(snapshot)
            if !snapshot.state.prompts.isEmpty { app.promptsMoved() }
            Log.connection.notice(
                "Connected to \(self.location): instance \(snapshot.instance, privacy: .public), \(snapshot.state.prompts.count) prompts, \(snapshot.state.transfers.count) transfers"
            )
            connection = .connected
            failures = 0
            failuresOverTunnel = 0
            lastFailure = nil
            for (id, prompt) in snapshot.state.prompts where !prompt.seen || announced.contains(id) {
                received(prompt: id, prompt, client: client)
            }

        case .change(let change, let revision):
            guard var updated = live else { return }
            switch change {
            case .transferEnded(let id, let relayed, let ending):
                if let transfer = updated.state.transfers[id] {
                    recent.insert(
                        EndedTransfer(
                            id: "\(updated.instance)/\(id)", transfer: transfer, relayed: relayed,
                            ending: ending, endedAt: environment.now()),
                        at: 0)
                    if recent.count > Self.recentLimit { recent.removeLast() }
                }
            case .promptOpened(let id, let prompt):
                // It was asked just now, whatever the clock of the other machine says. A second or
                // two is the time it took to get here.
                if remote != nil {
                    let skew = Int64(environment.now().timeIntervalSince1970) - Int64(clamping: prompt.askedAt)
                    clockSkew = abs(skew) > 2 ? skew : 0
                }
                app.promptsMoved()
                received(prompt: id, prompt, client: client)
            case .promptClosed(let id, let outcome):
                Log.prompts.notice(
                    "Prompt \(id, privacy: .public) closed: \(String(describing: outcome), privacy: .public)")
                app.takeBack(name(of: id))
                app.promptsMoved()
                announced.remove(id)
                answered.remove(id)
            // Once for each: the same key offered again, or the same request refused again,
            // is the one the user was already told of.
            case .unknownKeySeen(let id, let key):
                if updated.state.unknownKeys[id] == nil {
                    app.tell(AppModel.notice(of: key), .unknownKeys, name: Notice.name(ofUnknownKey: id), of: self)
                }
            case .unknownKeyForgotten(let id):
                app.dismiss(notice: name(of: Notice.name(ofUnknownKey: id)))
            case .accessRefusalSeen(let id, let refusal):
                if updated.state.accessRefusals[id] == nil {
                    app.tell(AppModel.notice(of: refusal), .refusals, name: Notice.name(ofRefusal: id), of: self)
                }
            case .accessRefusalForgotten(let id):
                app.dismiss(notice: name(of: Notice.name(ofRefusal: id)))
            default:
                break
            }
            try updated.apply(change, revision: revision)
            live = updated
        }
    }

    /// A prompt came in: the reflector is told so, or it gives up on the prompt within seconds.
    private func received(prompt id: String, _ prompt: Prompt, client: any ControlAPI) {
        guard app.answersPrompts else { return }
        Log.prompts.notice(
            "Prompt \(id, privacy: .public): \(prompt.identity) wants \(prompt.service.rawValue, privacy: .public) of \(prompt.repository) from \(prompt.peer)"
        )
        announced.insert(id)
        if !prompt.seen {
            Task {
                do {
                    try await client.markPromptSeen(id: id)
                } catch {
                    // The reflector gives up on a prompt nobody says they saw.
                    Log.prompts.error(
                        "Couldn't say prompt \(id, privacy: .public) was seen: \(error.localizedDescription, privacy: .public)"
                    )
                }
            }
        }
        app.tell(ofPrompt: id, byThisClock(prompt), of: self)
    }
}
