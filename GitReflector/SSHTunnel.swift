import Foundation
import ReflectorKit
import os

/// A reflector on another machine, as the user names it.
nonisolated struct RemoteReflector: Sendable, Hashable {
    /// What `ssh` is told to log in to: `user@host`, or a `Host` of the user's ssh configuration.
    var destination: String
    /// The path of the control socket there, with `~/` for the home folder. Empty to look for it
    /// where git-reflector puts it.
    var socketPath = ""
}

/// A way to a reflector on another machine: a socket on this Mac that leads to its socket there.
nonisolated protocol ReflectorTunnel: AnyObject, Sendable {
    var socketPath: String { get }
    /// Whether it still leads anywhere: not once the connection is gone.
    var isOpen: Bool { get }
    /// What was said to have gone wrong since this was last asked, if anything.
    func takeTrouble() -> String?
    func close()
}

nonisolated enum TunnelFailure: LocalizedError, Equatable {
    case badDestination(String)
    case badSocketPath(String)
    case unknownHost(String)
    case changedHost(String)
    case notLetIn(String, said: String)
    case noSocket(String, path: String)
    case unusableSocket(String, path: String)
    case ended(String, said: String)

    var errorDescription: String? {
        switch self {
        case .badDestination(let destination):
            String(localized: "\"\(destination)\" is nothing ssh can connect to. Write it as user@host.")
        case .badSocketPath(let path):
            String(localized: "\(path) is no full path. Start it with / or ~/.")
        case .unknownHost(let host):
            String(
                localized:
                    "ssh doesn't know \(host) yet. Connect to it once in Terminal, with \"ssh \(host)\", to check its key and accept it."
            )
        case .changedHost(let host):
            String(
                localized:
                    "\(host) has another host key than the one ssh knows it by. Find out why before you connect: something else may be answering in its place."
            )
        case .notLetIn(let host, let said):
            String(
                localized:
                    "\(host) didn't let ssh log in: \(said) The app can't be asked for a password, so ssh needs a key it can use without one, such as a key in the ssh agent."
            )
        case .noSocket(let host, let path):
            path.isEmpty
                ? String(
                    localized:
                        "No control socket was found on \(host). Set control_socket = true in the reflector's configuration there and restart it, and log in as the user it runs as."
                )
                : String(localized: "There is no control socket at \(path) on \(host).")
        case .unusableSocket(let host, let path):
            String(localized: "The control socket on \(host) is at \(path), a path ssh can't lead to.")
        case .ended(let host, let said):
            said.isEmpty
                ? String(localized: "The ssh connection to \(host) ended.")
                : String(localized: "The ssh connection to \(host) ended: \(said)")
        }
    }

    /// What ssh's own words come down to.
    init(host: String, said: String) {
        // The last line is the one that says why; before it are warnings and banners.
        let last = said.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        self =
            if said.contains("IDENTIFICATION HAS CHANGED") {
                .changedHost(host)
            } else if said.contains("Host key verification failed") {
                .unknownHost(host)
            } else if last.contains("Permission denied") || last.contains("Too many authentication failures") {
                .notLetIn(host, said: last)
            } else {
                .ended(host, said: last)
            }
    }
}

/// A tunnel made by the `ssh` of this Mac, so that the user's ssh configuration, keys, agent and
/// known hosts are what counts, as in Terminal.
///
/// One ssh runs for as long as the tunnel is there. What it runs on the other machine looks for
/// the control socket, says where it is, and then waits for its input to end. Its input is a
/// pipe this app holds, so when the app is gone, however it went, ssh is gone too. The socket is
/// forwarded once it is known, by a second ssh that asks the first to: there is one login.
nonisolated final class SSHTunnel: ReflectorTunnel, @unchecked Sendable {
    /// The ssh to run, and the configuration file to give it in place of the user's. The tests
    /// name one, to have a server and keys of their own.
    struct Program: Sendable {
        var path = "/usr/bin/ssh"
        var configFile: String?

        static var ofThisMac: Program {
            var program = Program()
            if let file = ProcessInfo.processInfo.environment["GIT_REFLECTOR_SSH_CONFIG"], !file.isEmpty {
                program.configFile = file
            }
            return program
        }
    }

    let socketPath: String
    private let remote: RemoteReflector
    private let folder: URL
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var controlPath: String { folder.appending(path: "ctl").path }
    private var errorFile: URL { folder.appending(path: "said") }

    private let lock = NSLock()
    private var isClosed = false
    /// How much of what ssh said has been told already.
    private var told = 0

    static func open(_ remote: RemoteReflector, with program: Program = .ofThisMac) async throws -> SSHTunnel {
        // ssh would take a destination that starts with a dash for an option.
        guard !remote.destination.isEmpty, !remote.destination.hasPrefix("-"),
            !remote.destination.contains(where: \.isWhitespace)
        else { throw TunnelFailure.badDestination(remote.destination) }
        guard remote.socketPath.isEmpty || remote.socketPath.hasPrefix("/") || remote.socketPath.hasPrefix("~/")
        else { throw TunnelFailure.badSocketPath(remote.socketPath) }

        let tunnel = try SSHTunnel(remote)
        do {
            try await withTaskCancellationHandler {
                try await tunnel.connect(with: program)
                try Task.checkCancellation()
            } onCancel: {
                tunnel.close()
            }
            return tunnel
        } catch {
            tunnel.close()
            throw error
        }
    }

    private init(_ remote: RemoteReflector) throws {
        self.remote = remote
        // The user's alone, and with a short name: a socket's path can't be long.
        folder = FileManager.default.temporaryDirectory.appending(path: "gr-ssh-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        socketPath = folder.appending(path: "s").path
    }

    deinit { close() }

    private func connect(with program: Program) async throws {
        FileManager.default.createFile(atPath: errorFile.path, contents: nil)
        process.executableURL = URL(fileURLWithPath: program.path)
        process.arguments =
            (program.configFile.map { ["-F", $0] } ?? [])
            + [
                "-T", "-x", "-a",
                // Nobody is there to answer a question, and an unknown host is not to be trusted
                // unasked.
                "-o", "BatchMode=yes",
                "-o", "ConnectTimeout=15",
                // A connection that is dead without saying so is noticed within a minute.
                "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
                // The second ssh's way to this one, in place of any the user has set up.
                "-o", "ControlMaster=yes", "-o", "ControlPath=\(controlPath)", "-o", "ControlPersist=no",
                // Whatever else the user has ssh do for this host is for their own sessions.
                "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no", "-o", "RemoteCommand=none",
                "--", remote.destination, Self.command(for: remote.socketPath),
            ]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle(forWritingAtPath: errorFile.path)
        try lock.withLock {
            guard !isClosed else { throw CancellationError() }
            try process.run()
        }

        var found: String?
        for await line in Self.lines(of: output.fileHandleForReading) {
            // The user's shell may print things of its own first.
            guard line.hasPrefix(Self.mark) else { continue }
            found = String(line.dropFirst(Self.mark.count))
            break
        }
        try Task.checkCancellation()
        guard let found else {
            await ended()
            throw TunnelFailure(host: remote.destination, said: takeWords())
        }
        guard !found.isEmpty else { throw TunnelFailure.noSocket(remote.destination, path: remote.socketPath) }

        // The path is the other machine's word. ssh would put variables of this app's environment in
        // place of their names in it, for that machine to see, and has no way to be told not to.
        guard found.hasPrefix("/"), !found.contains("${") else {
            throw TunnelFailure.unusableSocket(remote.destination, path: found)
        }

        // This one only talks to the first. It reads no configuration, which could have it ask
        // for more than this, and connects nowhere by itself should the first be gone.
        let forwarded = await ServiceHost.run(
            program.path,
            [
                "-F", "/dev/null", "-o", "ControlPath=\(controlPath)", "-o", "ProxyCommand=/usr/bin/false",
                "-O", "forward", "-L", "\(Self.escape(socketPath)):\(Self.escape(found))",
                "--", remote.destination,
            ])
        guard forwarded.succeeded else {
            throw TunnelFailure(host: remote.destination, said: takeWords() + "\n" + forwarded.output)
        }
    }

    /// What comes out of a pipe, line by line, until it ends. `FileHandle.bytes` has this too, but
    /// it waits for one handle at a time, and a login that hangs would hold up the next.
    private static func lines(of handle: FileHandle) -> AsyncStream<String> {
        AsyncStream { continuation in
            let splitter = OSAllocatedUnfairLock(initialState: LineSplitter())
            handle.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else {
                    handle.readabilityHandler = nil
                    continuation.finish()
                    return
                }
                for line in splitter.withLock({ $0.feed(data) }) {
                    continuation.yield(String(decoding: line, as: UTF8.self))
                }
            }
            continuation.onTermination = { _ in handle.readabilityHandler = nil }
        }
    }

    var isOpen: Bool {
        lock.withLock { !isClosed && process.isRunning }
    }

    func takeTrouble() -> String? {
        let said = takeWords()
        if !isOpen { return TunnelFailure(host: remote.destination, said: said).localizedDescription }
        let last = said.split(whereSeparator: \.isNewline).last.map(String.init)
        // How ssh says that the other end of the forwarded socket wasn't there. It says the very
        // same when the server doesn't let the user forward to a socket.
        guard let last, last.contains("open failed") else { return nil }
        return String(
            localized:
                "The reflector on \(remote.destination) doesn't answer on its control socket, or the ssh server there forbids forwarding to it (AllowStreamLocalForwarding)."
        )
    }

    func close() {
        let isFirst = lock.withLock {
            defer { isClosed = true }
            return !isClosed
        }
        guard isFirst else { return }
        if process.isRunning { process.terminate() }
        try? input.fileHandleForWriting.close()
        try? FileManager.default.removeItem(at: folder)
    }

    /// Waits a moment for ssh to be gone once its output has ended, for its last words.
    private func ended() async {
        for _ in 0..<100 where process.isRunning { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// What ssh wrote to its error output since this was last asked.
    private func takeWords() -> String {
        guard let data = try? Data(contentsOf: errorFile) else { return "" }
        return lock.withLock {
            defer { told = data.count }
            return String(decoding: data.dropFirst(told), as: UTF8.self)
        }
    }

    // MARK: - What is run on the other machine

    private static let mark = "git-reflector-socket="

    /// Prints where the control socket is, or that there is none, and stays if there is one. The
    /// user's shell there may be any, so this is one word of quotes and newlines it can't
    /// mistake, for `sh`: no line breaks, no single quotes and no exclamation marks in it.
    static func command(for path: String) -> String {
        let script = [
            #"if [ -n "$1" ]; then"#,
            #"case "$1" in "~/"*) set -- "$HOME/${1#??}";; esac;"#,
            #"else"#,
            #"for p in "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/git-reflector/control.sock""#,
            #""$HOME/.git-reflector/control.sock"; do"#,
            #"if [ -S "$p" ]; then set -- "$p"; break; fi; done; fi;"#,
            #"if [ -n "$1" ] && [ -S "$1" ]; then echo "\#(mark)$1"; exec cat >/dev/null;"#,
            #"else echo "\#(mark)"; fi"#,
        ].joined(separator: " ")
        return "exec sh -c '\(script)' sh \(Shell.quote(path))"
    }

    /// A path as ssh wants it in `-L`, where a colon ends it and a percent sign starts a token.
    static func escape(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ":", with: "\\:")
            .replacingOccurrences(of: "%", with: "%%")
    }
}
