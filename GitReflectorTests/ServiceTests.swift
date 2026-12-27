import Foundation
import ReflectorKit
import Testing

@testable import GitReflector

/// A git-reflector and a launchd that do nothing to this Mac: the agent is a file in a folder
/// of the test's own, and what would be run is written down.
nonisolated final class FakeService: @unchecked Sendable {
    static let program = "/opt/test/bin/git-reflector"
    static let launchctl = "/bin/test-launchctl"

    let folder: URL
    private let lock = NSLock()
    private var ran: [String] = []
    private var isRunning = false
    private var processID = 4242
    private var refusals: [String: CommandResult] = [:]
    /// What the user's shell finds as git-reflector.
    var inShell: String? = FakeService.program
    /// The git-reflector that was said to be the one, as the UI tests say it.
    var named: String?

    init() {
        folder = FileManager.default.temporaryDirectory.appending(path: "gr-service-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    var agentFile: URL { folder.appending(path: "git-reflector.plist") }
    var configFile: URL { folder.appending(path: "config.toml") }
    var commands: [String] { lock.withLock { ran } }

    /// Has a command fail, by the words it has in it.
    func refuse(_ words: String, with result: CommandResult) {
        lock.withLock { refusals[words] = result }
    }

    var host: ServiceHost {
        var host = ServiceHost()
        host.agentFile = agentFile
        host.launchctl = Self.launchctl
        host.userID = 501
        host.program = named
        host.programPlaces = []
        host.run = { [self] program, arguments in run(program, arguments) }
        host.find = { [self] _ in inShell }
        return host
    }

    /// The agent as git-reflector writes it.
    static func agent(configFile: String?, keepsSockets: Bool) -> Data {
        var list: [String: Any] = [
            "Label": "git-reflector",
            "ProgramArguments": [program] + (configFile.map { ["--config", $0] } ?? []) + ["serve"],
            "RunAtLoad": true,
            "StandardOutPath": "/Users/me/Library/Logs/git-reflector.log",
            "StandardErrorPath": "/Users/me/Library/Logs/git-reflector.log",
        ]
        if keepsSockets { list["Sockets"] = ["ssh": ["SockNodeName": "127.0.0.1", "SockServiceName": "2222"]] }
        return (try? PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0)) ?? Data()
    }

    /// Puts the service there as if it had been installed before.
    func install(keepsSockets: Bool = false, running: Bool = true) {
        try? Self.agent(configFile: configFile.path, keepsSockets: keepsSockets).write(to: agentFile)
        lock.withLock { isRunning = running }
    }

    private func run(_ program: String, _ arguments: [String]) -> CommandResult {
        let line = ([program] + arguments).joined(separator: " ")
        lock.lock()
        defer { lock.unlock() }
        ran.append(line)
        if let refusal = refusals.first(where: { line.contains($0.key) })?.value { return refusal }
        let command = arguments.filter { !$0.hasPrefix("/") && $0 != "--config" }.joined(separator: " ")
        switch (program, command) {
        case (Self.launchctl, _) where arguments.first == "print":
            guard isRunning else { return CommandResult(status: 113, output: "Could not find service") }
            // As launchd prints it, with the same names further in for other things.
            return CommandResult(
                status: 0,
                output:
                    "gui/501/git-reflector = {\n\tactive count = 1\n\tstate = running\n\n\tprogram = \(Self.program)\n"
                    + "\tpid = \(processID)\n\tsockets = {\n\t\t\"ssh\" = {\n\t\t\tstate = active\n\t\t}\n\t}\n}\n")
        case (Self.launchctl, _) where arguments.first == "kickstart":
            guard isRunning else { return CommandResult(status: 113, output: "Could not find service") }
            processID += 1
            return CommandResult(status: 0, output: "")
        case (_, "service install"), (_, "service install --socket-activation"):
            let config = arguments.firstIndex(of: "--config").map { arguments[$0 + 1] }
            try? Self.agent(configFile: config, keepsSockets: command.hasSuffix("--socket-activation"))
                .write(to: agentFile)
            isRunning = true
            processID += 1
            return CommandResult(
                status: 0, output: "installed \(agentFile.path)\nlogs: /Users/me/Library/Logs/git-reflector.log\n")
        case (_, "service uninstall"):
            try? FileManager.default.removeItem(at: agentFile)
            isRunning = false
            return CommandResult(status: 0, output: "removed \(agentFile.path)\n")
        case (_, "config-path"):
            return CommandResult(status: 0, output: configFile.path + "\n")
        case (_, "validate"):
            return CommandResult(status: 0, output: "ok: 2 identities\n")
        default:
            return CommandResult(status: 64, output: "unknown: \(line)")
        }
    }
}

/// The reflector as a service of this user, and the control socket in its configuration.
@MainActor
@Suite struct ManagingTheService {
    @Test func readsTheAgentGitReflectorWrote() throws {
        let plain = try #require(
            ServiceAgent(
                propertyList: FakeService.agent(configFile: "/Users/me/.git-reflector/config.toml", keepsSockets: false)
            ))
        #expect(
            plain
                == ServiceAgent(
                    program: FakeService.program, configFile: "/Users/me/.git-reflector/config.toml",
                    keepsSockets: false,
                    logFile: "/Users/me/Library/Logs/git-reflector.log"))
        let handed = try #require(ServiceAgent(propertyList: FakeService.agent(configFile: nil, keepsSockets: true)))
        #expect(handed.keepsSockets)
        #expect(handed.configFile == nil)
        #expect(ServiceAgent(propertyList: Data("not a property list".utf8)) == nil)
    }

    @Test func readsWhatLaunchdPrints() {
        let printed =
            "gui/501/git-reflector = {\n\tstate = running\n\tpid = 77\n\tsockets = {\n\t\tstate = active\n\t}\n}"
        #expect(ServiceHost.field("state", in: printed) == "running")
        #expect(ServiceHost.field("pid", in: printed) == "77")
        #expect(ServiceHost.field("program", in: printed) == nil)
    }

    @Test func saysWhetherTheServiceIsThereAndRuns() async {
        let service = FakeService()
        #expect(await service.host.state() == .notInstalled)
        service.install(running: false)
        #expect(await service.host.state().agent?.configFile == service.configFile.path)
        guard case .stopped = await service.host.state() else {
            Issue.record("a service launchd doesn't know is stopped")
            return
        }
        service.install()
        guard case .running(_, let pid) = await service.host.state() else {
            Issue.record("a service launchd runs is running")
            return
        }
        #expect(pid == 4242)
        #expect(service.commands.last == "/bin/test-launchctl print gui/501/git-reflector")
    }

    /// The one that was named, else the one the service runs if it is still there, else the
    /// one the shell finds, else one where git-reflector gets installed to.
    @Test func findsTheGitReflectorToUse() async throws {
        let service = FakeService()
        #expect(await service.host.findProgram() == FakeService.program)
        service.inShell = nil
        #expect(await service.host.findProgram() == nil)

        let installed = service.folder.appending(path: "git-reflector")
        try Data("#!/bin/sh\n".utf8).write(to: installed)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installed.path)
        var host = service.host
        host.programPlaces = ["/nowhere/git-reflector", installed.path]
        #expect(await host.findProgram() == installed.path)

        service.named = "/named/git-reflector"
        #expect(await service.host.findProgram() == "/named/git-reflector")
    }

    @Test func installsRestartsAndRemovesTheService() async throws {
        let harness = Harness()
        let service = harness.service
        let model = harness.model()
        await model.refreshService()
        #expect(model.service == .notInstalled)
        #expect(model.serviceProgram == FakeService.program)
        #expect(model.serviceConfigFile == service.configFile.path)

        model.installService(keepsSockets: false)
        try await eventually { !model.isChangingService && model.service?.agent != nil }
        #expect(
            service.commands.contains("\(FakeService.program) --config \(service.configFile.path) service install"))
        #expect(model.service?.agent?.keepsSockets == false)
        #expect(model.serviceReport?.failed == false)
        #expect(model.serviceReport?.said.hasPrefix("installed ") == true)
        guard case .running(_, let first) = model.service else {
            Issue.record("installed, the service runs")
            return
        }

        model.restartService()
        try await eventually { !model.isChangingService && service.commands.contains { $0.contains("kickstart") } }
        #expect(service.commands.contains("/bin/test-launchctl kickstart -k gui/501/git-reflector"))
        guard case .running(_, let second) = model.service else {
            Issue.record("restarted, the service runs")
            return
        }
        #expect(first != second)

        model.installService(keepsSockets: true)
        try await eventually { !model.isChangingService && model.service?.agent?.keepsSockets == true }
        #expect(service.commands.contains { $0.hasSuffix("service install --socket-activation") })

        model.uninstallService()
        try await eventually { !model.isChangingService && model.service == .notInstalled }
        #expect(service.commands.contains("\(FakeService.program) service uninstall"))
    }

    @Test func saysWhatGitReflectorSaidWhenItFails() async throws {
        let harness = Harness()
        harness.service.refuse("service install", with: CommandResult(status: 1, output: "error: no configuration\n"))
        let model = harness.model()
        await model.refreshService()
        model.installService(keepsSockets: false)
        try await eventually { !model.isChangingService && model.serviceReport != nil }
        #expect(model.serviceReport == AppModel.ServiceReport(said: "error: no configuration", failed: true))
        #expect(model.service == .notInstalled)
    }

    @Test func saysWhenThereIsNoGitReflector() async throws {
        let harness = Harness()
        harness.service.inShell = nil
        let model = harness.model()
        await model.refreshService()
        #expect(model.serviceProgram == nil)
        model.installService(keepsSockets: false)
        try await eventually { !model.isChangingService && model.serviceReport != nil }
        #expect(model.serviceReport?.failed == true)
        #expect(!harness.service.commands.contains { $0.contains("service install") })
    }

    /// With a reflector to ask, its configuration file is the one it says it runs with.
    @Test func takesTheConfigurationFileFromTheReflector() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        await model.refreshService()
        #expect(model.serviceConfigFile == model.state?.settings.configFile)
        #expect(model.serviceConfigFile?.isEmpty == false)
    }

    /// What Settings name goes before what is found: the git-reflector, and the configuration,
    /// which is a file or the folder one is in.
    @Test func usesTheProgramAndTheConfigurationThatWereChosen() async throws {
        let harness = Harness()
        let service = harness.service
        let folder = service.folder.appending(path: "elsewhere")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "{}".write(to: folder.appending(path: "config.yaml"), atomically: true, encoding: .utf8)
        try "{}".write(to: folder.appending(path: "config.jsonc"), atomically: true, encoding: .utf8)
        let model = harness.model()

        model.serviceProgramChoice = "/custom/bin/git-reflector"
        model.serviceConfigChoice = folder.path
        try await eventually {
            model.serviceProgram == "/custom/bin/git-reflector"
                && model.serviceConfigFile == folder.appending(path: "config.yaml").path
        }
        model.installService(keepsSockets: false)
        try await eventually { !model.isChangingService && model.serviceReport != nil }
        #expect(
            service.commands.contains(
                "/custom/bin/git-reflector --config \(folder.appending(path: "config.yaml").path) service install"))

        // Kept for the next start of the app, and given up when the fields are emptied.
        #expect(harness.model().serviceProgramChoice == "/custom/bin/git-reflector")
        model.serviceProgramChoice = ""
        model.serviceConfigChoice = " "
        try await eventually { model.serviceProgram == FakeService.program }
    }

    @Test func takesAFolderForTheConfigurationInIt() throws {
        let service = FakeService()
        // A file is itself, there or not, and so is a folder's file to be.
        #expect(ServiceHost.configFile(at: "/nowhere/mine.toml") == "/nowhere/mine.toml")
        #expect(ServiceHost.configFile(at: service.folder.path) == service.folder.appending(path: "config.toml").path)
        try "{}".write(to: service.folder.appending(path: "config.yml"), atomically: true, encoding: .utf8)
        #expect(ServiceHost.configFile(at: service.folder.path) == service.folder.appending(path: "config.yml").path)
        // In git-reflector's order: JSON goes before the rest.
        try "{}".write(to: service.folder.appending(path: "config.json"), atomically: true, encoding: .utf8)
        #expect(ServiceHost.configFile(at: service.folder.path) == service.folder.appending(path: "config.json").path)
    }

    @Test func opensTheLog() async {
        let harness = Harness()
        harness.service.install()
        let model = harness.model()
        await model.refreshService()
        model.openServiceLog()
        #expect(harness.opened.value == ["open: /Users/me/Library/Logs/git-reflector.log"])
    }

    // MARK: - The control socket

    private static let starter = """
        # My reflector.
        listen = "127.0.0.1:2222"   # where clients come
        # control_socket = true

        [identities]
        dev-box = ["ssh-ed25519 AAAA dev-box"]   # the laptop

        """

    @Test func turnsTheControlSocketOnAndLeavesTheRestOfTheFile() async throws {
        let harness = Harness()
        let service = harness.service
        try Self.starter.write(to: service.configFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: service.configFile.path)
        let model = harness.model()
        await model.refreshService()

        model.turnOnControlSocket()
        try await eventually { !model.isChangingService && model.serviceReport != nil }
        #expect(model.serviceReport?.failed == false)
        #expect(model.controlSocketWaitsForRestart)
        #expect(
            try String(contentsOf: service.configFile, encoding: .utf8)
                == Self.starter.replacingOccurrences(of: "# control_socket = true", with: "control_socket = true"))
        // Still its owner's alone.
        let permissions = try FileManager.default.attributesOfItem(atPath: service.configFile.path)[.posixPermissions]
        #expect(permissions as? Int == 0o600)
        // git-reflector was asked whether it takes the file as it is now.
        #expect(service.commands.contains("\(FakeService.program) --config \(service.configFile.path) validate"))

        // Done from here once more, the file stays, and the reflector is started anew.
        model.turnOnControlSocket()
        try await eventually { !model.isChangingService }
        #expect(try String(contentsOf: service.configFile, encoding: .utf8).contains("\ncontrol_socket = true\n"))
        model.installService(keepsSockets: false)
        try await eventually { !model.isChangingService && !model.controlSocketWaitsForRestart }
    }

    @Test func putsTheFileBackWhenGitReflectorWontHaveIt() async throws {
        let service = FakeService()
        try Self.starter.write(to: service.configFile, atomically: true, encoding: .utf8)
        service.refuse("validate", with: CommandResult(status: 1, output: "error: control_socket: no such directory\n"))
        await #expect(throws: ServiceFailure.invalid("error: control_socket: no such directory")) {
            try await service.host.turnOnControlSocket(in: service.configFile.path, checkingWith: FakeService.program)
        }
        #expect(try String(contentsOf: service.configFile, encoding: .utf8) == Self.starter)
    }

    @Test func changesOnlyAFileItCanRead() async throws {
        let service = FakeService()
        let yaml = service.folder.appending(path: "config.yaml")
        try "listen: 127.0.0.1:2222\n".write(to: yaml, atomically: true, encoding: .utf8)
        await #expect(throws: ServiceFailure.notTOML(yaml.path)) {
            try await service.host.turnOnControlSocket(in: yaml.path, checkingWith: nil)
        }
        #expect(try String(contentsOf: yaml, encoding: .utf8) == "listen: 127.0.0.1:2222\n")

        try "control_socket = 3\n".write(to: service.configFile, atomically: true, encoding: .utf8)
        await #expect(throws: ServiceFailure.notUnderstood(service.configFile.path, line: 1)) {
            try await service.host.turnOnControlSocket(in: service.configFile.path, checkingWith: nil)
        }
        let missing = service.folder.appending(path: "none.toml").path
        await #expect(throws: ServiceFailure.self) {
            try await service.host.turnOnControlSocket(in: missing, checkingWith: nil)
        }
    }

    @Test func saysWhyTheControlSocketWasntTurnedOn() async throws {
        let harness = Harness()
        try "control_socket = 3\n".write(to: harness.service.configFile, atomically: true, encoding: .utf8)
        let model = harness.model()
        await model.refreshService()
        model.turnOnControlSocket()
        try await eventually { !model.isChangingService && model.serviceReport != nil }
        #expect(model.serviceReport?.failed == true)
        #expect(model.serviceReport?.said.contains("Line 1") == true)
        #expect(!model.controlSocketWaitsForRestart)
    }

    /// In a folder that takes no new files the configuration can be read and not replaced.
    @Test func saysWhyTheFileWasntWritten() async throws {
        let service = FakeService()
        try Self.starter.write(to: service.configFile, atomically: true, encoding: .utf8)
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: service.folder.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: service.folder.path) }
        do {
            _ = try await service.host.turnOnControlSocket(in: service.configFile.path, checkingWith: nil)
            Issue.record("it was written")
        } catch ServiceFailure.notWritten(let path, _) {
            #expect(path == service.configFile.path)
        }
        #expect(try String(contentsOf: service.configFile, encoding: .utf8) == Self.starter)
    }

    /// A configuration kept elsewhere and linked to stays a link, and the file it leads to
    /// is the one that changes.
    @Test func writesThroughALink() async throws {
        let service = FakeService()
        let real = service.folder.appending(path: "dotfiles-config.toml")
        try "listen = \"127.0.0.1:2222\"\n".write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: service.configFile, withDestinationURL: real)

        #expect(try await service.host.turnOnControlSocket(in: service.configFile.path, checkingWith: nil))
        #expect(try String(contentsOf: real, encoding: .utf8) == "listen = \"127.0.0.1:2222\"\ncontrol_socket = true\n")
        let kind =
            try FileManager.default.attributesOfItem(atPath: service.configFile.path)[.type] as? FileAttributeType
        #expect(kind == .typeSymbolicLink)
    }

    @Test func runsACommandAndTakesWhatItSaid() async {
        let said = await ServiceHost.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"])
        #expect(said == CommandResult(status: 3, output: "out\nerr\n"))
        let none = await ServiceHost.run("/nowhere/at/all", [])
        #expect(!none.succeeded)
    }
}
