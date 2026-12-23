public import Foundation

/// Reads one HTTP/1.1 response as its bytes come in, in pieces of any size. It handles what a
/// local server sends: a body with a length, a chunked one, and one that runs until the
/// connection closes.
public struct HTTPResponseParser: Sendable {
    public enum Event: Equatable, Sendable {
        /// The status and the headers, with header names in lower case.
        case head(status: Int, headers: [String: String])
        case body(Data)
        case end
    }

    public enum ParseError: Error, Equatable {
        case malformedHead
        case malformedChunk
        case headTooLarge
        /// The connection closed in the middle of the response.
        case truncated
    }

    private enum Phase {
        case head
        case fixed(remaining: Int)
        case chunkSize
        case chunkData(remaining: Int)
        case chunkEnd
        case trailers
        case untilClose
        case done
    }

    private var buffer = Data()
    private var phase = Phase.head

    private static let crlf = Data([0x0D, 0x0A])
    private static let headEnd = Data([0x0D, 0x0A, 0x0D, 0x0A])
    private static let maxHead = 64 * 1024

    public init() {}

    public mutating func feed(_ data: Data) throws -> [Event] {
        buffer.append(data)
        var events: [Event] = []
        while true {
            switch phase {
            case .head:
                guard let end = buffer.range(of: Self.headEnd) else {
                    if buffer.count > Self.maxHead { throw ParseError.headTooLarge }
                    return events
                }
                let head = buffer.subdata(in: buffer.startIndex..<end.lowerBound)
                consume(upTo: end.upperBound)
                let (status, headers) = try Self.parseHead(head)
                if (100..<200).contains(status) { continue }  // an interim response: skip it
                events.append(.head(status: status, headers: headers))
                if status == 204 || status == 304 {
                    finish(&events)
                } else if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
                    phase = .chunkSize
                } else if let length = headers["content-length"] {
                    guard let n = Int(length), n >= 0 else { throw ParseError.malformedHead }
                    if n == 0 { finish(&events) } else { phase = .fixed(remaining: n) }
                } else {
                    phase = .untilClose
                }

            case .fixed(let remaining):
                guard !buffer.isEmpty else { return events }
                let n = min(remaining, buffer.count)
                events.append(.body(take(n)))
                if n == remaining { finish(&events) } else { phase = .fixed(remaining: remaining - n) }

            case .chunkSize:
                guard let line = takeLine() else { return events }
                // The size is in hex, and may have extensions after a `;`.
                let digits = line.prefix { $0 != UInt8(ascii: ";") }
                guard let text = String(data: Data(digits), encoding: .ascii),
                    let size = Int(text.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0
                else { throw ParseError.malformedChunk }
                phase = size == 0 ? .trailers : .chunkData(remaining: size)

            case .chunkData(let remaining):
                guard !buffer.isEmpty else { return events }
                let n = min(remaining, buffer.count)
                events.append(.body(take(n)))
                phase = n == remaining ? .chunkEnd : .chunkData(remaining: remaining - n)

            case .chunkEnd:
                guard buffer.count >= 2 else { return events }
                guard take(2) == Self.crlf else { throw ParseError.malformedChunk }
                phase = .chunkSize

            case .trailers:
                guard let line = takeLine() else { return events }
                if line.isEmpty { finish(&events) }

            case .untilClose:
                if !buffer.isEmpty { events.append(.body(take(buffer.count))) }
                return events

            case .done:
                buffer.removeAll()
                return events
            }
        }
    }

    /// The connection closed.
    public mutating func finish() throws -> [Event] {
        switch phase {
        case .done:
            return []
        case .untilClose:
            phase = .done
            return [.end]
        default:
            throw ParseError.truncated
        }
    }

    private mutating func finish(_ events: inout [Event]) {
        events.append(.end)
        phase = .done
    }

    private mutating func consume(upTo index: Data.Index) {
        buffer = Data(buffer[index...])
    }

    private mutating func take(_ count: Int) -> Data {
        let end = buffer.index(buffer.startIndex, offsetBy: count)
        let taken = Data(buffer[..<end])
        consume(upTo: end)
        return taken
    }

    /// The next line without its CRLF, once all of it is here.
    private mutating func takeLine() -> Data? {
        guard let end = buffer.range(of: Self.crlf) else { return nil }
        let line = Data(buffer[..<end.lowerBound])
        consume(upTo: end.upperBound)
        return line
    }

    private static func parseHead(_ head: Data) throws -> (Int, [String: String]) {
        guard let text = String(data: head, encoding: .utf8) else { throw ParseError.malformedHead }
        var lines = text.components(separatedBy: "\r\n")[...]
        guard let statusLine = lines.popFirst() else { throw ParseError.malformedHead }
        let parts = statusLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/"), let status = Int(parts[1]) else {
            throw ParseError.malformedHead
        }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return (status, headers)
    }
}

/// Cuts a stream of bytes into lines, for newline-delimited JSON.
public struct LineSplitter: Sendable {
    private var buffer = Data()

    public init() {}

    /// The lines that `data` completes, without their newlines.
    public mutating func feed(_ data: Data) -> [Data] {
        buffer.append(data)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            lines.append(Data(buffer[..<newline]))
            buffer = Data(buffer[buffer.index(after: newline)...])
        }
        return lines
    }
}
