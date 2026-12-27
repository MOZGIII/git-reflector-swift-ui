import Foundation
import ReflectorKit
import Testing

@testable import GitReflector

/// Stands in for a reflector: the test says what each stream carries and sees what was asked.
nonisolated final class FakeReflector: ControlAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [AsyncThrowingStream<Message, any Error>.Continuation] = []
    private var answering: [Bool] = []
    private var asked: [String] = []
    private var refusal: (any Error)?
    private var counted = Metrics()
    private var countings = 0

    /// What the reflector says it counted, and how many times it was asked.
    var metrics: Metrics {
        get { lock.withLock { counted } }
        set { lock.withLock { counted = newValue } }
    }
    var metricsAsked: Int { lock.withLock { countings } }

    /// Not kept among the requests: the app asks for these over and over.
    func metrics() async throws -> Metrics {
        try lock.withLock {
            countings += 1
            if let refusal { throw refusal }
            return counted
        }
    }

    /// Whether each stream opened so far was opened by a client that answers prompts.
    var streams: [Bool] { lock.withLock { answering } }
    /// What was asked of the reflector besides the stream, in order.
    var requests: [String] { lock.withLock { asked } }

    func stream(answersPrompts: Bool) -> AsyncThrowingStream<Message, any Error> {
        let (stream, continuation) = AsyncThrowingStream<Message, any Error>.makeStream()
        lock.withLock {
            continuations.append(continuation)
            answering.append(answersPrompts)
        }
        return stream
    }

    /// Sends a message on the stream opened last.
    func send(_ message: Message) {
        _ = lock.withLock { continuations.last }?.yield(message)
    }

    /// The same to every stream, where one fake stands for several reflectors.
    func sendToAll(_ message: Message) {
        for continuation in lock.withLock({ continuations }) { continuation.yield(message) }
    }

    /// Ends the stream opened last, as a reflector that goes away does.
    func close(with error: (any Error)? = nil) {
        lock.withLock { continuations.last }?.finish(throwing: error)
    }

    /// Makes everything asked from here on fail.
    func refuse(with error: any Error) {
        lock.withLock { refusal = error }
    }

    private func record(_ request: String) throws {
        try lock.withLock {
            asked.append(request)
            if let refusal { throw refusal }
        }
    }

    func terminateTransfer(id: String) async throws { try record("terminate \(id)") }
    func markPromptSeen(id: String) async throws { try record("seen \(id)") }
    func answerPrompt(id: String, _ answer: PromptAnswer) async throws { try record("\(answer.rawValue) \(id)") }
    func forgetUnknownKey(id: String) async throws { try record("forget \(id)") }
    func forgetAccessRefusal(id: String) async throws { try record("forget refusal \(id)") }
}

/// The app names what it tells of by the reflector it is of and that reflector's run. Most tests
/// have one reflector, the first, and one run, "one": they say "p1" for its "main/one/p1", and
/// "other/p1" for that of the second reflector, which is named "other" and is in its run "two".
nonisolated enum FirstReflector {
    static func short(_ name: String) -> String {
        for (prefix, short) in [(ReflectorEntry.firstID + "/one/", ""), ("other/two/", "other/")]
        where name.hasPrefix(prefix) {
            return short + name.dropFirst(prefix.count)
        }
        return name
    }

    static func full(_ name: String) -> String {
        if name.hasPrefix(ReflectorEntry.firstID + "/") || name.hasPrefix("other/two/") { return name }
        if name.hasPrefix("other/") { return "other/two/" + name.dropFirst("other/".count) }
        return ReflectorEntry.firstID + "/one/" + name
    }
}

/// Settings that are kept nowhere. Those of macOS leave a file behind for every name there was.
nonisolated final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    init() { super.init(suiteName: nil)! }

    override func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    override func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
    override func removeObject(forKey key: String) { set(nil as Any?, forKey: key) }
    override func set(_ value: Bool, forKey key: String) { set(value as Any?, forKey: key) }
    override func set(_ value: Int, forKey key: String) { set(value as Any?, forKey: key) }
    override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    override func array(forKey key: String) -> [Any]? { object(forKey: key) as? [Any] }
    override func bool(forKey key: String) -> Bool { object(forKey: key) as? Bool ?? false }
    override func integer(forKey key: String) -> Int { object(forKey: key) as? Int ?? 0 }
}

/// The model as the tests with one reflector use it.
extension AppModel {
    var connection: Reflector.Connection { selected.connection }
    var isConnected: Bool { selected.isConnected }
    var lastFailure: String? { selected.lastFailure }
    var live: LiveState? { selected.live }
    var state: ReflectorState? { selected.state }
    var transfers: [Named<Transfer>] { selected.transfers }
    var recent: [EndedTransfer] { selected.recent }
    var prompts: [Named<Prompt>] { selected.prompts }
    var unknownKeys: [Named<UnknownKey>] { selected.unknownKeys }
    var accessRefusals: [Named<AccessRefusal>] { selected.accessRefusals }
    var metrics: Metrics? { selected.metrics }
    var counts: ReflectorCounts? { selected.counts }
    var metricsFailure: String? { selected.metricsFailure }

    func terminate(transfer id: String) { selected.terminate(transfer: id) }
    func answer(prompt id: String, _ answer: PromptAnswer) { selected.answer(prompt: id, answer) }
    func forget(unknownKey id: String) { selected.forget(unknownKey: id) }
    func forget(accessRefusal id: String) { selected.forget(accessRefusal: id) }
    func refreshMetrics() async { await selected.refreshMetrics() }
    func reconnect() { selected.start() }

    func move(to place: ReflectorPlace) {
        var entry = selected.entry
        entry.place = place
        update(entry)
    }
}

/// Stands in for the Live Activities of macOS.
nonisolated final class FakeActivities: PromptActivityShowing, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var problem: LiveActivityTrouble?
    private var failure: String?
    private var ended = 0

    var events: [String] { lock.withLock { log } }
    /// How many times every activity was ended, as when the app starts.
    var clearings: Int { lock.withLock { ended } }

    /// The token each activity was given, in the order they were shown.
    var tokens: [String] { lock.withLock { given } }
    private var given: [String] = []

    var trouble: LiveActivityTrouble? {
        get { lock.withLock { problem } }
        set { lock.withLock { problem = newValue } }
    }

    /// What macOS says when asked to start one, from here on.
    func fail(with reason: String?) { lock.withLock { failure = reason } }

    func show(
        id: String, prompt: Prompt, of reflector: String?, token: String,
        onFailure: @escaping @Sendable (String) -> Void
    ) {
        let failure = lock.withLock {
            log.append("show \(FirstReflector.short(id))")
            given.append(token)
            return self.failure
        }
        if let failure { onFailure(failure) }
    }

    func show(id: String, notice: Notice, token: String, onFailure: @escaping @Sendable (String) -> Void) {
        let failure = lock.withLock {
            log.append("show \(FirstReflector.short(id))")
            given.append(token)
            return self.failure
        }
        if let failure { onFailure(failure) }
    }

    func end(id: String) { lock.withLock { log.append("end \(FirstReflector.short(id))") } }
    @discardableResult func endAll() -> Task<Void, Never> {
        lock.withLock { ended += 1 }
        return Task {}
    }
}

nonisolated final class FakeNotifier: PromptNotifying, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var answer: (@Sendable (String, PromptAnswer) -> Void)?

    var events: [String] { lock.withLock { log } }

    func onAnswer(_ answer: @escaping @Sendable (String, PromptAnswer) -> Void) {
        lock.withLock { self.answer = answer }
    }

    /// What the user does when they press a button of a notification.
    func press(_ answer: PromptAnswer, on id: String) {
        lock.withLock { self.answer }?(FirstReflector.full(id), answer)
    }

    /// What macOS is to say it allows, from here on.
    var allows: NotificationPermission {
        get { lock.withLock { permitted } }
        set { lock.withLock { permitted = newValue } }
    }
    private var permitted = NotificationPermission.allowed

    func requestAuthorization(then done: @escaping @Sendable () -> Void) {
        lock.withLock { log.append("authorize") }
        done()
    }

    func permission() async -> NotificationPermission { allows }

    /// What happens when macOS can't show a notification.
    func fail(with reason: String) { lock.withLock { self.failure }?(reason) }
    func onFailure(_ failure: @escaping @Sendable (String) -> Void) { lock.withLock { self.failure = failure } }
    private var failure: (@Sendable (String) -> Void)?
    func post(id: String, prompt: Prompt, of reflector: String?, offering actions: PromptActions) {
        lock.withLock {
            labels.append(reflector)
            log.append("post \(FirstReflector.short(id))")
            offers.append(actions)
        }
    }

    /// The reflector each prompt's notification named, if any, in the order they were posted.
    var reflectors: [String?] { lock.withLock { labels } }
    private var labels: [String?] = []

    /// What each notification offered, in the order they were posted.
    var offered: [PromptActions] { lock.withLock { offers } }
    private var offers: [PromptActions] = []
    func post(id: String, notice: Notice) {
        lock.withLock {
            log.append("notice \(FirstReflector.short(id))")
            told.append(notice)
        }
    }

    /// What each notice said, in the order they were posted.
    var notices: [Notice] { lock.withLock { told } }
    private var told: [Notice] = []

    /// What the user does when they click a notification itself.
    func click(_ id: String) { lock.withLock { self.open }?(FirstReflector.full(id)) }
    func onOpen(_ open: @escaping @Sendable (String) -> Void) { lock.withLock { self.open = open } }
    private var open: (@Sendable (String) -> Void)?

    func withdraw(id: String) { lock.withLock { log.append("withdraw \(FirstReflector.short(id))") } }

    /// How many times every notification was taken back. It isn't among the events: it comes
    /// with every start of the app, which most tests aren't about.
    var clearings: Int { lock.withLock { cleared } }
    private var cleared = 0
    func withdrawAll() { lock.withLock { cleared += 1 } }
}

/// A tunnel that leads nowhere, for as long as it isn't closed.
nonisolated final class FakeTunnel: ReflectorTunnel, @unchecked Sendable {
    let socketPath: String
    let trouble = Box<String?>(nil)
    private let lock = NSLock()
    private var closed = false

    init(_ socketPath: String) { self.socketPath = socketPath }

    var isOpen: Bool { lock.withLock { !closed } }
    func takeTrouble() -> String? { trouble.value }
    func close() { lock.withLock { closed = true } }
}

/// The tunnels a model asked for, and what came of it.
struct FakeTunnels {
    let asked = Box<[RemoteReflector]>([])
    let made = Box<[FakeTunnel]>([])
    let failure = Box<TunnelFailure?>(nil)
    /// Whether the next one is made only once `waiting` is told to go on.
    let waits = Box<Bool>(false)
    let waiting = Box<CheckedContinuation<Void, Never>?>(nil)

    func open(_ remote: RemoteReflector) async throws -> any ReflectorTunnel {
        asked.value.append(remote)
        // A login takes a moment. With none, and with pauses that take no time either, a model
        // that keeps failing would never let anything else have the main thread.
        try? await Task.sleep(for: .milliseconds(1))
        if let failure = failure.value { throw failure }
        if waits.value { await withCheckedContinuation { waiting.value = $0 } }
        let tunnel = FakeTunnel("/tunnel/\(made.value.count + 1)")
        made.value.append(tunnel)
        return tunnel
    }
}

/// A model with a fake reflector behind it, and what it keeps of the world outside.
struct Harness {
    let reflector = FakeReflector()
    /// Another, at `otherSocket`.
    let other = FakeReflector()
    static let otherSocket = "/tmp/another-reflector.sock"
    let notifier = FakeNotifier()
    let activities = FakeActivities()
    /// A git-reflector and a launchd of the test's own.
    let service = FakeService()
    /// What macOS has of the app starting at login.
    let loginItem = Box<LoginItemState>(.off)
    /// What macOS says when asked to change that, and what it has afterwards if it agrees.
    let loginItemFailure = Box<String?>(nil)
    let loginItemNeedsApproval = Box<Bool>(false)
    let defaults: UserDefaults = MemoryDefaults()
    let pauses = Box<[Duration]>([])
    /// How long each Live Activity of a notice was to stay, and whether that time is over
    /// at once or never within a test.
    let timers = Box<[Duration]>([])
    let timersRunOut = Box<Bool>(false)
    let paths = Box<[String]>([])
    let tunnels = FakeTunnels()
    /// What was opened in an editor, and how.
    let opened = Box<[String]>([])
    /// What the editor says went wrong, for whatever is opened from here on.
    let editorFailure = Box<String?>(nil)
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    /// Whether time passes between one look at the clock and the next. It does, by a second, so
    /// that no click comes too soon in the tests that aren't about that.
    let timePasses = Box<Bool>(true)
    private let clock = Box<ContinuousClock.Instant>(.now)
    let mainWindowIsOpen = Box<Bool>(true)

    var environment: AppModel.Environment {
        let now = now
        var environment = AppModel.Environment(
            client: { [reflector, other, paths] path in
                paths.value.append(path)
                return path == Self.otherSocket ? other : reflector
            },
            notifier: { [notifier] onAnswer, onFailure, onOpen in
                notifier.onAnswer(onAnswer)
                notifier.onFailure(onFailure)
                notifier.onOpen(onOpen)
                return notifier
            },
            activities: { [activities] in activities },
            openSettings: { [opened] in opened.value.append("settings: \($0.absoluteString)") },
            pause: { [pauses] in pauses.value.append($0) },
            timer: { [timers, timersRunOut] in
                timers.value.append($0)
                if !timersRunOut.value { try? await Task.sleep(for: .seconds(3600)) }
            },
            now: { now },
            editor: EditorLauncher(
                openWithSystem: { [opened, editorFailure] file, done in
                    opened.value.append("system: \(file.path)")
                    done(editorFailure.value)
                },
                openInApp: { [opened, editorFailure] file, app, done in
                    opened.value.append("app \(app.path): \(file.path)")
                    done(editorFailure.value)
                },
                run: { [opened, editorFailure] line, done in
                    opened.value.append("run: \(line)")
                    done(editorFailure.value)
                }),
            loginItem: LoginItem(
                state: { [loginItem] in loginItem.value },
                set: { [loginItem, loginItemFailure, loginItemNeedsApproval] on in
                    if let failure = loginItemFailure.value { throw Failure(description: failure) }
                    loginItem.value = on ? (loginItemNeedsApproval.value ? .needsApproval : .on) : .off
                }))
        environment.clock = { [clock, timePasses] in
            if timePasses.value { clock.value += .seconds(1) }
            return clock.value
        }
        environment.mainWindowIsOpen = { [mainWindowIsOpen] in mainWindowIsOpen.value }
        environment.service = service.host
        environment.openTunnel = { [tunnels] in try await tunnels.open($0) }
        environment.open = { [opened] in opened.value.append("open: \($0.path)") }
        return environment
    }

    func model() -> AppModel {
        AppModel(defaults: defaults, environment: environment)
    }

    /// A model that has the reflector's state already.
    func connectedModel(_ snapshot: Message = Fixture.snapshot()) async throws -> AppModel {
        let model = model()
        try await eventually { reflector.streams.count == 1 }
        reflector.send(snapshot)
        try await eventually { model.isConnected }
        return model
    }
}

/// What something that failed says of it.
struct Failure: LocalizedError {
    var description: String
    var errorDescription: String? { description }
}

nonisolated final class Box<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}

struct NeverHappened: Error {}

/// Waits for what the model does in its own time.
func eventually(
    _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation, _ holds: () -> Bool
) async throws {
    for _ in 0..<2000 {
        if holds() { return }
        try await Task.sleep(for: .milliseconds(1))
    }
    Issue.record(comment ?? "what was waited for never happened", sourceLocation: sourceLocation)
    throw NeverHappened()
}

enum Fixture {
    /// What a reflector that has been up for a while counted. Without the time its
    /// configuration was loaded at, which reads differently from one time zone to another.
    static let metrics = Metrics(
        text: """
            git_reflector_requests_total{service="git-upload-pack",decision="allow",identity="alice"} 1204
            git_reflector_requests_total{service="git-receive-pack",decision="allow",identity="alice"} 96
            git_reflector_requests_total{service="git-upload-pack",decision="allow",identity="ci"} 3310
            git_reflector_requests_total{service="git-receive-pack",decision="deny",identity="ci"} 7
            git_reflector_requests_total{service="none",decision="error",identity="alice"} 2
            git_reflector_request_duration_seconds_sum{service="git-upload-pack"} 3385.5
            git_reflector_request_duration_seconds_count{service="git-upload-pack"} 4514
            git_reflector_request_duration_seconds_sum{service="git-receive-pack"} 252.35
            git_reflector_request_duration_seconds_count{service="git-receive-pack"} 103
            git_reflector_connections_open 3
            git_reflector_connections_total{result="accepted"} 4630
            git_reflector_connections_total{result="refused"} 4
            git_reflector_logins_total{result="accepted"} 4619
            git_reflector_logins_total{result="unknown_key"} 58
            git_reflector_upstream_connect_duration_seconds_sum 1475.2
            git_reflector_upstream_connect_duration_seconds_count 4610
            git_reflector_upstream_failures_total{reason="timed_out"} 5
            git_reflector_upstream_failures_total{reason="from_the_future"} 1
            git_reflector_relayed_bytes_total{direction="to_upstream"} 734003200
            git_reflector_relayed_bytes_total{direction="to_client"} 52143783936
            git_reflector_config_reloads_total{result="applied"} 6
            git_reflector_config_reloads_total{result="failed"} 1
            git_reflector_build_info{version="0.4.2"} 1
            """)

    static func message(_ json: String) -> Message {
        try! JSONDecoder().decode(Message.self, from: Data(json.utf8))
    }

    /// A reflector with a transfer in progress, a prompt nobody has seen and an unknown key.
    /// Times are given by how long before `now` they are, so that what a view says of them
    /// stays the same for half an hour.
    static func snapshot(instance: String = "one", revision: Int = 1, now: Date = .now) -> Message {
        let now = Int(now.timeIntervalSince1970)
        let hours = 3 * 3600 + 1800
        return message(
            """
            {"type": "snapshot", "instance": "\(instance)", "revision": \(revision), "state": {
              "transfers": {
                "t1": {"identity": "dev-box", "peer": "192.0.2.10:50001", "service": "git-receive-pack",
                       "repository": "git@github.com:myorg/backend", "started_at": \(now - hours),
                       "relayed": {"bytes_to_upstream": 14500000, "bytes_to_client": 3100}},
                "t2": {"identity": "ci-runner", "peer": "192.0.2.20:50002", "service": "git-upload-pack",
                       "repository": "git@github.com:someone/their-lib", "started_at": \(now - hours + 60),
                       "relayed": {"bytes_to_upstream": 905, "bytes_to_client": 6400000}}
              },
              "prompts": {
                "p1": {"identity": "dev-box", "peer": "192.0.2.77:50123", "service": "git-upload-pack",
                       "repository": "git@github.com:someone/their-lib", "asked_at": \(now - 5),
                       "expires_at": \(now + 3600)}
              },
              "unknown_keys": {
                "k1": {"key": "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIStrangerStrangerStrangerStrangerStranger someone@laptop",
                       "fingerprint": "SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s", "attempts": 3,
                       "first_seen": \(now - 2 * hours), "last_seen": \(now - hours),
                       "last_peer": "192.0.2.200:41234", "last_user": "git"}
              },
              "access_refusals": {
                "r1": {"identity": "ci-runner", "repository": "git@github.com:myorg/secrets",
                       "reason": "unknown_repository", "read": true, "write": false, "attempts": 1,
                       "first_seen": \(now - 2 * hours), "last_seen": \(now - hours),
                       "last_peer": "192.0.2.77:50200"},
                "r2": {"identity": "dev-box", "repository": "git@github.com:myorg/backend",
                       "reason": "not_allowed", "read": false, "write": true, "attempts": 5,
                       "first_seen": \(now - 3 * hours), "last_seen": \(now - 2 * hours),
                       "last_peer": "192.0.2.10:50001"}
              },
              "settings": \(settings)
            }}
            """)
    }

    static let settings = """
        {"config_file": "/Users/me/.git-reflector/config.toml",
         "identities": {
           "dev-box": ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMockMockMockMockMockMockMockMockMockMockMock dev-box"],
           "ci-runner": ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICiCiCiCiCiCiCiCiCiCiCiCiCiCiCiCiCiCiCiCiCi ci-1",
                         "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDi ci-2"]},
         "repositories": [
           {"identities": ["dev-box"], "urls": ["git@github.com:myorg/backend", "git@github.com:myorg/frontend"],
            "upstream_credential": "me", "fetch": true, "confirm": true,
            "push": [{"refs": ["refs/heads/main", "refs/heads/master"], "create": false, "update": false, "delete": false},
                     {"refs": ["refs/heads/*"], "create": true, "update": true, "delete": true}]},
           {"identities": ["dev-box", "ci-runner"], "urls": ["git@github.com:someone/their-lib"],
            "upstream_credential": "lib-deploy", "fetch": true, "push": []}],
         "rewrites": [{"path": "/github/*", "url": "git@github.com:*"}, {"path": "/gitlab/*", "url": "git@gitlab.com:*"}],
         "hosts": {"github.com": {"keys": ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"]},
                   "gitlab.com": {"keys": []}},
         "upstream_credentials": {
           "me": [{"agent": "SHA256:nThbg6kXUpJWGl7E1IGOCspRomTxdCARLviKw6E5SY8"}, {"key_file": "/Users/me/.ssh/id_ed25519"}],
           "lib-deploy": [{"key_file": "/Users/me/.ssh/deploy_their_lib", "passphrase_env": "LIB_KEY_PASSPHRASE"}]},
         "upstream_paths": [{"url": "git@github.com:**", "mode": "forge"},
                            {"url": "ssh://git@git.example/srv/git/**", "mode": "filesystem", "case": "sensitive",
                             "git_suffix": "significant"}]}
        """

    static func promptOpened(
        _ id: String, revision: Int, now: Date = Date(timeIntervalSince1970: 1_800_000_000)
    ) -> Message {
        let now = Int(now.timeIntervalSince1970)
        return message(
            """
            {"type": "prompt_opened", "revision": \(revision), "id": "\(id)", "prompt": {
              "identity": "ci-runner", "peer": "192.0.2.78:50124", "service": "git-receive-pack",
              "repository": "git@github.com:myorg/frontend", "asked_at": \(now), "expires_at": \(now + 60)}}
            """)
    }

    static func unknownKeySeen(_ id: String, revision: Int, attempts: Int = 1) -> Message {
        message(
            """
            {"type": "unknown_key_seen", "revision": \(revision), "id": "\(id)", "unknown_key": {
              "key": "ssh-ed25519 AAAAC3Nz another@laptop", "fingerprint": "SHA256:another", "attempts": \(attempts),
              "first_seen": 1800000000, "last_seen": 1800000000, "last_peer": "192.0.2.201:41000",
              "last_user": "git"}}
            """)
    }

    static func accessRefusalSeen(_ id: String, revision: Int, attempts: Int = 1) -> Message {
        message(
            """
            {"type": "access_refusal_seen", "revision": \(revision), "id": "\(id)", "access_refusal": {
              "identity": "dev-box", "repository": "git@github.com:myorg/frontend", "reason": "not_allowed",
              "read": false, "write": true, "attempts": \(attempts), "first_seen": 1800000000,
              "last_seen": 1800000000, "last_peer": "192.0.2.10:50002"}}
            """)
    }

    static func forgotten(_ kind: String, _ id: String, revision: Int) -> Message {
        message(#"{"type": "\#(kind)_forgotten", "revision": \#(revision), "id": "\#(id)"}"#)
    }

    static func promptClosed(_ id: String, revision: Int) -> Message {
        message(#"{"type": "prompt_closed", "revision": \#(revision), "id": "\#(id)", "outcome": "allowed"}"#)
    }

    static func transferEnded(_ id: String, revision: Int) -> Message {
        message(
            """
            {"type": "transfer_ended", "revision": \(revision), "id": "\(id)",
             "relayed": {"bytes_to_upstream": 20000000, "bytes_to_client": 4000},
             "ending": {"outcome": "finished", "exit_status": 0}}
            """)
    }
}
