public import Foundation

/// An ssh server on this Mac for the tests: the real `sshd`, with a port, a host key and a user's
/// key of its own, that listens on the loopback interface alone and takes that key alone. It
/// neither reads nor changes the ssh setup of whoever runs the tests.
public final class MockSSHServer: @unchecked Sendable {
    public enum Failure: Error {
        case notMade(String)
        case notUp(String)
    }

    /// The name ssh knows the server by, with `configFile`.
    public static let host = "mock-host"

    /// What the server and its keys are in. It is made here and goes with `stop`.
    public let folder: URL
    /// The home folder and the runtime folder of whoever logs in.
    public let home: URL
    public let runtime: URL
    /// The configuration to give ssh with `-F`.
    public var configFile: URL { folder.appending(path: "config") }

    private let port: UInt16
    private let server = Process()

    public init() throws {
        // Short, since there are sockets in it.
        folder = URL(fileURLWithPath: "/tmp/gr-sshd-\(UUID().uuidString.prefix(8))")
        home = folder.appending(path: "home")
        runtime = folder.appending(path: "run")
        port = try Self.freePort()
        for made in [folder, home, runtime] {
            try FileManager.default.createDirectory(
                at: made, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        for key in ["host", "user", "other"] {
            let said = try Self.run(
                "/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", folder.appending(path: key).path])
            guard said.status == 0 else { throw Failure.notMade(said.output) }
        }
        try FileManager.default.copyItem(
            at: folder.appending(path: "user.pub"), to: folder.appending(path: "authorized"))
        try trust(hostKey: "host")
        try useKey("user")
    }

    deinit { stop() }

    /// Has the client know the server by a key: `host` is the one it has, `other` is not, and
    /// `nil` is for a server it hasn't met.
    public func trust(hostKey: String?) throws {
        var line = ""
        if let hostKey {
            line = "[127.0.0.1]:\(port) "
            line += try String(contentsOf: folder.appending(path: "\(hostKey).pub"), encoding: .utf8)
        }
        try line.write(to: folder.appending(path: "known"), atomically: true, encoding: .utf8)
    }

    /// Has the client log in with a key: `user` is let in and `other` isn't.
    public func useKey(_ key: String) throws {
        try """
        Host \(Self.host)
          HostName 127.0.0.1
          Port \(port)
          User \(NSUserName())
          IdentityFile \(folder.path)/\(key)
          IdentitiesOnly yes
          IdentityAgent none
          UserKnownHostsFile \(folder.path)/known
          GlobalKnownHostsFile /dev/null

        """.write(to: configFile, atomically: true, encoding: .utf8)
    }

    /// - Parameter forwards: whether it lets who logs in forward to a socket.
    public func start(forwards: Bool = true) throws {
        let configuration = folder.appending(path: "sshd_config")
        try """
        ListenAddress 127.0.0.1
        Port \(port)
        HostKey \(folder.path)/host
        AuthorizedKeysFile \(folder.path)/authorized
        PidFile none
        StrictModes no
        UsePAM no
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        AllowStreamLocalForwarding \(forwards ? "yes" : "no")
        SetEnv HOME=\(home.path) XDG_RUNTIME_DIR=\(runtime.path)

        """.write(to: configuration, atomically: true, encoding: .utf8)
        let log = folder.appending(path: "log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        server.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
        server.arguments = ["-D", "-e", "-f", configuration.path]
        server.standardInput = FileHandle.nullDevice
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle(forWritingAtPath: log.path)
        try server.run()
        for _ in 0..<250 {
            let said = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            if said.contains("Server listening") { return }
            guard server.isRunning else { throw Failure.notUp(said) }
            Thread.sleep(forTimeInterval: 0.02)
        }
        throw Failure.notUp("it didn't say that it listens")
    }

    /// How many are logged in.
    public var connectionCount: Int { connections.count }

    /// Cuts everyone off who is logged in.
    public func dropConnections() {
        for connection in connections { kill(connection, SIGTERM) }
    }

    public func stop() {
        if server.isRunning {
            dropConnections()
            server.terminate()
            server.waitUntilExit()
        }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Each connection is served by a process that the server started. The tests ask over and over,
    /// from the main thread, so this asks the kernel and starts no program for it.
    private var connections: [pid_t] {
        guard server.isRunning else { return [] }
        var found = [pid_t](repeating: 0, count: 64)
        let count = proc_listchildpids(
            server.processIdentifier, &found, Int32(found.count * MemoryLayout<pid_t>.size))
        return found.prefix(max(0, Int(count))).filter { $0 > 0 }
    }

    private static func run(_ program: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let said = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: said, as: UTF8.self))
    }

    /// A port nothing listens on, as macOS picks it.
    private static func freePort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let found = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        guard found else { throw Failure.notMade("no free port") }
        return UInt16(bigEndian: address.sin_port)
    }
}
