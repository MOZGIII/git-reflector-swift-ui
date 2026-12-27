import AppKit
import ReflectorMock
import XCTest

/// The Service pane as a user has it. Nothing of this Mac's is touched: the app is told, in
/// its environment, to take two scripts of the test's own for git-reflector and for launchctl,
/// and a file in the test's folder for the agent.
nonisolated final class ServiceUITests: XCTestCase {
    private static let appIdentifier = "com.github.mozgiii.git-reflector-swift-ui"
    nonisolated(unsafe) private var reflector: MockReflector!
    nonisolated(unsafe) private var app: XCUIApplication!
    nonisolated(unsafe) private var folder: URL!
    nonisolated(unsafe) private var windows: [String: Any]?

    private var config: URL { folder.appending(path: "config.toml") }
    private var agent: URL { folder.appending(path: "git-reflector.plist") }
    private var log: URL { folder.appending(path: "commands.log") }
    private var commands: [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private static let starter = """
        # My reflector.
        listen = "127.0.0.1:2222"   # where clients come
        # control_socket = true

        [identities]
        dev-box = ["ssh-ed25519 AAAA dev-box"]   # the laptop

        """

    @MainActor override func setUp() async throws {
        continueAfterFailure = false
        // A socket's path can't be long, and the temporary directory's is.
        folder = URL(fileURLWithPath: "/tmp/gr-ui-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.starter.write(to: config, atomically: true, encoding: .utf8)
        // As git-reflector does it, as far as the app can tell: `service install` writes the
        // agent, and launchd then has it running.
        try script(
            named: "git-reflector",
            """
            #!/bin/sh
            echo "git-reflector $*" >> "\(log.path)"
            case "$*" in
              config-path) echo "\(config.path)" ;;
              *validate) echo "ok" ;;
              *"service install"*)
                sockets=""
                case "$*" in *--socket-activation) sockets="<key>Sockets</key><dict/>" ;; esac
                echo "<plist version=\\"1.0\\"><dict><key>ProgramArguments</key><array><string>$0</string><string>--config</string><string>\(config.path)</string></array>$sockets<key>StandardErrorPath</key><string>\(folder.path)/reflector.log</string></dict></plist>" > "\(agent.path)"
                echo 4242 > "\(folder.path)/running"
                echo "installed \(agent.path)" ;;
              *"service uninstall")
                mv "\(agent.path)" "\(agent.path).gone"
                mv "\(folder.path)/running" "\(folder.path)/stopped"
                echo "removed \(agent.path)" ;;
              *) echo "unknown: $*" >&2; exit 64 ;;
            esac
            """)
        try script(
            named: "launchctl",
            """
            #!/bin/sh
            case "$1" in
              print)
                [ -f "\(folder.path)/running" ] || { echo "Could not find service" >&2; exit 113; }
                printf 'gui/501/git-reflector = {\\n\\tstate = running\\n\\tpid = %s\\n}\\n' "$(cat "\(folder.path)/running")" ;;
              kickstart)
                echo "launchctl $*" >> "\(log.path)"
                echo 4343 > "\(folder.path)/running" ;;
            esac
            """)

        // The reflector that comes up is the one of this configuration, and says so.
        var state = MockReflector.scene()
        state["settings"] = MockReflector.settings(configFile: config.path)
        reflector = MockReflector(socketPath: folder.appending(path: "c.sock").path, state: state)
        app = XCUIApplication()
        windows = UserDefaults.standard.persistentDomain(forName: Self.appIdentifier)
        TestSettings.use(in: app)
        app.launchEnvironment["GIT_REFLECTOR_SERVICE_PROGRAM"] = folder.appending(path: "git-reflector").path
        app.launchEnvironment["GIT_REFLECTOR_SERVICE_LAUNCHCTL"] = folder.appending(path: "launchctl").path
        app.launchEnvironment["GIT_REFLECTOR_SERVICE_AGENT"] = agent.path
        app.launchArguments = [
            "-socketPath", reflector.socketPath, "-answersPrompts", "<true/>",
            "-notifiesOfPrompts", "<false/>",
            "-notifiesOfUnknownKeys", "<false/>", "-notifiesOfRefusals", "<false/>",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
        ]
    }

    @MainActor override func tearDown() async throws {
        app?.terminate()
        reflector?.stop()
        if let folder { try? FileManager.default.removeItem(at: folder) }
        TestSettings.clear()
        if let windows {
            UserDefaults.standard.setPersistentDomain(windows, forName: Self.appIdentifier)
        } else {
            UserDefaults.standard.removePersistentDomain(forName: Self.appIdentifier)
        }
    }

    /// From nothing to a reflector the app talks to, and back: the control socket turned on
    /// in the configuration, the service installed, restarted, installed again with launchd
    /// keeping the sockets, and removed.
    @MainActor func testSetsTheReflectorUpAsAServiceAndTakesItAway() throws {
        app.launch()
        XCTAssertTrue(app.staticTexts["No reflector"].waitForExistence(timeout: 10))
        app.buttons["Service…"].click()
        XCTAssertTrue(app.staticTexts["Not installed"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts[config.path].exists)
        XCTAssertTrue(app.staticTexts["No reflector answers at \(reflector.socketPath)"].exists)

        // The control socket, with the file's comments where they were.
        app.buttons["Turn On in the Configuration"].click()
        XCTAssertTrue(app.staticTexts["On in the configuration, from the next start"].waitForExistence(timeout: 5))
        XCTAssertEqual(
            try String(contentsOf: config, encoding: .utf8),
            Self.starter.replacingOccurrences(of: "# control_socket = true", with: "control_socket = true"))
        XCTAssertTrue(commands.contains("git-reflector --config \(config.path) validate"))

        // Installed, the reflector comes up, and the app finds it.
        app.buttons["Install"].click()
        try reflector.start()
        XCTAssertTrue(app.staticTexts["Running, as process 4242"].waitForExistence(timeout: 10))
        XCTAssertTrue(commands.contains("git-reflector --config \(config.path) service install"))
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["On, at \(reflector.socketPath)"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["installed \(agent.path)"].exists)

        app.buttons["Restart"].click()
        XCTAssertTrue(app.staticTexts["Running, as process 4343"].waitForExistence(timeout: 10))
        XCTAssertTrue(commands.contains { $0.hasPrefix("launchctl kickstart -k gui/") })

        // Again, with launchd to keep the sockets.
        let sockets = app.checkBoxes["keeps-sockets"]
        XCTAssertTrue(sockets.waitForExistence(timeout: 5))
        sockets.click()
        app.buttons["Install Again"].click()
        XCTAssertTrue(app.staticTexts["Running, as process 4242"].waitForExistence(timeout: 10))
        XCTAssertTrue(commands.contains("git-reflector --config \(config.path) service install --socket-activation"))

        app.buttons["Uninstall…"].click()
        let confirm = app.sheets.buttons["Uninstall"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        XCTAssertTrue(app.staticTexts["Not installed"].waitForExistence(timeout: 10))
        XCTAssertEqual(commands.last, "git-reflector service uninstall")
    }

    /// Settings name another git-reflector and another configuration, by the folder it is
    /// in, and those are the ones the pane then shows and runs.
    @MainActor func testUsesTheGitReflectorAndTheConfigurationNamedInSettings() throws {
        let elsewhere = folder.appending(path: "elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Self.starter.write(to: elsewhere.appending(path: "config.toml"), atomically: true, encoding: .utf8)
        try script(
            named: "other-reflector",
            "#!/bin/sh\necho \"other-reflector $*\" >> \"\(log.path)\"\necho 'installed by the other one'\n")
        let other = folder.appending(path: "other-reflector").path

        app.launch()
        XCTAssertTrue(app.staticTexts["No reflector"].waitForExistence(timeout: 10))
        app.buttons["Service…"].click()
        XCTAssertTrue(app.staticTexts[config.path].waitForExistence(timeout: 10))

        app.typeKey(",", modifierFlags: .command)
        let tab = app.toolbars.buttons["Service"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        tab.click()
        let program = app.textFields["git-reflector"]
        XCTAssertTrue(program.waitForExistence(timeout: 5))
        program.click()
        program.typeText(other + "\n")
        let configuration = app.textFields["Configuration"]
        configuration.click()
        configuration.typeText(elsewhere.path + "\n")
        app.typeKey("w", modifierFlags: .command)

        XCTAssertTrue(app.staticTexts[elsewhere.appending(path: "config.toml").path].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts[other].exists)
        app.buttons["Install"].click()
        XCTAssertTrue(app.staticTexts["installed by the other one"].waitForExistence(timeout: 10))
        XCTAssertTrue(
            commands.contains(
                "other-reflector --config \(elsewhere.appending(path: "config.toml").path) service install"))
    }

    /// What git-reflector says when it fails is what the pane shows.
    /// The same two, picked in the panel of the system: a program is a file, a configuration a
    /// file or the folder it is in.
    @MainActor func testChoosesTheGitReflectorAndTheConfiguration() throws {
        // By its real name: the panel says /private/var where the test says /var.
        let elsewhere = URL(fileURLWithPath: try real(folder.path)).appending(path: "elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try script(named: "other-reflector", "#!/bin/sh\n")
        let other = elsewhere.deletingLastPathComponent().appending(path: "other-reflector").path

        app.launch()
        XCTAssertTrue(app.staticTexts["No reflector"].waitForExistence(timeout: 10))
        app.typeKey(",", modifierFlags: .command)
        let tab = app.toolbars.buttons["Service"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        tab.click()
        choose(other, with: "choose-program")
        choose(elsewhere.path, with: "choose-config")

        XCTAssertEqual(try real(app.textFields["git-reflector"].value), other)
        XCTAssertEqual(try real(app.textFields["Configuration"].value), elsewhere.path)
    }

    /// What a field says, by its real name.
    private func real(_ value: Any?) throws -> String {
        let path = try XCTUnwrap(realpath(try XCTUnwrap(value as? String), nil))
        defer { free(path) }
        return String(cString: path)
    }

    /// Types a path into the panel that a button opens, and takes it.
    @MainActor private func choose(_ path: String, with button: String) {
        app.buttons[button].click()
        let panel = app.dialogs.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 10))
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText(path + "\n")
        let choose = panel.buttons["Choose"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: choose)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
        choose.click()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 10))
    }

    @MainActor func testSaysWhatGitReflectorSaidWhenItFails() throws {
        try script(named: "git-reflector", "#!/bin/sh\necho 'error: no configuration found' >&2\nexit 1\n")
        try reflector.start()
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        let item = app.outlines.staticTexts["Service"]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.click()
        XCTAssertTrue(app.staticTexts["Not installed"].waitForExistence(timeout: 10))
        app.buttons["Install"].click()
        XCTAssertTrue(app.staticTexts["error: no configuration found"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["That Didn't Work"].exists)
        XCTAssertTrue(app.staticTexts["Not installed"].exists)
    }

    private func script(named name: String, _ text: String) throws {
        let file = folder.appending(path: name)
        try text.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }
}
