import Foundation
import ReflectorKit

/// What a command said, and how it ended.
nonisolated struct CommandResult: Sendable, Equatable {
    var status: Int32
    var output: String

    var succeeded: Bool { status == 0 }
}

/// The reflector's launchd agent, as `git-reflector service install` wrote it.
nonisolated struct ServiceAgent: Sendable, Equatable {
    /// The git-reflector it runs.
    var program: String
    /// The configuration it runs with, if the agent names one.
    var configFile: String?
    /// Whether launchd listens on the reflector's sockets and hands them to it.
    var keepsSockets: Bool
    var logFile: String?

    init(program: String, configFile: String? = nil, keepsSockets: Bool = false, logFile: String? = nil) {
        self.program = program
        self.configFile = configFile
        self.keepsSockets = keepsSockets
        self.logFile = logFile
    }

    /// Reads an agent's property list. One that names no program is no agent of the reflector.
    init?(propertyList data: Data) {
        guard let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let arguments = list["ProgramArguments"] as? [String], let program = arguments.first
        else { return nil }
        self.program = program
        if let option = arguments.firstIndex(where: { $0 == "--config" || $0 == "-c" }), option + 1 < arguments.count {
            configFile = arguments[option + 1]
        }
        keepsSockets = list["Sockets"] != nil
        logFile = list["StandardErrorPath"] as? String ?? list["StandardOutPath"] as? String
    }
}

/// The reflector as a service of this user.
nonisolated enum ServiceState: Sendable, Equatable {
    case notInstalled
    /// Installed, and launchd doesn't have it running.
    case stopped(ServiceAgent)
    case running(ServiceAgent, pid: Int?)

    var agent: ServiceAgent? {
        switch self {
        case .notInstalled: nil
        case .stopped(let agent), .running(let agent, _): agent
        }
    }
}

nonisolated enum ServiceFailure: LocalizedError, Equatable {
    case noProgram
    case notTOML(String)
    case notRead(String, String)
    case notWritten(String, String)
    case notUnderstood(String, line: Int)
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .noProgram:
            String(localized: "git-reflector wasn't found on this Mac.")
        case .notTOML(let file):
            String(localized: "\(file) isn't TOML, and the app changes only that. Set control_socket in it by hand.")
        case .notRead(let file, let why):
            String(localized: "\(file) couldn't be read: \(why)")
        case .notWritten(let file, let why):
            String(localized: "\(file) couldn't be written: \(why)")
        case .notUnderstood(let file, let line):
            String(localized: "Line \(line) of \(file) sets control_socket to something the app doesn't know.")
        case .invalid(let said):
            String(
                localized: "git-reflector didn't take the configuration with the change, so it was put back:\n\(said)")
        }
    }
}

/// What the service is managed with on this Mac, so that a test can put something else there:
/// git-reflector itself, which installs and removes the service, and launchd, which runs it.
nonisolated struct ServiceHost: Sendable {
    /// The name launchd knows the agent by, which is git-reflector's to give.
    static let label = "git-reflector"

    /// Where git-reflector writes the agent.
    var agentFile = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/LaunchAgents/\(ServiceHost.label).plist")
    var launchctl = "/bin/launchctl"
    var userID = getuid()
    /// The git-reflector to use, if it was said which. Else it is looked for.
    var program: String?
    /// Where git-reflector is installed to, by Homebrew and by its own installer.
    var programPlaces = [
        "/opt/homebrew/bin/git-reflector", "/usr/local/bin/git-reflector",
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin/git-reflector").path,
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".cargo/bin/git-reflector").path,
    ]
    var run: @Sendable (_ program: String, _ arguments: [String]) async -> CommandResult = ServiceHost.run
    /// The path of a command, as the user's login shell finds it.
    var find: @Sendable (_ command: String) async -> String? = { command in
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let found = await ServiceHost.run(shell, ["-l", "-c", "command -v \(command)"])
        let path = found.output.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        return found.succeeded && path.hasPrefix("/") ? path : nil
    }

    /// This Mac's. The UI tests name their own in the environment, so that no test touches
    /// the reflector the user has: `GIT_REFLECTOR_SERVICE_AGENT` is the agent's file,
    /// `GIT_REFLECTOR_SERVICE_PROGRAM` what to run as git-reflector, and
    /// `GIT_REFLECTOR_SERVICE_LAUNCHCTL` what to run as launchctl.
    static var ofThisMac: ServiceHost {
        var host = ServiceHost()
        let environment = ProcessInfo.processInfo.environment
        if let agent = environment["GIT_REFLECTOR_SERVICE_AGENT"], !agent.isEmpty {
            host.agentFile = URL(fileURLWithPath: agent)
        }
        if let program = environment["GIT_REFLECTOR_SERVICE_PROGRAM"], !program.isEmpty { host.program = program }
        if let launchctl = environment["GIT_REFLECTOR_SERVICE_LAUNCHCTL"], !launchctl.isEmpty {
            host.launchctl = launchctl
        }
        return host
    }

    private var target: String { "gui/\(userID)/\(Self.label)" }

    var agent: ServiceAgent? {
        (try? Data(contentsOf: agentFile)).flatMap(ServiceAgent.init(propertyList:))
    }

    /// Whether the service is installed, and whether launchd has it running.
    func state() async -> ServiceState {
        guard let agent else { return .notInstalled }
        let printed = await run(launchctl, ["print", target])
        guard printed.succeeded, let state = Self.field("state", in: printed.output), state == "running" else {
            return .stopped(agent)
        }
        return .running(agent, pid: Self.field("pid", in: printed.output).flatMap(Int.init))
    }

    /// A line of `launchctl print` that reads `name = value`, at the top of what it prints:
    /// further in, the same names are of other things.
    static func field(_ name: String, in printed: String) -> String? {
        for line in printed.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0] == name, line.prefix(while: \.isWhitespace).count <= 1 { return parts[1] }
        }
        return nil
    }

    /// The git-reflector to run: the one that was named, the one the service runs, the one
    /// the user's shell finds, or the first there is where it gets installed to.
    func findProgram() async -> String? {
        if let program { return program }
        let files = FileManager.default
        if let installed = agent?.program, files.isExecutableFile(atPath: installed) { return installed }
        if let found = await find(Self.label) { return found }
        return programPlaces.first(where: files.isExecutableFile(atPath:))
    }

    /// The names git-reflector looks for a configuration by in a folder, in its order.
    static let configNames = ["config.json", "config.toml", "config.yaml", "config.yml", "config.jsonc"]

    /// The configuration file at a path the user named: the path itself, or, where that is a
    /// folder, the first configuration in it, as git-reflector would take it. A folder with
    /// none gives the file `git-reflector init` would write there.
    static func configFile(at path: String) -> String {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
            return path
        }
        let folder = URL(fileURLWithPath: path)
        let files = configNames.map { folder.appending(path: $0).path }
        return files.first(where: FileManager.default.fileExists(atPath:)) ?? folder.appending(path: "config.toml").path
    }

    /// The configuration file git-reflector finds by itself.
    func configFile(of program: String) async -> String? {
        let said = await run(program, ["config-path"])
        let path = said.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return said.succeeded && !path.isEmpty ? path : nil
    }

    /// Installs the service, or installs it anew: git-reflector writes the agent and has
    /// launchd start it.
    func install(with program: String, configFile: String?, keepsSockets: Bool) async -> CommandResult {
        var arguments = configFile.map { ["--config", $0] } ?? []
        arguments += ["service", "install"]
        if keepsSockets { arguments.append("--socket-activation") }
        return await run(program, arguments)
    }

    func uninstall(with program: String) async -> CommandResult {
        await run(program, ["service", "uninstall"])
    }

    /// Has launchd stop the reflector and start it again, with the agent as it is.
    func restart() async -> CommandResult {
        await run(launchctl, ["kickstart", "-k", target])
    }

    /// Turns the control socket on in a configuration file, and leaves the rest of the file
    /// as it is. With a git-reflector to ask, the file is checked after the change, and put
    /// back if git-reflector won't have it.
    /// - Returns: whether the file was changed: not if it had the socket on already.
    func turnOnControlSocket(in path: String, checkingWith program: String?) async throws -> Bool {
        // The file itself, where the path is a link to it: the link stays a link.
        let file = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).resolvingSymlinksInPath()
        guard file.pathExtension.lowercased() == "toml" else { throw ServiceFailure.notTOML(path) }
        let before: String
        do {
            before = try String(contentsOf: file, encoding: .utf8)
        } catch {
            throw ServiceFailure.notRead(path, error.localizedDescription)
        }
        let after: String
        do {
            guard case .changed(let text) = try ConfigEdit.turningOnControlSocket(in: before) else { return false }
            after = text
        } catch ConfigEdit.Failure.notUnderstood(let line) {
            throw ServiceFailure.notUnderstood(path, line: line)
        }
        try Self.write(after, to: file, named: path)
        if let program {
            let checked = await run(program, ["--config", file.path, "validate"])
            if !checked.succeeded {
                try Self.write(before, to: file, named: path)
                throw ServiceFailure.invalid(checked.output.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        return true
    }

    /// Writes a file in one step, and with the permissions it had: a configuration is often
    /// its owner's alone.
    private static func write(_ text: String, to file: URL, named path: String) throws {
        let files = FileManager.default
        let permissions = (try? files.attributesOfItem(atPath: file.path))?[.posixPermissions]
        do {
            try Data(text.utf8).write(to: file, options: .atomic)
            if let permissions { try files.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path) }
        } catch {
            throw ServiceFailure.notWritten(path, error.localizedDescription)
        }
    }

    /// Runs a program and waits for it, with what it wrote to either of its outputs.
    static let run: @Sendable (_ program: String, _ arguments: [String]) async -> CommandResult = {
        program, arguments in
        await withCheckedContinuation { continuation in
            let process = Process()
            // To a file and not a pipe: what a command leaves running keeps a pipe open.
            let said = FileManager.default.temporaryDirectory.appending(
                path: "git-reflector-service-\(UUID().uuidString)")
            FileManager.default.createFile(atPath: said.path, contents: nil)
            let output = FileHandle(forWritingAtPath: said.path)
            process.executableURL = URL(fileURLWithPath: program)
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = output
            let finish: @Sendable (Int32, String?) -> Void = { status, failure in
                let text = failure ?? (try? String(contentsOf: said, encoding: .utf8)) ?? ""
                try? FileManager.default.removeItem(at: said)
                continuation.resume(returning: CommandResult(status: status, output: text))
            }
            process.terminationHandler = { finish($0.terminationStatus, nil) }
            do {
                try process.run()
            } catch {
                finish(-1, error.localizedDescription)
            }
        }
    }
}
