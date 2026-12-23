public import Foundation
import Network

public struct HTTPRequest: Sendable {
    public var method: String
    public var path: String
    public var body: Data?

    public init(method: String = "GET", path: String, body: Data? = nil) {
        self.method = method
        self.path = path
        self.body = body
    }

    var serialized: Data {
        var head = "\(method) \(path) HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nAccept: */*\r\n"
        if let body {
            head += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n"
        } else if method != "GET" {
            head += "Content-Length: 0\r\n"
        }
        head += "\r\n"
        return Data(head.utf8) + (body ?? Data())
    }
}

/// HTTP/1.1 over a Unix socket, a connection to a request. `URLSession` has no way to reach a
/// Unix socket, and the control API needs little of HTTP.
public struct UnixSocketHTTP: Sendable {
    public let socketPath: String

    public init(socketPath: String) {
        self.socketPath = socketPath
    }

    /// Sends the request, and gives the response as it comes in. Ending the iteration closes
    /// the connection.
    public func events(for request: HTTPRequest) -> AsyncThrowingStream<HTTPResponseParser.Event, any Error> {
        AsyncThrowingStream { continuation in
            let connection = NetworkConnection(to: .unix(path: socketPath)) { TCP() }
            // A socket that isn't there leaves the connection waiting, with nothing to wait for.
            // A connection that fails is left to the exchange below: one the server closes
            // behind its answer counts as failed while the answer is still to be read.
            connection.onStateUpdate { _, state in
                if case .waiting(let error) = state {
                    continuation.finish(throwing: describe(error))
                }
            }
            let exchange = Task {
                do {
                    try await connection.send(request.serialized)
                    var parser = HTTPResponseParser()
                    receiving: while true {
                        let (data, metadata) = try await connection.receive(atMost: 64 * 1024)
                        for event in try parser.feed(data) {
                            continuation.yield(event)
                            if event == .end { break receiving }
                        }
                        if metadata.endOfStream {
                            for event in try parser.finish() { continuation.yield(event) }
                            break
                        }
                    }
                    continuation.finish()
                } catch let error as NWError {
                    continuation.finish(throwing: describe(error))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in exchange.cancel() }
        }
    }

    private func describe(_ error: NWError) -> any Error {
        if case .posix(let code) = error, code == .ENOENT || code == .ECONNREFUSED {
            return ControlError.notListening(socketPath: socketPath)
        }
        return error
    }
}
