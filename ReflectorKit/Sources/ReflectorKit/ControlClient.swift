public import Foundation

public enum ControlError: Error, Equatable, LocalizedError {
    /// Nothing listens on the socket: the reflector isn't running, or has no control socket.
    case notListening(socketPath: String)
    /// The API said no. `code` is its error code, such as `no_such_prompt`.
    case api(status: Int, code: String?, message: String)

    public var errorDescription: String? {
        switch self {
        case .notListening(let path):
            "Nothing is listening on \(path)."
        case .api(let status, _, let message):
            message.isEmpty ? "The reflector answered with status \(status)." : message
        }
    }
}

/// What a client of the control API does, so that something else can stand in for a reflector.
public protocol ControlAPI: Sendable {
    /// The state, then every change to it, for as long as the connection stays open.
    func stream(answersPrompts: Bool) -> AsyncThrowingStream<Message, any Error>
    func terminateTransfer(id: String) async throws
    func markPromptSeen(id: String) async throws
    func answerPrompt(id: String, _ answer: PromptAnswer) async throws
    func forgetUnknownKey(id: String) async throws
    func forgetAccessRefusal(id: String) async throws
    /// What the reflector counted since it started.
    func metrics() async throws -> Metrics
}

/// A client of git-reflector's control API.
public struct ControlClient: ControlAPI {
    public let http: UnixSocketHTTP

    public init(socketPath: String) {
        http = UnixSocketHTTP(socketPath: socketPath)
    }

    /// Where a reflector with `control_socket = true` serves the API on a Mac, which has no
    /// runtime directory: beside the configuration.
    public static var defaultSocketPath: String {
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".git-reflector/control.sock").path
    }

    /// The state, then every change to it, for as long as the connection stays open. A client
    /// that `answersPrompts` has to say of each prompt that it has it, with `markPromptSeen`.
    public func stream(answersPrompts: Bool) -> AsyncThrowingStream<Message, any Error> {
        let request = HTTPRequest(path: "/state/stream" + (answersPrompts ? "?prompts=true" : ""))
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var lines = LineSplitter()
                    var errorBody = Data()
                    var failure: Int?
                    let decoder = JSONDecoder()
                    for try await event in http.events(for: request) {
                        switch event {
                        case .head(let status, _):
                            if status != 200 { failure = status }
                        case .body(let data):
                            if failure != nil {
                                errorBody.append(data)
                            } else {
                                for line in lines.feed(data) where !line.isEmpty {
                                    continuation.yield(try decoder.decode(Message.self, from: line))
                                }
                            }
                        case .end:
                            break
                        }
                    }
                    if let failure { throw Self.error(status: failure, body: errorBody) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Cuts a transfer off.
    public func terminateTransfer(id: String) async throws {
        try await send(HTTPRequest(method: "DELETE", path: "/transfers/" + Self.escape(id)))
    }

    /// Says this client has the prompt and can answer it.
    public func markPromptSeen(id: String) async throws {
        try await send(HTTPRequest(method: "POST", path: "/prompts/" + Self.escape(id) + "/seen"))
    }

    public func answerPrompt(id: String, _ answer: PromptAnswer) async throws {
        let body = Data(#"{"answer":"\#(answer.rawValue)"}"#.utf8)
        try await send(HTTPRequest(method: "POST", path: "/prompts/" + Self.escape(id), body: body))
    }

    /// Stops keeping an unknown key; offered again, it is kept again.
    public func forgetUnknownKey(id: String) async throws {
        try await send(HTTPRequest(method: "DELETE", path: "/unknown-keys/" + Self.escape(id)))
    }

    /// Stops keeping an access refusal; refused again, it is kept again.
    public func forgetAccessRefusal(id: String) async throws {
        try await send(HTTPRequest(method: "DELETE", path: "/access-refusals/" + Self.escape(id)))
    }

    public func metrics() async throws -> Metrics {
        Metrics(text: String(decoding: try await send(HTTPRequest(path: "/metrics")), as: UTF8.self))
    }

    @discardableResult
    private func send(_ request: HTTPRequest) async throws -> Data {
        var status = 0
        var body = Data()
        for try await event in http.events(for: request) {
            switch event {
            case .head(let s, _): status = s
            case .body(let data): body.append(data)
            case .end: break
            }
        }
        // The events of a task that was cancelled just end, which is no answer.
        try Task.checkCancellation()
        guard (200..<300).contains(status) else { throw Self.error(status: status, body: body) }
        return body
    }

    private struct ErrorResponse: Decodable {
        struct Detail: Decodable {
            var code: String
            var message: String
        }
        var error: Detail
    }

    private static func error(status: Int, body: Data) -> ControlError {
        if let response = try? JSONDecoder().decode(ErrorResponse.self, from: body) {
            return .api(status: status, code: response.error.code, message: response.error.message)
        }
        let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return .api(status: status, code: nil, message: text)
    }

    /// A name as one segment of a path.
    private static func escape(_ id: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        return id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id
    }
}
