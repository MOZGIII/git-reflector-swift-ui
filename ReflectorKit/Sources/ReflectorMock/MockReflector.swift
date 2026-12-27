public import Foundation

/// A stand-in for git-reflector's control API, on a Unix socket: for running the app with no
/// reflector, and for tests, which say what its state is and see what was asked of it.
///
/// It keeps the state as the JSON the API gives, and tells every client that follows it of each
/// change, as the reflector does.
public final class MockReflector: @unchecked Sendable {
    public typealias JSON = [String: Any]

    public enum Failure: Error {
        case socketPathTooLong(String)
        case system(String, errno: Int32)
    }

    public let socketPath: String

    private let lock = NSRecursiveLock()
    private let started = NSCondition()
    private var isStarted = true
    private var state: JSON
    private var revision = 0
    private var instance = "mock-\(UUID().uuidString.prefix(8))"
    private var counter = 0
    private var listener: Int32 = -1
    /// Signalled by the thread that takes connections once it has let go of the socket.
    private var stopped: DispatchSemaphore?
    /// The clients that follow the state, by their connection, with whether each answers prompts.
    private var followers: [Int32: Bool] = [:]
    private var asked: [String] = []
    private var refusal: (status: Int, code: String, message: String)?
    private var page = MockReflector.metricsPage
    private var simulates = false
    private var log: (@Sendable (String) -> Void)?

    public init(socketPath: String, state: JSON = MockReflector.state()) {
        self.socketPath = socketPath
        self.state = state
    }

    deinit { stop() }

    /// The run it is in, as it tells its clients.
    public var run: String { lock.withLock { instance } }

    // MARK: - Running

    /// Listens on the socket, in place of whatever was at its path.
    public func start() throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(socketPath.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw Failure.socketPathTooLong(socketPath)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure.system("socket", errno: errno) }
        unlink(socketPath)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(socketPath, 0o600) == 0, listen(descriptor, 16) == 0 else {
            let code = errno
            close(descriptor)
            throw Failure.system("bind", errno: code)
        }
        let stopped = DispatchSemaphore(value: 0)
        lock.withLock {
            listener = descriptor
            self.stopped = stopped
        }
        note("mock reflector on \(socketPath)")

        // The socket is closed here and nowhere else. Closed from another thread, its number
        // could go to a socket opened meanwhile, and this would take that one's connections.
        Thread.detachNewThread { [self] in
            while lock.withLock({ listener == descriptor }) {
                var waiting = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                guard poll(&waiting, 1, 20) > 0 else { continue }
                let connection = accept(descriptor, nil, nil)
                guard connection >= 0 else { continue }
                var on: Int32 = 1
                setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                Thread.detachNewThread { [self] in serve(connection) }
            }
            close(descriptor)
            stopped.signal()
        }
    }

    /// Stops listening, takes the socket away and drops every client.
    public func stop() {
        let stopped = lock.withLock { () -> DispatchSemaphore? in
            defer {
                listener = -1
                self.stopped = nil
            }
            return listener >= 0 ? self.stopped : nil
        }
        guard let stopped else { return }
        unlink(socketPath)
        dropFollowers()
        finishStarting()
        stopped.wait()
    }

    /// What a reflector that restarts does to its clients: their streams end, and the state they
    /// get next is that of another run. The socket stays, as it does with socket activation.
    public func restart(with state: JSON? = nil) {
        lock.withLock {
            instance = "mock-\(UUID().uuidString.prefix(8))"
            revision = 0
            if let state { self.state = state }
        }
        dropFollowers()
    }

    /// Takes connections and answers none, as a socket does that the service manager listens on
    /// while the reflector isn't up yet, until `finishStarting`.
    public func beginStarting() {
        started.withLock { isStarted = false }
    }

    public func finishStarting() {
        started.withLock {
            isStarted = true
            started.broadcast()
        }
    }

    /// Calls `log` with a line for each thing that happens, as the reflector's log would have.
    public func logs(to log: @escaping @Sendable (String) -> Void) {
        lock.withLock { self.log = log }
    }

    // MARK: - What tests look at and do

    /// What was asked of the reflector besides its state, in order: `POST /prompts/p1 {"answer":"allow"}`.
    public var requests: [String] { lock.withLock { asked } }

    /// Makes the reflector refuse whatever is asked of it from here on, besides its state,
    /// with this error. `nil` has it do as it is asked again.
    public func refuse(with error: (status: Int, code: String, message: String)?) {
        lock.withLock { refusal = error }
    }

    /// The page `GET /metrics` gives, in the Prometheus text format.
    public var metrics: String {
        get { lock.withLock { page } }
        set { lock.withLock { page = newValue } }
    }

    /// How many clients follow the state now.
    public var followerCount: Int { lock.withLock { followers.count } }

    /// How many of them answer prompts.
    public var answeringFollowerCount: Int { lock.withLock { followers.values.count { $0 } } }

    /// Makes a change to the state, a message of the stream without its revision, and tells
    /// every client that follows the state.
    public func change(_ message: JSON) {
        lock.withLock {
            revision += 1
            let id = message["id"] as? String ?? ""
            switch message["type"] as? String {
            case "transfer_started": set("transfers", id, message["transfer"])
            case "transfer_progressed": update("transfers", id) { $0["relayed"] = message["relayed"] }
            case "transfer_ended": set("transfers", id, nil)
            case "unknown_key_seen": set("unknown_keys", id, message["unknown_key"])
            case "unknown_key_forgotten": set("unknown_keys", id, nil)
            case "access_refusal_seen": set("access_refusals", id, message["access_refusal"])
            case "access_refusal_forgotten": set("access_refusals", id, nil)
            case "prompt_opened": set("prompts", id, message["prompt"])
            case "prompt_seen": update("prompts", id) { $0["seen"] = true }
            case "prompt_closed": set("prompts", id, nil)
            case "settings_changed": state["settings"] = message["settings"]
            default: break
            }
            var line = message
            line["revision"] = revision
            let chunk = Self.chunk(Self.text(line))
            for follower in followers.keys { Self.write(chunk, to: follower) }
        }
    }

    /// Opens a prompt, as a request does that a rule wants confirmed, and gives its name.
    @discardableResult
    public func openPrompt(
        identity: String, repository: String, service: String = "git-upload-pack", expiresIn seconds: Int = 60
    ) -> String {
        let id = newID("p")
        let now = Int(Date.now.timeIntervalSince1970)
        change([
            "type": "prompt_opened", "id": id,
            "prompt": [
                "identity": identity, "peer": "192.0.2.77:50123", "service": service, "repository": repository,
                "asked_at": now, "expires_at": now + seconds,
            ],
        ])
        return id
    }

    /// Starts a transfer and gives its name.
    @discardableResult
    public func startTransfer(identity: String, repository: String, service: String = "git-upload-pack") -> String {
        let id = newID("t")
        change([
            "type": "transfer_started", "id": id,
            "transfer": [
                "identity": identity, "peer": "192.0.2.\(Int.random(in: 2...250)):\(Int.random(in: 40000...60000))",
                "service": service, "repository": repository, "started_at": Int(Date.now.timeIntervalSince1970),
                "relayed": ["bytes_to_upstream": 0, "bytes_to_client": 0],
            ],
        ])
        return id
    }

    // MARK: - Serving

    private func serve(_ connection: Int32) {
        defer { close(connection) }
        guard let request = Self.readRequest(from: connection) else { return }
        started.withLock { while !isStarted { started.wait() } }

        if request.method == "GET", request.path.split(separator: "?").first == "/state/stream" {
            let answers = request.path.contains("prompts=true")
            lock.withLock {
                Self.write(
                    Data(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/x-ndjson\r\nTransfer-Encoding: chunked\r\n\r\n"
                            .utf8)
                        + Self.chunk(Self.text(snapshot)),
                    to: connection)
                followers[connection] = answers
            }
            note("stream opened (\(answers ? "answers prompts" : "watches"))")
            // The client says nothing more: this waits for it, or for `dropFollowers`, to end it.
            var byte: UInt8 = 0
            while read(connection, &byte, 1) > 0 {}
            lock.withLock { followers[connection] = nil }
            note("stream closed")
            return
        }

        let (status, body) = lock.withLock { answer(request) }
        note("\(request.method) \(request.path) \(request.body) -> \(status)")
        var head = "HTTP/1.1 \(status) Mock\r\nConnection: close\r\n"
        let type = request.path == "/metrics" ? "text/plain; version=0.0.4" : "application/json"
        if status != 204 { head += "Content-Type: \(type)\r\nContent-Length: \(body.utf8.count)\r\n" }
        Self.write(Data((head + "\r\n" + (status == 204 ? "" : body)).utf8), to: connection)
    }

    private var snapshot: JSON {
        ["type": "snapshot", "instance": instance, "revision": revision, "state": state]
    }

    /// The status and the body of the answer to a request that isn't for the stream.
    private func answer(_ request: Request) -> (Int, String) {
        let parts =
            request.path.split(separator: "?").first?.split(separator: "/")
            .map { $0.removingPercentEncoding ?? String($0) } ?? []
        if request.method == "GET", parts == ["state"] { return (200, Self.text(snapshot)) }
        // Not kept among what was asked: a client asks for these over and over.
        if request.method == "GET", parts == ["metrics"] { return (200, page) }
        asked.append(
            request.body.isEmpty
                ? "\(request.method) \(request.path)" : "\(request.method) \(request.path) \(request.body)")
        if let refusal { return Self.error(refusal.status, refusal.code, refusal.message) }

        switch (request.method, parts.first, parts.count) {
        case ("DELETE", "transfers", 2):
            guard let transfer = item("transfers", parts[1]) else {
                return Self.error(404, "no_such_transfer", "no transfer \(parts[1]) is in progress")
            }
            change([
                "type": "transfer_ended", "id": parts[1], "relayed": transfer["relayed"] ?? [:],
                "ending": ["outcome": "terminated"],
            ])
            return (202, "")

        case ("DELETE", "unknown-keys", 2):
            guard item("unknown_keys", parts[1]) != nil else {
                return Self.error(404, "no_such_unknown_key", "no unknown key \(parts[1]) is kept")
            }
            change(["type": "unknown_key_forgotten", "id": parts[1]])
            return (204, "")

        case ("DELETE", "access-refusals", 2):
            guard item("access_refusals", parts[1]) != nil else {
                return Self.error(404, "no_such_access_refusal", "no access refusal \(parts[1]) is kept")
            }
            change(["type": "access_refusal_forgotten", "id": parts[1]])
            return (204, "")

        case ("POST", "prompts", 2), ("POST", "prompts", 3):
            guard let prompt = item("prompts", parts[1]) else {
                return Self.error(404, "no_such_prompt", "no prompt \(parts[1]) waits for an answer")
            }
            if parts.count == 3 {
                guard parts[2] == "seen" else { break }
                if prompt["seen"] as? Bool != true { change(["type": "prompt_seen", "id": parts[1]]) }
                return (204, "")
            }
            guard let body = try? JSONSerialization.jsonObject(with: Data(request.body.utf8)) as? JSON,
                let answer = body["answer"] as? String, answer == "allow" || answer == "deny"
            else { return Self.error(400, "invalid_body", "the body isn't an answer") }
            change(["type": "prompt_closed", "id": parts[1], "outcome": answer == "allow" ? "allowed" : "denied"])
            if answer == "allow" {
                let identity = prompt["identity"] as? String ?? ""
                let repository = prompt["repository"] as? String ?? ""
                let service = prompt["service"] as? String ?? ""
                if simulates {
                    Thread.detachNewThread { [self] in
                        runTransfer(identity: identity, repository: repository, service: service)
                    }
                } else {
                    startTransfer(identity: identity, repository: repository, service: service)
                }
            }
            return (204, "")

        default:
            break
        }
        return Self.error(404, "not_found", "nothing is served at \(request.path)")
    }

    private func dropFollowers() {
        lock.withLock {
            for follower in followers.keys {
                Self.write(Data("0\r\n\r\n".utf8), to: follower)
                shutdown(follower, SHUT_RDWR)
            }
        }
    }

    private func note(_ line: String) {
        lock.withLock { log }?(line)
    }

    // MARK: - The state

    private func newID(_ prefix: String) -> String {
        lock.withLock {
            // The state it was started with has names of the same kind, `t1` among them.
            let taken = Set(
                ["transfers", "prompts", "unknown_keys", "access_refusals"].flatMap {
                    (state[$0] as? JSON)?.keys.map(\.self) ?? []
                })
            repeat { counter += 1 } while taken.contains("\(prefix)\(counter)")
            return "\(prefix)\(counter)"
        }
    }

    private func item(_ kind: String, _ id: String) -> JSON? {
        (state[kind] as? JSON)?[id] as? JSON
    }

    private func set(_ kind: String, _ id: String, _ value: Any?) {
        var items = state[kind] as? JSON ?? [:]
        items[id] = value
        state[kind] = items
    }

    private func update(_ kind: String, _ id: String, _ change: (inout JSON) -> Void) {
        guard var value = item(kind, id) else { return }
        change(&value)
        set(kind, id, value)
    }

    // MARK: - Things that happen by themselves

    /// Makes things happen for as long as the reflector runs: transfers that start, progress and
    /// end, a prompt every so often, and an unknown key. For running the app by hand.
    public func simulate() {
        lock.withLock { simulates = true }
        let now = Int(Date.now.timeIntervalSince1970)
        change([
            "type": "unknown_key_seen", "id": newID("k"),
            "unknown_key": Self.unknownKey(firstSeen: now - 3600, lastSeen: now - 40),
        ])
        change([
            "type": "access_refusal_seen", "id": newID("r"),
            "access_refusal": Self.accessRefusal(
                identity: "dev-box", repository: "git@github.com:myorg/backend", reason: "not_allowed", write: true,
                firstSeen: now - 900, lastSeen: now - 20),
        ])
        Thread.detachNewThread { [self] in
            var tick = 0
            while lock.withLock({ listener >= 0 }) {
                tick += 1
                let identity = Self.identities.randomElement()!
                let repository = Self.repositories.randomElement()!
                let service = ["git-upload-pack", "git-upload-pack", "git-receive-pack"].randomElement()!
                let asks = tick % 5 == 0
                Thread.detachNewThread { [self] in
                    if asks {
                        runPrompt(identity: identity, repository: repository, service: service)
                    } else {
                        runTransfer(identity: identity, repository: repository, service: service)
                    }
                }
                Thread.sleep(forTimeInterval: .random(in: 2...5))
            }
        }
    }

    private func runTransfer(identity: String, repository: String, service: String) {
        let id = startTransfer(identity: identity, repository: repository, service: service)
        var toUpstream = 0
        var toClient = 0
        for _ in 0..<Int.random(in: 4...40) {
            Thread.sleep(forTimeInterval: 0.5)
            guard lock.withLock({ item("transfers", id) != nil }) else { return }  // terminated
            let much = Int.random(in: 10_000...2_000_000)
            let little = Int.random(in: 10...400)
            toUpstream += service == "git-receive-pack" ? much : little
            toClient += service == "git-receive-pack" ? little : much
            change([
                "type": "transfer_progressed", "id": id,
                "relayed": ["bytes_to_upstream": toUpstream, "bytes_to_client": toClient],
            ])
        }
        let ending: JSON =
            Int.random(in: 0..<100) < 15
            ? ["outcome": "failed", "reason": "the upstream closed the connection"]
            : ["outcome": "finished", "exit_status": 0]
        lock.withLock {
            guard item("transfers", id) != nil else { return }
            change([
                "type": "transfer_ended", "id": id,
                "relayed": ["bytes_to_upstream": toUpstream, "bytes_to_client": toClient], "ending": ending,
            ])
        }
    }

    private func runPrompt(identity: String, repository: String, service: String) {
        guard lock.withLock({ followers.values.contains(true) }) else { return }  // nobody to ask
        let id = openPrompt(identity: identity, repository: repository, service: service)
        // A prompt no client says it has is given up on, and one nobody answers runs out.
        Thread.sleep(forTimeInterval: 5)
        lock.withLock {
            if let prompt = item("prompts", id), prompt["seen"] as? Bool != true {
                change(["type": "prompt_closed", "id": id, "outcome": "unseen"])
            }
        }
        Thread.sleep(forTimeInterval: 55)
        lock.withLock {
            if item("prompts", id) != nil { change(["type": "prompt_closed", "id": id, "outcome": "unanswered"]) }
        }
    }

    // MARK: - Bytes

    private struct Request {
        var method: String
        var path: String
        var body: String
    }

    private static func readRequest(from connection: Int32) -> Request? {
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let separator = Data("\r\n\r\n".utf8)
        var headEnd: Data.Index?
        while headEnd == nil {
            let count = read(connection, &buffer, buffer.count)
            guard count > 0 else { return nil }
            received.append(buffer, count: count)
            headEnd = received.range(of: separator)?.upperBound
        }
        guard let headEnd else { return nil }
        let lines = String(decoding: received[..<headEnd], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2 else { return nil }
        var length = 0
        for line in lines.dropFirst() {
            let field = line.split(separator: ":", maxSplits: 1)
            if field.count == 2, field[0].lowercased() == "content-length" {
                length = Int(field[1].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        var body = Data(received[headEnd...])
        while body.count < length {
            let count = read(connection, &buffer, buffer.count)
            guard count > 0 else { return nil }
            body.append(buffer, count: count)
        }
        return Request(method: String(first[0]), path: String(first[1]), body: String(decoding: body, as: UTF8.self))
    }

    private static func write(_ data: Data, to connection: Int32) {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = Darwin.write(connection, bytes.baseAddress! + sent, bytes.count - sent)
                guard count > 0 else { return }
                sent += count
            }
        }
    }

    /// A line of the stream as a chunk of a chunked body.
    private static func chunk(_ line: String) -> Data {
        let data = Data((line + "\n").utf8)
        return Data("\(String(data.count, radix: 16))\r\n".utf8) + data + Data("\r\n".utf8)
    }

    private static func text(_ json: JSON) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]), as: UTF8.self)
    }

    private static func error(_ status: Int, _ code: String, _ message: String) -> (Int, String) {
        (status, text(["error": ["code": code, "message": message]]))
    }
}

// MARK: - Something to show

extension MockReflector {
    static let repositories = [
        "git@github.com:myorg/backend", "git@github.com:myorg/frontend", "git@github.com:someone/their-lib",
        "git@gitlab.com:group/subgroup/project",
    ]
    static let identities = ["dev-box", "ci-runner"]

    /// A page of metrics as a reflector that has been up for a while gives it.
    public static let metricsPage = """
        # HELP git_reflector_requests_total Requests that ended.
        # TYPE git_reflector_requests_total counter
        git_reflector_requests_total{service="git-upload-pack",decision="allow",identity="alice"} 1204
        git_reflector_requests_total{service="git-receive-pack",decision="allow",identity="alice"} 96
        git_reflector_requests_total{service="git-upload-pack",decision="allow",identity="ci"} 3310
        git_reflector_requests_total{service="git-receive-pack",decision="deny",identity="ci"} 7
        git_reflector_requests_total{service="none",decision="error",identity="alice"} 2
        # TYPE git_reflector_request_duration_seconds histogram
        git_reflector_request_duration_seconds_bucket{service="git-upload-pack",le="1"} 4000
        git_reflector_request_duration_seconds_bucket{service="git-upload-pack",le="+Inf"} 4514
        git_reflector_request_duration_seconds_sum{service="git-upload-pack"} 3385.5
        git_reflector_request_duration_seconds_count{service="git-upload-pack"} 4514
        git_reflector_request_duration_seconds_bucket{service="git-receive-pack",le="+Inf"} 103
        git_reflector_request_duration_seconds_sum{service="git-receive-pack"} 252.35
        git_reflector_request_duration_seconds_count{service="git-receive-pack"} 103
        # TYPE git_reflector_connections_open gauge
        git_reflector_connections_open 3
        # TYPE git_reflector_connections_total counter
        git_reflector_connections_total{result="accepted"} 4630
        git_reflector_connections_total{result="refused"} 4
        # TYPE git_reflector_logins_total counter
        git_reflector_logins_total{result="accepted"} 4619
        git_reflector_logins_total{result="unknown_key"} 58
        git_reflector_logins_total{result="identity_over_limit"} 1
        git_reflector_logins_total{result="timed_out"} 3
        # TYPE git_reflector_upstream_connect_duration_seconds histogram
        git_reflector_upstream_connect_duration_seconds_bucket{le="+Inf"} 4610
        git_reflector_upstream_connect_duration_seconds_sum 1475.2
        git_reflector_upstream_connect_duration_seconds_count 4610
        # TYPE git_reflector_upstream_failures_total counter
        git_reflector_upstream_failures_total{reason="timed_out"} 5
        git_reflector_upstream_failures_total{reason="login"} 2
        # TYPE git_reflector_relayed_bytes_total counter
        git_reflector_relayed_bytes_total{direction="to_upstream"} 734003200
        git_reflector_relayed_bytes_total{direction="to_client"} 52143783936
        # TYPE git_reflector_config_reloads_total counter
        git_reflector_config_reloads_total{result="applied"} 6
        git_reflector_config_reloads_total{result="failed"} 1
        # TYPE git_reflector_config_last_reload_timestamp_seconds gauge
        git_reflector_config_last_reload_timestamp_seconds 1780000000
        # TYPE git_reflector_build_info gauge
        git_reflector_build_info{version="0.4.2"} 1

        """

    /// A state with settings and nothing going on.
    public static func state(configFile: String = "/Users/me/.git-reflector/config.toml") -> JSON {
        [
            "transfers": JSON(), "prompts": JSON(), "unknown_keys": JSON(), "access_refusals": JSON(),
            "settings": settings(configFile: configFile),
        ]
    }

    /// A state with one of each thing, which stays as it is until something is asked: a
    /// transfer `t1` in progress, a prompt `p1` that waits for an hour, an unknown key `k1`, and
    /// an access refusal `r1`.
    public static func scene(now: Date = .now) -> JSON {
        let now = Int(now.timeIntervalSince1970)
        var state = state()
        state["transfers"] = [
            "t1": [
                "identity": "dev-box", "peer": "192.0.2.10:50001", "service": "git-receive-pack",
                "repository": "git@github.com:myorg/backend", "started_at": now - 90,
                "relayed": ["bytes_to_upstream": 14_500_000, "bytes_to_client": 3100],
            ]
        ]
        state["prompts"] = [
            "p1": [
                "identity": "ci-runner", "peer": "192.0.2.77:50123", "service": "git-upload-pack",
                "repository": "git@github.com:someone/their-lib", "asked_at": now, "expires_at": now + 3600,
            ]
        ]
        state["unknown_keys"] = ["k1": unknownKey(firstSeen: now - 7200, lastSeen: now - 600)]
        state["access_refusals"] = [
            "r1": accessRefusal(
                identity: "ci-runner", repository: "git@github.com:myorg/secrets", reason: "unknown_repository",
                write: false, firstSeen: now - 5400, lastSeen: now - 300)
        ]
        return state
    }

    public static func accessRefusal(
        identity: String, repository: String, reason: String, write: Bool, firstSeen: Int, lastSeen: Int
    ) -> JSON {
        [
            "identity": identity, "repository": repository, "reason": reason, "read": !write, "write": write,
            "attempts": 2, "first_seen": firstSeen, "last_seen": lastSeen, "last_peer": "192.0.2.77:50200",
        ]
    }

    static func unknownKey(firstSeen: Int, lastSeen: Int) -> JSON {
        [
            "key": "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIStrangerStrangerStrangerStrangerStranger someone@laptop",
            "fingerprint": "SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s", "attempts": 3,
            "first_seen": firstSeen, "last_seen": lastSeen, "last_peer": "192.0.2.200:41234", "last_user": "git",
        ]
    }

    public static func settings(configFile: String) -> JSON {
        [
            "config_file": configFile,
            "identities": [
                "dev-box": [
                    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMockMockMockMockMockMockMockMockMockMockMock dev-box"
                ],
                "ci-runner": [
                    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICiCiCiCiCiCiCiCiCiCiCiCiCiCiCiCiCiCiCiCiCi ci-1",
                    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDi ci-2",
                ],
            ],
            "repositories": [
                [
                    "identities": ["dev-box"],
                    "urls": ["git@github.com:myorg/backend", "git@github.com:myorg/frontend"],
                    "upstream_credential": "me", "fetch": true, "confirm": true,
                    "push": [
                        [
                            "refs": ["refs/heads/main", "refs/heads/master"], "create": false, "update": false,
                            "delete": false,
                        ],
                        ["refs": ["refs/heads/*"], "create": true, "update": true, "delete": true],
                    ],
                ],
                [
                    "identities": ["dev-box", "ci-runner"], "urls": ["git@github.com:someone/their-lib"],
                    "upstream_credential": "lib-deploy", "fetch": true, "push": [JSON](),
                ],
            ],
            "rewrites": [
                ["path": "/github/*", "url": "git@github.com:*"], ["path": "/gitlab/*", "url": "git@gitlab.com:*"],
            ],
            "hosts": [
                "github.com": [
                    "keys": ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"]
                ],
                "gitlab.com": ["keys": [String]()],
            ],
            "upstream_credentials": [
                "me": [
                    ["agent": "SHA256:nThbg6kXUpJWGl7E1IGOCspRomTxdCARLviKw6E5SY8"],
                    ["key_file": "/Users/me/.ssh/id_ed25519"],
                ],
                "lib-deploy": [
                    ["key_file": "/Users/me/.ssh/deploy_their_lib", "passphrase_env": "LIB_KEY_PASSPHRASE"]
                ],
            ],
            "upstream_paths": [
                ["url": "git@github.com:**", "mode": "forge"],
                [
                    "url": "ssh://git@git.example/srv/git/**", "mode": "filesystem", "case": "sensitive",
                    "git_suffix": "significant",
                ],
            ],
        ]
    }
}
