import AppKit
import ReflectorMock
import XCTest

/// The app as a user has it, against a mock reflector that each test starts for itself.
nonisolated final class GitReflectorUITests: XCTestCase {
    nonisolated(unsafe) private var reflector: MockReflector!
    nonisolated(unsafe) private var app: XCUIApplication!
    /// What macOS keeps of the app's windows, to give back when a test is over. The app's settings
    /// are the tests' own: see `TestSettings`.
    nonisolated(unsafe) private var windows: [String: Any]?
    private static let appIdentifier = "com.github.mozgiii.git-reflector-swift-ui"
    /// Where the app writes which app it would have opened a file in, and opens none.
    nonisolated(unsafe) private var editorLog: URL!

    @MainActor override func setUp() async throws {
        continueAfterFailure = false
        // A socket's path can't be long, and the temporary directory's is.
        reflector = MockReflector(
            socketPath: "/tmp/gr-ui-\(UUID().uuidString.prefix(8)).sock", state: MockReflector.scene())
        try reflector.start()
        app = XCUIApplication()
        windows = UserDefaults.standard.persistentDomain(forName: Self.appIdentifier)
        TestSettings.use(in: app)
        editorLog = URL(fileURLWithPath: "/tmp/gr-ui-\(UUID().uuidString.prefix(8)).editors")
        app.launchEnvironment["GIT_REFLECTOR_EDITOR_LOG"] = editorLog.path
        // Given like this a setting is for one run of the app, whatever a test changes it to.
        app.launchArguments = [
            "-socketPath", reflector.socketPath, "-answersPrompts", "<true/>", "-notifiesOfPrompts", "<false/>",
            "-notifiesOfUnknownKeys", "<false/>", "-notifiesOfRefusals", "<false/>",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
        ]
    }

    @MainActor override func tearDown() async throws {
        app?.terminate()
        reflector?.stop()
        if let editorLog { try? FileManager.default.removeItem(at: editorLog) }
        TestSettings.clear()
        if let windows {
            UserDefaults.standard.setPersistentDomain(windows, forName: Self.appIdentifier)
        } else {
            UserDefaults.standard.removePersistentDomain(forName: Self.appIdentifier)
        }
    }

    /// No pane makes the window taller than the user has it.
    @MainActor func testKeepsTheSizeOfTheWindowInEveryPane() {
        UserDefaults.standard.removePersistentDomain(forName: Self.appIdentifier)
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        let window = app.windows.firstMatch
        let size = window.frame.size
        XCTAssertEqual(size.height, 580, accuracy: 1)
        let panes = [
            "Prompts", "Unknown Keys", "Access Refusals", "Metrics", "Identities", "Access Rules", "Rewrites",
            "Upstreams", "Service", "Activity",
        ]
        for pane in panes {
            open(pane)
            // The window would grow a moment after the pane is there.
            usleep(500_000)
            XCTAssertEqual(window.frame.size, size, "the window changed its size for \(pane)")
        }
        // Nor does one with nothing in it, or the lack of a reflector.
        reflector.restart(with: MockReflector.state())
        for pane in ["Prompts", "Access Refusals", "Activity"] {
            open(pane)
            usleep(500_000)
            XCTAssertEqual(window.frame.size, size, "the window changed its size for an empty \(pane)")
        }
        reflector.stop()
        XCTAssertTrue(app.staticTexts["No reflector"].waitForExistence(timeout: 10))
        usleep(500_000)
        XCTAssertEqual(window.frame.size, size, "the window changed its size with no reflector")
    }

    /// The pane picked in the sidebar has its symbol to be seen on the color of the selection. macOS
    /// draws a row with a number in it another way than one without.
    @MainActor func testShowsTheSymbolOfThePickedPane() throws {
        for look in ["light", "dark"] {
            app.launchEnvironment["GIT_REFLECTOR_APPEARANCE"] = look
            app.launch()
            XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
            for pane in ["Prompts", "Metrics"] {
                open(pane)
                // The selection takes its color.
                sleep(1)
                let contrast = try contrastOfSymbol(of: app.outlines.staticTexts[pane])
                XCTAssertGreaterThan(contrast, 0.2, "no symbol to be seen for \(pane) in \(look)")
            }
            app.terminate()
        }
    }

    /// How far apart the lightest and the darkest are where a row of the sidebar has its symbol.
    @MainActor private func contrastOfSymbol(of row: XCUIElement) throws -> CGFloat {
        let shot = XCUIScreen.main.screenshot().image
        let whole = try XCTUnwrap(shot.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let scale = CGFloat(whole.width) / (try XCTUnwrap(NSScreen.main)).frame.width
        // What macOS says is the name's place starts with the symbol.
        let symbol = CGRect(x: row.frame.minX, y: row.frame.midY - 8, width: 20, height: 16)
        let part = symbol.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        let picture = NSBitmapImageRep(cgImage: try XCTUnwrap(whole.cropping(to: part)))
        let levels = (0..<picture.pixelsWide).flatMap { x in
            (0..<picture.pixelsHigh).compactMap { y in
                picture.colorAt(x: x, y: y)?.usingColorSpace(.genericGray)?.whiteComponent
            }
        }
        return try XCTUnwrap(levels.max()) - XCTUnwrap(levels.min())
    }

    /// The list changes under an open popover, as it does with clients that try again and again:
    /// the popover stays, with what was typed in it.
    @MainActor func testKeepsAPopoverOpenWhileTheListChanges() {
        app.launch()
        open("Access Refusals")
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/secrets"].waitForExistence(timeout: 10))
        app.buttons["Allow…"].firstMatch.click()
        let credential = app.textFields["Upstream credential"]
        XCTAssertTrue(credential.waitForExistence(timeout: 5))
        credential.click()
        credential.typeText("half a na")
        reflector.change([
            "type": "access_refusal_seen", "id": "r2",
            "access_refusal": MockReflector.accessRefusal(
                identity: "dev-box", repository: "git@github.com:myorg/backend", reason: "not_allowed", write: true,
                firstSeen: Int(Date.now.timeIntervalSince1970) - 5, lastSeen: Int(Date.now.timeIntervalSince1970)),
        ])
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/backend"].waitForExistence(timeout: 5))
        XCTAssertEqual(credential.value as? String, "half a na")
        credential.typeText("me")
        XCTAssertEqual(credential.value as? String, "half a name")
        app.typeKey(.escape, modifierFlags: [])
        wait("the popover to close") { !credential.exists }
    }

    /// What the rules refused, the command that would allow it, and the refusal forgotten.
    @MainActor func testShowsWhatWasRefusedAndHowToAllowIt() {
        let kept = NSPasteboard.general.string(forType: .string)
        defer { restore(kept) }
        app.launch()
        open("Access Refusals")
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/secrets"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Fetch refused: no rule for this repository"].exists)

        app.buttons["Allow…"].click()
        let copy = app.buttons["Copy Command"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        // A rule logs in upstream with a list of credentials, and there is no saying which.
        XCTAssertFalse(copy.isEnabled)
        let credential = app.textFields["Upstream credential"]
        credential.click()
        credential.typeText("me")
        XCTAssertTrue(copy.isEnabled)
        copy.click()
        wait("the command to be copied") {
            NSPasteboard.general.string(forType: .string)
                == #"git-reflector repositories insert --json '{"identities":["ci-runner"],"url":"git@github.com:myorg/secrets","upstream_credential":"me"}'"#
        }
        app.typeKey(.escape, modifierFlags: [])

        // One the reflector comes to refuse shows with the others, the latest first.
        reflector.change([
            "type": "access_refusal_seen", "id": "r2",
            "access_refusal": MockReflector.accessRefusal(
                identity: "dev-box", repository: "git@github.com:myorg/backend", reason: "not_allowed", write: true,
                firstSeen: Int(Date.now.timeIntervalSince1970) - 5, lastSeen: Int(Date.now.timeIntervalSince1970)),
        ])
        XCTAssertTrue(app.staticTexts["Push refused: its rule allows fetching only"].waitForExistence(timeout: 5))
        app.buttons.matching(identifier: "Allow…").firstMatch.click()
        XCTAssertTrue(app.staticTexts["Change its rule"].waitForExistence(timeout: 5))
        app.buttons["Copy Command"].click()
        wait("the command to be copied") {
            NSPasteboard.general.string(forType: .string)
                == "git-reflector repositories show --deciding 'dev-box' 'git@github.com:myorg/backend'"
        }
        // A click beside it closes it: with no field in it, the keyboard isn't the popover's.
        app.staticTexts["git@github.com:myorg/secrets"].firstMatch.click()
        wait("the popover to close") { !self.app.staticTexts["Change its rule"].exists }

        app.menuButtons.firstMatch.click()
        app.menuItems["Forget"].click()
        wait("the reflector to be told to forget it") {
            self.reflector.requests.contains("DELETE /access-refusals/r2")
        }
        XCTAssertFalse(app.staticTexts["Push refused: its rule allows fetching only"].exists)
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/secrets"].exists)
    }

    // MARK: - What it shows

    @MainActor func testShowsWhatTheReflectorIsDoing() {
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/backend"].exists)
        XCTAssertTrue(app.buttons["Terminate"].exists)

        open("Unknown Keys")
        XCTAssertTrue(
            app.staticTexts["SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s"].waitForExistence(timeout: 5))
        open("Identities")
        XCTAssertTrue(app.staticTexts["ci-runner"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Open in Editor"].exists)
        open("Access Rules")
        XCTAssertTrue(app.staticTexts["asks first"].waitForExistence(timeout: 5))
        open("Rewrites")
        XCTAssertTrue(app.staticTexts["/github/*"].waitForExistence(timeout: 5))
        open("Upstreams")
        XCTAssertTrue(app.staticTexts["Host github.com"].waitForExistence(timeout: 5))
    }

    @MainActor func testShowsChangesAsTheyHappen() {
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["git@gitlab.com:group/subgroup/project"].exists)

        reflector.startTransfer(identity: "ci-runner", repository: "git@gitlab.com:group/subgroup/project")
        XCTAssertTrue(app.staticTexts["git@gitlab.com:group/subgroup/project"].waitForExistence(timeout: 5))
    }

    // MARK: - What it does

    @MainActor func testAllowsAPrompt() {
        app.launch()
        open("Prompts")
        XCTAssertTrue(app.staticTexts["ci-runner wants to fetch"].waitForExistence(timeout: 10))
        // The reflector gives up on a prompt that no client says it has.
        wait("the app to say it has the prompt") { self.reflector.requests == ["POST /prompts/p1/seen"] }

        app.buttons["Allow"].click()
        XCTAssertTrue(app.staticTexts["Nothing to confirm"].waitForExistence(timeout: 5))
        XCTAssertEqual(reflector.requests.last, #"POST /prompts/p1 {"answer":"allow"}"#)

        open("Activity")
        XCTAssertTrue(app.staticTexts["git@github.com:someone/their-lib"].waitForExistence(timeout: 5))
    }

    @MainActor func testDeniesAPrompt() {
        app.launch()
        open("Prompts")
        XCTAssertTrue(app.buttons["Deny"].waitForExistence(timeout: 10))
        app.buttons["Deny"].click()
        XCTAssertTrue(app.staticTexts["Nothing to confirm"].waitForExistence(timeout: 5))
        XCTAssertEqual(reflector.requests.last, #"POST /prompts/p1 {"answer":"deny"}"#)
    }

    @MainActor func testTerminatesATransfer() {
        app.launch()
        XCTAssertTrue(app.buttons["Terminate"].waitForExistence(timeout: 10))
        app.buttons["Terminate"].click()

        wait("the transfer to be cut off") { self.reflector.requests.contains("DELETE /transfers/t1") }
        XCTAssertTrue(app.staticTexts["Ended since the app started"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Terminate"].exists)
    }

    @MainActor func testForgetsAnUnknownKey() {
        app.launch()
        open("Unknown Keys")
        XCTAssertTrue(app.buttons["Add to Identity…"].waitForExistence(timeout: 10))
        // One that is offered while the pane is open gets a whole row of its own.
        var another = MockReflector.scene()["unknown_keys"] as? [String: [String: Any]] ?? [:]
        another["k1"]?["fingerprint"] = "SHA256:another"
        another["k1"]?["last_seen"] = Int(Date.now.timeIntervalSince1970)
        reflector.change(["type": "unknown_key_seen", "id": "k2", "unknown_key": another["k1"] ?? [:]])
        XCTAssertTrue(app.staticTexts["SHA256:another"].waitForExistence(timeout: 5))
        let adding = app.buttons.matching(identifier: "Add to Identity…")
        wait("both keys to have their buttons") { adding.count == 2 }
        XCTAssertTrue(adding.element(boundBy: 0).isHittable && adding.element(boundBy: 1).isHittable)
        app.menuButtons.firstMatch.click()
        app.menuItems["Forget"].click()
        wait("the reflector to be told to forget it") { self.reflector.requests.contains("DELETE /unknown-keys/k2") }
        app.menuButtons.firstMatch.click()
        app.menuItems["Forget"].click()

        XCTAssertTrue(app.staticTexts["No unknown keys"].waitForExistence(timeout: 5))
        XCTAssertTrue(reflector.requests.contains("DELETE /unknown-keys/k1"))
    }

    // MARK: - The menu bar

    @MainActor func testAnswersAPromptFromTheMenuBar() {
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        // The window is on Activity, which has no prompts: what is found of one is the menu's.
        XCTAssertFalse(app.staticTexts["ci-runner wants to fetch"].exists)

        openMenu()
        XCTAssertTrue(app.staticTexts["ci-runner wants to fetch"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["git@github.com:someone/their-lib"].exists)
        XCTAssertTrue(app.staticTexts["1 unknown key offered"].exists)
        XCTAssertTrue(app.buttons["Allow"].exists)

        app.buttons["Deny"].click()
        wait("the answer to reach the reflector") {
            self.reflector.requests.last == #"POST /prompts/p1 {"answer":"deny"}"#
        }
        wait("the prompt to leave the menu") { !self.app.staticTexts["ci-runner wants to fetch"].exists }
    }

    @MainActor func testOpensTheWindowFromTheMenuBar() {
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        app.typeKey("w", modifierFlags: .command)
        wait("the window to close") { !self.app.outlines.staticTexts["Activity"].exists }

        // The app stays in the menu bar, and connected, with its window closed.
        openMenu()
        XCTAssertTrue(app.buttons["Open Git Reflector"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/backend"].exists)
        app.buttons["Open Git Reflector"].click()
        XCTAssertTrue(app.outlines.staticTexts["Activity"].waitForExistence(timeout: 5))
    }

    @MainActor func testIsInTheDockOnlyWhileAWindowIsOpen() throws {
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        let running = try XCTUnwrap(
            NSRunningApplication.runningApplications(withBundleIdentifier: Self.appIdentifier).first)
        wait("the app to be in the Dock") { running.activationPolicy == .regular }

        // Settings is a window as well: with it open the app stays, whatever else closes.
        openSettings("General")
        // A click in the main window brings it before Settings, to be the one that closes.
        app.outlines.staticTexts["Activity"].click()
        app.typeKey("w", modifierFlags: .command)
        wait("the window to close") { !self.app.outlines.staticTexts["Activity"].exists }
        XCTAssertEqual(running.activationPolicy, .regular)
        app.typeKey("w", modifierFlags: .command)
        wait("the app to leave the Dock") { running.activationPolicy == .accessory }

        // What the menu bar item opens is no window to be in the Dock for.
        openMenu()
        XCTAssertTrue(app.buttons["Open Git Reflector"].waitForExistence(timeout: 5))
        XCTAssertEqual(running.activationPolicy, .accessory)
        app.buttons["Open Git Reflector"].click()
        XCTAssertTrue(app.outlines.staticTexts["Activity"].waitForExistence(timeout: 5))
        wait("the app to be back in the Dock") { running.activationPolicy == .regular }
        // In front, with its menus, as an app opened from the Dock is.
        wait("the app to be in front") { running.isActive }
        XCTAssertTrue(app.menuBars.menuBarItems["Window"].exists)
    }

    @MainActor func testSaysInTheMenuBarWhetherTheReflectorIsThere() {
        reflector.beginStarting()
        app.launch()
        // With the window closed, what is found is the menu's.
        XCTAssertTrue(app.outlines.staticTexts["Activity"].waitForExistence(timeout: 10))
        app.typeKey("w", modifierFlags: .command)
        wait("the window to close") { !self.app.outlines.staticTexts["Activity"].exists }

        openMenu()
        XCTAssertTrue(app.staticTexts["Connecting…"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Nothing in progress"].exists)

        reflector.finishStarting()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/backend"].exists)

        reflector.stop()
        XCTAssertTrue(app.staticTexts["Not connected"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["git@github.com:myorg/backend"].exists)
    }

    @MainActor func testShowsOnlySoMuchInTheMenuBarAndQuitsFromThere() {
        // Eight transfers with the one of the scene, and the menu has room for six.
        for number in 1...7 {
            reflector.startTransfer(identity: "ci-runner", repository: "git@example.com:many/number-\(number)")
        }
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        app.typeKey("w", modifierFlags: .command)
        wait("the window to close") { !self.app.outlines.staticTexts["Activity"].exists }

        openMenu()
        XCTAssertTrue(app.staticTexts["and 2 more"].waitForExistence(timeout: 5))
        let listed = app.staticTexts.matching(
            NSPredicate(format: "value BEGINSWITH %@", "git@example.com:many/number-"))
        XCTAssertLessThanOrEqual(listed.count, 6)

        // Allow there answers the prompt as Allow in the window does.
        app.buttons["Allow"].click()
        wait("the answer to reach the reflector") {
            self.reflector.requests.last == #"POST /prompts/p1 {"answer":"allow"}"#
        }
        XCTAssertTrue(app.staticTexts["and 3 more"].waitForExistence(timeout: 5))

        app.buttons["Quit"].click()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
    }

    // MARK: - A key for an identity

    @MainActor func testWritesTheCommandThatAddsAKeyToAnIdentity() {
        let kept = NSPasteboard.general.string(forType: .string)
        defer { restore(kept) }
        app.launch()
        open("Unknown Keys")
        XCTAssertTrue(app.buttons["Add to Identity…"].waitForExistence(timeout: 10))
        app.buttons["Add to Identity…"].click()

        XCTAssertTrue(app.staticTexts["Add this key to an identity"].waitForExistence(timeout: 5))
        // With no identity named there is nothing worth copying yet.
        XCTAssertFalse(app.buttons["Copy Command"].isEnabled)

        app.menuButtons["Existing"].click()
        app.menuItems["ci-runner"].click()
        XCTAssertTrue(app.buttons["Copy Command"].isEnabled)
        app.buttons["Copy Command"].click()
        XCTAssertTrue(app.buttons["Copied"].waitForExistence(timeout: 5))
        XCTAssertEqual(
            NSPasteboard.general.string(forType: .string),
            "printf '%s\\n' 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIStrangerStrangerStrangerStrangerStranger someone@laptop'"
                + " | git-reflector identities add 'ci-runner' -")
    }

    @MainActor func testCopiesWhatIsKnownOfAnUnknownKey() {
        let kept = NSPasteboard.general.string(forType: .string)
        defer { restore(kept) }
        app.launch()
        open("Unknown Keys")
        XCTAssertTrue(app.buttons["Add to Identity…"].waitForExistence(timeout: 10))

        app.menuButtons.firstMatch.click()
        app.menuItems["Copy Fingerprint"].click()
        wait("the fingerprint to be copied") {
            NSPasteboard.general.string(forType: .string) == "SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s"
        }

        app.menuButtons.firstMatch.click()
        app.menuItems["Copy Public Key"].click()
        wait("the key to be copied") {
            NSPasteboard.general.string(forType: .string)
                == "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIStrangerStrangerStrangerStrangerStranger someone@laptop"
        }
    }

    @MainActor func testCopiesAKeyOfAnIdentity() {
        let kept = NSPasteboard.general.string(forType: .string)
        defer { restore(kept) }
        app.launch()
        open("Identities")
        let copy = app.buttons.matching(identifier: "Copy the public key")
        XCTAssertTrue(copy.firstMatch.waitForExistence(timeout: 10))
        // A button for each key: two of ci-runner, which comes first, and one of dev-box.
        XCTAssertEqual(copy.count, 3)

        copy.element(boundBy: 1).click()
        wait("the key to be copied") {
            NSPasteboard.general.string(forType: .string)
                == "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDiDi ci-2"
        }
    }

    // MARK: - When the reflector says no

    @MainActor func testSaysWhatTheReflectorSaidWhenItRefuses() {
        app.launch()
        XCTAssertTrue(app.buttons["Terminate"].waitForExistence(timeout: 10))
        reflector.refuse(with: (500, "internal", "the reflector is out of sorts"))
        app.buttons["Terminate"].click()

        XCTAssertTrue(app.staticTexts["The reflector didn't do that"].waitForExistence(timeout: 10))
        let said = NSPredicate(format: "value CONTAINS %@", "the reflector is out of sorts")
        XCTAssertTrue(app.staticTexts.matching(said).firstMatch.exists)
        XCTAssertEqual(reflector.requests.last, "DELETE /transfers/t1")

        // The transfer is still there once the alert is put away, and can be tried again.
        app.typeKey(.return, modifierFlags: [])
        wait("the alert to go") { !self.app.staticTexts["The reflector didn't do that"].exists }
        reflector.refuse(with: nil)
        app.buttons["Terminate"].click()
        XCTAssertTrue(app.staticTexts["Ended since the app started"].waitForExistence(timeout: 5))
    }

    // MARK: - The configuration file

    /// The app picks no editor of its own: until the user says otherwise, the file goes to
    /// macOS to open as it would from Finder.
    @MainActor func testLeavesOpeningTheConfigurationFileToMacOS() {
        app.launch()
        openConfigurationFile()
        wait("the file to be opened") { self.opened == ["system\t/Users/me/.git-reflector/config.toml"] }
    }

    @MainActor func testOpensTheConfigurationFileInTheAppThatWasChosen() {
        // As the settings would have them after "Choose…", which opens a panel of the system.
        app.launchArguments += ["-editorKind", "app", "-editorApp", "/System/Applications/TextEdit.app"]
        app.launch()
        openConfigurationFile()
        wait("the file to be opened") {
            self.opened == ["app\t/Users/me/.git-reflector/config.toml\t/System/Applications/TextEdit.app"]
        }

        // Settings say which app it is, and offer to choose another.
        openSettings("Editor")
        XCTAssertTrue(app.staticTexts["TextEdit"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Choose…"].exists)
    }

    /// Choosing the app as a user does, in the panel of the system.
    @MainActor func testChoosesTheAppToOpenTheConfigurationFileIn() {
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        openSettings("Editor")
        XCTAssertTrue(app.staticTexts["Open files with"].waitForExistence(timeout: 5))
        app.popUpButtons.matching(NSPredicate(format: "value == %@", "The app macOS picks")).firstMatch.click()
        app.menuItems["An app I choose"].click()
        XCTAssertTrue(app.staticTexts["None chosen"].waitForExistence(timeout: 5))

        // Backing out of the panel chooses nothing.
        app.buttons["Choose…"].click()
        let panel = app.dialogs.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 10))
        XCTAssertTrue(panel.staticTexts["The app to open the reflector's configuration file in"].exists)
        panel.buttons["Cancel"].click()
        wait("the panel to close") { !panel.exists }
        XCTAssertTrue(app.staticTexts["None chosen"].exists)

        // The panel takes a path typed into its "Go to the folder" field.
        app.buttons["Choose…"].click()
        XCTAssertTrue(panel.waitForExistence(timeout: 10))
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText("/System/Applications/TextEdit.app\n")
        let choose = panel.buttons["Choose"]
        // The panel can be away from the tree for a moment as "Go to the folder" closes, and what
        // isn't there can't be asked whether it is enabled: an expectation waits for it.
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: choose)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
        choose.click()
        wait("the panel to close") { !panel.exists }
        XCTAssertTrue(app.staticTexts["TextEdit"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["None chosen"].exists)

        // And that is the app the file opens in from then on.
        app.typeKey("w", modifierFlags: .command)
        openConfigurationFile()
        wait("the file to be opened") {
            self.opened == ["app\t/Users/me/.git-reflector/config.toml\t/System/Applications/TextEdit.app"]
        }
    }

    /// The whole way with a command, written in Settings as a user would: nothing stands in
    /// for anything here, and the command is one that only writes down what it was given.
    @MainActor func testOpensTheConfigurationFileWithTheCommandThatWasWritten() throws {
        let output = URL(fileURLWithPath: "/tmp/gr-ui-\(UUID().uuidString.prefix(8)).opened")
        defer { try? FileManager.default.removeItem(at: output) }
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))

        openSettings("Editor")
        // The one pop-up button of Settings, next to "Open files with".
        XCTAssertTrue(app.staticTexts["Open files with"].waitForExistence(timeout: 5))
        let kind = app.popUpButtons.matching(NSPredicate(format: "value == %@", "The app macOS picks")).firstMatch
        XCTAssertTrue(kind.exists)
        XCTAssertEqual(kind.value as? String, "The app macOS picks")
        // With macOS picking there is no command to write, and no app to choose.
        XCTAssertFalse(app.textFields["Command"].exists)
        XCTAssertFalse(app.buttons["Choose…"].exists)

        kind.click()
        app.menuItems["A command"].click()
        let command = app.textFields["Command"]
        XCTAssertTrue(command.waitForExistence(timeout: 5))
        command.click()
        command.typeText("printf 'opened %s' {file} >\(output.path)")
        app.typeKey("w", modifierFlags: .command)

        openConfigurationFile()
        wait("the command to have run") {
            (try? String(contentsOf: output, encoding: .utf8)) == "opened /Users/me/.git-reflector/config.toml"
        }
        XCTAssertTrue(opened.isEmpty)
        XCTAssertFalse(app.staticTexts["The file didn't open"].exists)
    }

    @MainActor func testSaysWhenTheCommandFails() {
        app.launchArguments += [
            "-editorKind", "command", "-editorCommand", "echo 'no such editor here' >&2; exit 3; :",
        ]
        app.launch()
        openConfigurationFile()

        XCTAssertTrue(app.staticTexts["The file didn't open"].waitForExistence(timeout: 10))
        let said = NSPredicate(format: "value CONTAINS %@ AND value CONTAINS %@", "status 3", "no such editor here")
        XCTAssertTrue(app.staticTexts.matching(said).firstMatch.exists)
        // From there it is one step to where the command is.
        XCTAssertTrue(app.buttons["Settings…"].exists)
        app.buttons["OK"].click()
        wait("the alert to go") { !self.app.staticTexts["The file didn't open"].exists }
    }

    /// Finder for real, since it is always there: a window of it comes up on the folder of the
    /// configuration file, with the file in it, and the test closes the window again.
    @MainActor func testShowsTheConfigurationFileInFinder() throws {
        let folder = URL(fileURLWithPath: "/tmp/gr-ui-\(UUID().uuidString.prefix(8))-config")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "reflector.toml")
        try Data("# a reflector's configuration\n".utf8).write(to: file)
        reflector.restart(with: MockReflector.state(configFile: file.path))

        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        let window = finder.windows[folder.lastPathComponent]
        XCTAssertFalse(window.exists)

        app.launch()
        open("Identities")
        XCTAssertTrue(app.buttons["Show in Finder"].waitForExistence(timeout: 10))
        app.buttons["Show in Finder"].click()

        XCTAssertTrue(window.waitForExistence(timeout: 15), "no Finder window on \(folder.lastPathComponent)")
        defer { window.buttons[XCUIIdentifierCloseWindow].click() }
        let named = NSPredicate(
            format: "value == %@ OR label == %@ OR title == %@", "reflector.toml", "reflector.toml", "reflector.toml")
        let shown = window.descendants(matching: .any).matching(named).firstMatch
        XCTAssertTrue(shown.waitForExistence(timeout: 10), "the file isn't in the window")
        // Nothing was handed to an editor on the way.
        XCTAssertTrue(opened.isEmpty)
    }

    /// An editor for real, this once: TextEdit, which every Mac has, with a file the test
    /// makes. The test quits TextEdit after, unless it was running before the test came.
    @MainActor func testOpensTheConfigurationFileInARealEditor() throws {
        let editor = XCUIApplication(bundleIdentifier: "com.apple.TextEdit")
        try XCTSkipIf(editor.state != .notRunning, "TextEdit is in use, and the test would have to quit it")
        let folder = URL(fileURLWithPath: "/tmp/gr-ui-\(UUID().uuidString.prefix(8))-edit")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "reflector-\(UUID().uuidString.prefix(6)).toml")
        try Data("# a reflector's configuration\n".utf8).write(to: file)
        reflector.restart(with: MockReflector.state(configFile: file.path))

        app.launchEnvironment["GIT_REFLECTOR_EDITOR_LOG"] = nil
        app.launchArguments += ["-editorKind", "app", "-editorApp", "/System/Applications/TextEdit.app"]
        app.launch()
        open("Identities")
        XCTAssertTrue(app.buttons["Open in Editor"].waitForExistence(timeout: 10))
        app.buttons["Open in Editor"].click()
        defer { editor.terminate() }

        XCTAssertTrue(editor.wait(for: .runningForeground, timeout: 20), "TextEdit didn't come up")
        let window = editor.windows.matching(NSPredicate(format: "title CONTAINS %@", file.lastPathComponent))
            .firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15), "TextEdit has no window on \(file.lastPathComponent)")
        XCTAssertFalse(app.staticTexts["The file didn't open"].exists)
    }

    /// The same bar, with the same file, is under each of the panes of the configuration.
    @MainActor func testOffersTheConfigurationFileUnderEachPaneOfIt() {
        app.launch()
        for pane in ["Identities", "Access Rules", "Rewrites", "Upstreams"] {
            open(pane)
            XCTAssertTrue(app.buttons["Open in Editor"].waitForExistence(timeout: 10), pane)
            XCTAssertTrue(configurationFile.exists, pane)
            XCTAssertTrue(app.buttons["Show in Finder"].exists, pane)
        }
        open("Activity")
        wait("the bar to go with the pane") { !self.app.buttons["Open in Editor"].exists }
        XCTAssertTrue(opened.isEmpty)
    }

    // MARK: - Notifications, the real ones

    /// A prompt that waits is on the screen as a notification, also with the app in front,
    /// and Allow in it is an answer.
    @MainActor func testAllowsFromANotification() throws {
        try haveMacOS(allowNotifications: true)
        launchWantingNotifications()
        let note = notification(saying: "ci-runner wants to fetch")
        XCTAssertTrue(note.waitForExistence(timeout: 10), "no notification of the prompt; \(whatMacOSShows)")
        XCTAssertTrue(note.label.contains("git@github.com:someone/their-lib"), note.label)
        XCTAssertTrue(note.label.contains("From 192.0.2.77:50123"), note.label)

        choose("Allow", in: note)
        wait("the reflector to be told") { self.reflector.requests.last == #"POST /prompts/p1 {"answer":"allow"}"# }
        // The prompt is over, in the app and on the screen.
        wait("the notification to go") { !note.exists }
        open("Prompts")
        XCTAssertTrue(app.staticTexts["Nothing to confirm"].waitForExistence(timeout: 5))
    }

    /// The case notifications are for: the user is in another app when a request comes. The
    /// answer is given where the notification is, and the user stays where they were.
    @MainActor func testDeniesFromANotificationWithoutComingToTheApp() throws {
        try haveMacOS(allowNotifications: true)
        reflector.restart(with: MockReflector.state())
        launchWantingNotifications()
        XCUIApplication(bundleIdentifier: "com.apple.finder").activate()
        wait("the app to be behind") { self.app.state == .runningBackground }

        let prompt = reflector.openPrompt(
            identity: "dev-box", repository: "git@example.com:team/service", service: "git-receive-pack")
        let note = notification(saying: "dev-box wants to push")
        XCTAssertTrue(note.waitForExistence(timeout: 10), "no notification of the prompt; \(whatMacOSShows)")
        choose("Deny", in: note)

        wait("the reflector to be told") {
            self.reflector.requests.last == "POST /prompts/\(prompt) {\"answer\":\"deny\"}"
        }
        wait("the notification to go") { !note.exists }
        XCTAssertEqual(app.state, .runningBackground, "answering brought the app to the front")
    }

    /// With Allow alone asked for in Settings, macOS gives it a button of its own.
    @MainActor func testAllowsWithTheOneButtonOfANotification() throws {
        try haveMacOS(allowNotifications: true)
        app.launchArguments += ["-notificationActions", "allowOnly"]
        launchWantingNotifications()
        let note = notification(saying: "ci-runner wants to fetch")
        XCTAssertTrue(note.waitForExistence(timeout: 10), "no notification of the prompt; \(whatMacOSShows)")
        point(at: note)
        XCTAssertTrue(note.buttons["Allow"].waitForExistence(timeout: 5))
        XCTAssertFalse(note.menuButtons["Options"].exists)
        note.buttons["Allow"].click()

        wait("the reflector to be told") { self.reflector.requests.last == #"POST /prompts/p1 {"answer":"allow"}"# }
        wait("the notification to go") { !note.exists }
    }

    /// What the notifications offer is chosen in Settings, and holds from the next one on.
    @MainActor func testChoosesInSettingsWhatANotificationOffers() throws {
        try haveMacOS(allowNotifications: true)
        reflector.restart(with: MockReflector.state())
        launchWantingNotifications()
        openSettings("Prompts")
        let offers = app.popUpButtons.matching(NSPredicate(format: "value == %@", "Allow and Deny, in a menu"))
            .firstMatch
        XCTAssertTrue(offers.waitForExistence(timeout: 5))
        offers.click()
        app.menuItems["Allow, as a button"].click()
        app.typeKey("w", modifierFlags: .command)

        reflector.openPrompt(identity: "dev-box", repository: "git@example.com:team/service")
        let note = notification(saying: "dev-box wants to fetch")
        XCTAssertTrue(note.waitForExistence(timeout: 10), "no notification of the prompt; \(whatMacOSShows)")
        point(at: note)
        XCTAssertTrue(note.buttons["Allow"].waitForExistence(timeout: 5))
        XCTAssertFalse(note.menuButtons["Options"].exists)
    }

    /// A prompt that is over, answered elsewhere or run out, takes its notification with it:
    /// one left on the screen would offer an answer to nothing.
    @MainActor func testTakesTheNotificationBackWhenThePromptCloses() throws {
        try haveMacOS(allowNotifications: true)
        launchWantingNotifications()
        let note = notification(saying: "ci-runner wants to fetch")
        XCTAssertTrue(note.waitForExistence(timeout: 10), "no notification of the prompt; \(whatMacOSShows)")
        // Under the pointer it stays for as long as the pointer does, so its going is the app's doing.
        point(at: note)
        XCTAssertTrue(note.buttons["Close"].waitForExistence(timeout: 5))

        reflector.change(["type": "prompt_closed", "id": "p1", "outcome": "unanswered"])
        wait("the notification to go") { !note.exists }
        XCTAssertEqual(reflector.requests, ["POST /prompts/p1/seen"])
    }

    /// And so does a reflector that goes away: its prompts went with it.
    @MainActor func testTakesTheNotificationBackWhenTheReflectorGoes() throws {
        try haveMacOS(allowNotifications: true)
        launchWantingNotifications()
        let note = notification(saying: "ci-runner wants to fetch")
        XCTAssertTrue(note.waitForExistence(timeout: 10), "no notification of the prompt; \(whatMacOSShows)")
        point(at: note)
        XCTAssertTrue(note.buttons["Close"].waitForExistence(timeout: 5))

        reflector.stop()
        wait("the notification to go") { !note.exists }
    }

    /// Quitting the app takes its notifications along.
    @MainActor func testTakesTheNotificationBackWhenTheAppQuits() throws {
        try haveMacOS(allowNotifications: true)
        launchWantingNotifications()
        let note = notification(saying: "ci-runner wants to fetch")
        XCTAssertTrue(note.waitForExistence(timeout: 10), "no notification of the prompt; \(whatMacOSShows)")
        point(at: note)
        XCTAssertTrue(note.buttons["Close"].waitForExistence(timeout: 5))

        // The keys go to the app again: the pointer's being over the notification took them.
        app.activate()
        app.typeKey("q", modifierFlags: .command)
        wait("the app to quit") { self.app.state == .notRunning }
        wait("the notification to go") { !note.exists }
    }

    /// Clicking the notification itself is no answer. It brings the app up, with the prompt.
    @MainActor func testComesToTheFrontWhenANotificationIsClicked() throws {
        try haveMacOS(allowNotifications: true)
        reflector.restart(with: MockReflector.state())
        launchWantingNotifications()
        XCUIApplication(bundleIdentifier: "com.apple.finder").activate()
        wait("the app to be behind") { self.app.state == .runningBackground }

        let prompt = reflector.openPrompt(identity: "dev-box", repository: "git@example.com:team/service")
        let note = notification(saying: "dev-box wants to fetch")
        XCTAssertTrue(note.waitForExistence(timeout: 10), "no notification of the prompt; \(whatMacOSShows)")
        note.click()

        wait("the app to come to the front") { self.app.state == .runningForeground }
        XCTAssertEqual(reflector.requests, ["POST /prompts/\(prompt)/seen"])
        open("Prompts")
        XCTAssertTrue(app.staticTexts["dev-box wants to fetch"].waitForExistence(timeout: 5))
    }

    /// With notifications not wanted in the app there are none, whatever macOS allows.
    @MainActor func testShowsNoNotificationWhenNoneAreWanted() throws {
        try haveMacOS(allowNotifications: true)
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        wait("the app to say it has the prompt") { self.reflector.requests == ["POST /prompts/p1/seen"] }
        XCTAssertFalse(notification(saying: "ci-runner wants to fetch").waitForExistence(timeout: 3))
    }

    // MARK: - The panel of prompts

    /// With the panel on, a prompt that waits is on the screen with a button for each answer.
    @MainActor func testAllowsInThePanel() {
        app.launchArguments += ["-showsPromptPanel", "<true/>"]
        app.launch()
        // The window is on Activity, so these are the panel's: no other Allow is on the screen.
        XCTAssertTrue(app.buttons["Allow"].waitForExistence(timeout: 10), "no panel with the prompt")
        XCTAssertTrue(app.staticTexts["ci-runner wants to fetch"].exists)
        XCTAssertTrue(app.staticTexts["git@github.com:someone/their-lib"].exists)
        XCTAssertTrue(app.buttons["Deny"].exists)

        app.buttons["Allow"].click()
        wait("the reflector to be told") { self.reflector.requests.last == #"POST /prompts/p1 {"answer":"allow"}"# }
        wait("the panel to go") { !self.app.buttons["Allow"].exists }
    }

    /// A refused request and an unknown key in the panel: one put away, the other shown in
    /// the app.
    @MainActor func testShowsAndDismissesWhatWasRefusedInThePanel() {
        app.launchArguments += ["-showsRefusalsInPanel", "<true/>", "-showsUnknownKeysInPanel", "<true/>"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Dismiss"].exists)

        let now = Int(Date.now.timeIntervalSince1970)
        reflector.change([
            "type": "access_refusal_seen", "id": "r2",
            "access_refusal": MockReflector.accessRefusal(
                identity: "dev-box", repository: "git@github.com:myorg/backend", reason: "not_allowed", write: true,
                firstSeen: now, lastSeen: now),
        ])
        XCTAssertTrue(app.staticTexts["Push refused for dev-box"].waitForExistence(timeout: 5), "no panel")
        XCTAssertTrue(app.staticTexts["Its rule allows fetching only, from 192.0.2.77:50200"].exists)
        app.buttons["Dismiss"].click()
        wait("the panel to go") { !self.app.staticTexts["Push refused for dev-box"].exists }

        var key = MockReflector.scene()["unknown_keys"] as? [String: [String: Any]] ?? [:]
        key["k1"]?["fingerprint"] = "SHA256:another"
        reflector.change(["type": "unknown_key_seen", "id": "k2", "unknown_key": key["k1"] ?? [:]])
        XCTAssertTrue(app.staticTexts["An unknown key was offered"].waitForExistence(timeout: 5))
        app.buttons["Show"].click()
        // The window goes to the pane it is about, and the panel is done with it.
        XCTAssertTrue(app.buttons["Add to Identity…"].waitForExistence(timeout: 5))
        wait("the panel to go") { !self.app.buttons["Dismiss"].exists }
    }

    /// The user is in another app when a request comes. The panel shows over it, the answer
    /// is given there, and the user stays where they were.
    @MainActor func testDeniesInThePanelWithoutComingToTheApp() {
        reflector.restart(with: MockReflector.state())
        app.launchArguments += ["-showsPromptPanel", "<true/>"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Deny"].exists)
        XCUIApplication(bundleIdentifier: "com.apple.finder").activate()
        wait("the app to be behind") { self.app.state == .runningBackground }

        let prompt = reflector.openPrompt(
            identity: "dev-box", repository: "git@example.com:team/service", service: "git-receive-pack")
        XCTAssertTrue(
            app.staticTexts["dev-box wants to push"].waitForExistence(timeout: 10), "no panel with the prompt")
        // Clicked as a point of the screen: a click on a button as the app's would have the
        // test bring the app to the front itself, which is what this is to tell apart.
        let deny = app.buttons["Deny"].frame
        let menuBar = XCUIApplication(bundleIdentifier: "com.apple.finder").menuBars.firstMatch
        XCTAssertEqual(menuBar.frame.origin, .zero)
        menuBar.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: deny.midX, dy: deny.midY)).click()

        wait("the reflector to be told") {
            self.reflector.requests.last == "POST /prompts/\(prompt) {\"answer\":\"deny\"}"
        }
        wait("the panel to go") { !self.app.buttons["Deny"].exists }
        XCTAssertEqual(app.state, .runningBackground, "answering brought the app to the front")
    }

    /// The panel goes with the prompt, however the prompt ends, and with the reflector.
    @MainActor func testTakesThePanelAwayWhenNothingWaits() {
        app.launchArguments += ["-showsPromptPanel", "<true/>"]
        app.launch()
        XCTAssertTrue(app.buttons["Allow"].waitForExistence(timeout: 10), "no panel with the prompt")

        reflector.change(["type": "prompt_closed", "id": "p1", "outcome": "unanswered"])
        wait("the panel to go") { !self.app.buttons["Allow"].exists }

        reflector.openPrompt(identity: "dev-box", repository: "git@example.com:team/service")
        XCTAssertTrue(app.staticTexts["dev-box wants to fetch"].waitForExistence(timeout: 10))
        reflector.stop()
        wait("the panel to go") { !self.app.buttons["Allow"].exists }
        XCTAssertEqual(reflector.requests.filter { $0.contains("answer") }, [])
    }

    /// Each prompt has its own buttons, and an answer to one leaves the other waiting.
    @MainActor func testAnswersEachOfTwoPromptsInThePanel() {
        app.launchArguments += ["-showsPromptPanel", "<true/>"]
        app.launch()
        XCTAssertTrue(app.buttons["Allow"].waitForExistence(timeout: 10), "no panel with the prompt")
        let second = reflector.openPrompt(identity: "dev-box", repository: "git@example.com:team/service")
        wait("the second prompt to show") { self.app.buttons.matching(identifier: "Deny").count == 2 }

        // The one that came first is the first.
        app.buttons.matching(identifier: "Deny").element(boundBy: 0).click()
        wait("the reflector to be told") { self.reflector.requests.last == #"POST /prompts/p1 {"answer":"deny"}"# }
        wait("the first prompt to go") { self.app.buttons.matching(identifier: "Deny").count == 1 }
        XCTAssertTrue(app.staticTexts["dev-box wants to fetch"].exists)
        XCTAssertFalse(app.staticTexts["ci-runner wants to fetch"].exists)

        app.buttons["Allow"].click()
        wait("the reflector to be told") {
            self.reflector.requests.last == "POST /prompts/\(second) {\"answer\":\"allow\"}"
        }
        wait("the panel to go") { !self.app.buttons["Allow"].exists }
    }

    /// The panel is turned on in Settings, and put where the user wants it there.
    @MainActor func testTurnsThePanelOnAndPutsItSomewhereInSettings() {
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        wait("the app to say it has the prompt") { self.reflector.requests == ["POST /prompts/p1/seen"] }
        XCTAssertFalse(app.buttons["Allow"].exists, "a panel that nobody asked for")

        openSettings("Prompts")
        XCTAssertTrue(app.staticTexts["Show prompts in a panel"].waitForExistence(timeout: 5))
        let shows = app.checkBoxes["Show prompts in a panel"]
        shows.click()
        let allow = app.buttons["Allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 5), "no panel with the prompt")
        let screen = NSScreen.main?.frame.size ?? .zero
        XCTAssertGreaterThan(allow.frame.midX, screen.width / 2)
        XCTAssertLessThan(allow.frame.midY, screen.height / 2)

        // Somewhere else: at the bottom.
        let place = app.popUpButtons.matching(NSPredicate(format: "value == %@", "At the top right")).firstMatch
        place.click()
        app.menuItems["At the bottom right"].click()
        wait("the panel to move") { allow.frame.midY > screen.height / 2 }
        XCTAssertGreaterThan(allow.frame.midX, screen.width / 2)

        shows.click()
        wait("the panel to go") { !allow.exists }
    }

    // MARK: - Notifications that macOS has turned off

    /// What macOS allows the app is the user's to say, in System Settings. The test says it
    /// as they would, there, and puts it back.
    @MainActor func testSaysWhenMacOSWontShowNotifications() throws {
        try haveMacOS(allowNotifications: false)
        launchWantingNotifications()
        openSettings("Prompts")
        XCTAssertTrue(app.staticTexts["Notify of prompts"].waitForExistence(timeout: 5))
        let notifies = app.checkBoxes["Notify of prompts"]
        let warning = app.staticTexts["macOS has notifications turned off for Git Reflector"]
        XCTAssertTrue(warning.waitForExistence(timeout: 5))

        // Settings say so, and the pane where a prompt waits says so too.
        XCTAssertEqual(app.buttons.matching(identifier: "Open Notification Settings…").count, 1)
        app.typeKey("w", modifierFlags: .command)
        open("Prompts")
        XCTAssertTrue(app.staticTexts["ci-runner wants to fetch"].waitForExistence(timeout: 10))
        let said = NSPredicate(format: "value BEGINSWITH %@", "macOS has notifications turned off for Git Reflector")
        XCTAssertTrue(app.staticTexts.matching(said).firstMatch.waitForExistence(timeout: 5))
        // The prompt is still the app's to answer: the reflector was told it has been seen.
        wait("the app to say it has the prompt") { self.reflector.requests == ["POST /prompts/p1/seen"] }
        // And nothing of it is among the notifications.
        XCTAssertFalse(notification(saying: "ci-runner wants to fetch").exists)

        // With notifications not wanted in the app there is nothing to warn of.
        openSettings("Prompts")
        notifies.click()
        wait("the warning to go") { !warning.exists }
        notifies.click()
        XCTAssertTrue(warning.waitForExistence(timeout: 5))

        // The button leads to where the user turns them on, and the app sees it when they
        // have: coming back to it is enough.
        app.buttons.matching(identifier: "Open Notification Settings…").firstMatch.click()
        let systemSettings = XCUIApplication(bundleIdentifier: Self.systemSettings)
        let allow = systemSettings.switches["allow-notifications"]
        XCTAssertTrue(allow.waitForExistence(timeout: 20), "System Settings isn't on the app's notifications")
        allow.click()
        wait("macOS to allow them") { "\(allow.value ?? "")" == "1" }
        Self.notificationsAllowed = true
        systemSettings.terminate()
        app.activate()
        wait("the warning to go") { !warning.exists }
    }

    // MARK: - Live Activities

    /// The user is in another app when a request comes. macOS shows it by the menu bar, the
    /// answer is given there, and the user stays where they were.
    @MainActor func testAllowsInALiveActivityWithoutComingToTheApp() throws {
        try launchShowingLiveActivities(with: MockReflector.state())
        XCTAssertFalse(liveActivity.exists)
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        finder.activate()
        wait("the app to be behind") { self.app.state == .runningBackground }

        let prompt = reflector.openPrompt(
            identity: "dev-box", repository: "git@example.com:team/service", service: "git-receive-pack")
        XCTAssertTrue(liveActivity.waitForExistence(timeout: 10), "no Live Activity by the menu bar")
        clickLiveActivity()
        let agent = XCUIApplication(bundleIdentifier: Self.menuBarAgent)
        XCTAssertTrue(agent.staticTexts["dev-box wants to push"].waitForExistence(timeout: 5))
        XCTAssertTrue(agent.staticTexts["git@example.com:team/service"].exists)
        XCTAssertTrue(agent.staticTexts["Refused in"].exists)
        XCTAssertTrue(agent.staticTexts.matching(NSPredicate(format: "value BEGINSWITH 'From '")).firstMatch.exists)
        XCTAssertTrue(agent.buttons["Deny"].exists)
        agent.buttons["Allow"].firstMatch.click()

        wait("the reflector to be told") {
            self.reflector.requests.last == "POST /prompts/\(prompt) {\"answer\":\"allow\"}"
        }
        wait("the Live Activity to go") { !self.liveActivity.exists }
        wait("the user to be back where they were") { finder.state == .runningForeground }
        XCTAssertEqual(app.state, .runningBackground, "answering left the app in front")
    }

    @MainActor func testDeniesInALiveActivity() throws {
        try launchShowingLiveActivities()
        XCTAssertTrue(liveActivity.waitForExistence(timeout: 10), "no Live Activity by the menu bar")
        clickLiveActivity()
        let deny = XCUIApplication(bundleIdentifier: Self.menuBarAgent).buttons["Deny"].firstMatch
        XCTAssertTrue(deny.waitForExistence(timeout: 5))
        deny.click()

        wait("the reflector to be told") { self.reflector.requests.last == "POST /prompts/p1 {\"answer\":\"deny\"}" }
        wait("the Live Activity to go") { !self.liveActivity.exists }
    }

    /// The Live Activity goes with the prompt, however the prompt ends, and with the app.
    @MainActor func testTakesTheLiveActivityAwayWhenNothingWaits() throws {
        try launchShowingLiveActivities()
        XCTAssertTrue(liveActivity.waitForExistence(timeout: 10), "no Live Activity by the menu bar")
        reflector.change(["type": "prompt_closed", "id": "p1", "outcome": "unanswered"])
        wait("the Live Activity to go") { !self.liveActivity.exists }

        reflector.openPrompt(
            identity: "dev-box", repository: "git@example.com:team/service", service: "git-upload-pack")
        XCTAssertTrue(liveActivity.waitForExistence(timeout: 10), "no Live Activity for the next prompt")
        app.activate()
        app.typeKey("q", modifierFlags: .command)
        wait("the app to quit") { self.app.state == .notRunning }
        wait("the Live Activity to go with the app") { !self.liveActivity.exists }
    }

    /// Nothing else on the Mac can answer by opening a link of its own making.
    @MainActor func testTakesNoAnswerFromALinkThatIsntItsOwn() async throws {
        try launchShowingLiveActivities()
        XCTAssertTrue(liveActivity.waitForExistence(timeout: 10), "no Live Activity by the menu bar")
        let link = URL(
            string: "git-reflector-swift-ui://answer?prompt=main/\(reflector.run)/p1&answer=allow&token=guessed")!
        try await NSWorkspace.shared.open(link, configuration: NSWorkspace.OpenConfiguration())
        // Long enough for the link to get to the app, and for an answer to get to the reflector.
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(reflector.requests.filter { $0.contains("answer") }, [])
        XCTAssertTrue(liveActivity.exists)
    }

    /// An unknown key and a refusal, as macOS draws them: what each card says, and what its
    /// buttons do.
    @MainActor func testShowsAnUnknownKeyAndARefusalAsLiveActivities() throws {
        try XCTSkipUnless(Self.hasLiveActivities, "macOS has Live Activities of apps from 27.3")
        reflector.restart(with: MockReflector.state())
        app.launchArguments += [
            "-showsUnknownKeysAsLiveActivities", "<true/>", "-showsRefusalsAsLiveActivities", "<true/>",
        ]
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        let agent = XCUIApplication(bundleIdentifier: Self.menuBarAgent)
        let now = Int(Date.now.timeIntervalSince1970)

        reflector.change([
            "type": "unknown_key_seen", "id": "k9",
            "unknown_key": [
                "key": "ssh-ed25519 AAAAC3Nz another@laptop", "fingerprint": "SHA256:another", "attempts": 1,
                "first_seen": now, "last_seen": now, "last_peer": "192.0.2.201:41000", "last_user": "git",
            ] as [String: Any],
        ])
        XCTAssertTrue(liveActivity.waitForExistence(timeout: 10), "no Live Activity for the key")
        clickLiveActivity()
        XCTAssertTrue(agent.staticTexts["SHA256:another"].waitForExistence(timeout: 5))
        agent.buttons["Dismiss"].firstMatch.click()
        wait("the Live Activity to go") { !self.liveActivity.exists }

        reflector.change([
            "type": "access_refusal_seen", "id": "r9",
            "access_refusal": MockReflector.accessRefusal(
                identity: "dev-box", repository: "git@github.com:myorg/frontend", reason: "not_allowed", write: true,
                firstSeen: now, lastSeen: now),
        ])
        XCTAssertTrue(liveActivity.waitForExistence(timeout: 10), "no Live Activity for the refusal")
        clickLiveActivity()
        XCTAssertTrue(agent.staticTexts["git@github.com:myorg/frontend"].waitForExistence(timeout: 5))
        agent.buttons["Show"].firstMatch.click()
        // Shown means in the app, in its pane, and no longer by the menu bar.
        wait("the app to come to the front") { self.app.state == .runningForeground }
        XCTAssertTrue(app.staticTexts["Push refused: its rule allows fetching only"].waitForExistence(timeout: 5))
        wait("the Live Activity to go") { !self.liveActivity.exists }
    }

    @MainActor func testShowsNoLiveActivityUnlessWanted() {
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        sleep(3)
        XCTAssertFalse(liveActivity.exists)
    }

    /// Switched on in Settings, the prompt that waits shows; switched off, it goes.
    @MainActor func testTurnsLiveActivitiesOnAndOffInSettings() throws {
        try XCTSkipUnless(Self.hasLiveActivities, "macOS has Live Activities of apps from 27.3")
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        openSettings("Prompts")
        let toggle = app.checkBoxes["Show prompts as Live Activities"]
        XCTAssertTrue(app.staticTexts["Show prompts as Live Activities"].waitForExistence(timeout: 5))
        XCTAssertFalse(liveActivity.exists)
        toggle.click()
        XCTAssertTrue(liveActivity.waitForExistence(timeout: 10), "no Live Activity for the prompt that waited")

        toggle.click()
        wait("the Live Activity to go") { !self.liveActivity.exists }
    }

    // MARK: - Starting at login

    /// The real thing: macOS takes the app as a login item, remembers it past the app's quitting,
    /// and gives it up again.
    @MainActor func testStartsAtLoginWhenToldTo() throws {
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        openSettings("General")
        XCTAssertTrue(app.staticTexts["Start at login"].waitForExistence(timeout: 5))
        let toggle = app.checkBoxes["Start at login"]
        func isOn() -> Bool { "\(toggle.value ?? "")" == "1" }
        // What the user has set for the app they have installed is theirs.
        try XCTSkipIf(isOn(), "The app starts at login on this Mac already")
        // Whatever happens below, the Mac isn't left starting a test's build at login.
        addTeardownBlock { @MainActor in
            if self.app.state == .notRunning { self.app.launch() }
            self.app.activate()
            self.openSettings("General")
            if toggle.waitForExistence(timeout: 5), isOn() { toggle.click() }
        }

        toggle.click()
        wait("macOS to take the app as a login item") { isOn() }
        XCTAssertFalse(app.staticTexts["Starting at login couldn't be switched"].exists)

        // It is macOS that keeps it, so it is there for an app started anew.
        app.typeKey("q", modifierFlags: .command)
        wait("the app to quit") { self.app.state == .notRunning }
        app.launch()
        openSettings("General")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertTrue(isOn(), "macOS forgot the login item")

        toggle.click()
        wait("macOS to give the login item up") { !isOn() }
    }

    /// The app as macOS starts it at login, with the event that says so: it is in the menu bar and
    /// connected, and puts no window before a user who asked for none.
    @MainActor func testOpensNoWindowWhenMacOSStartsItAtLogin() async throws {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(
            NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsLogInItem)), forKeyword: AEKeyword(keyAEPropData))
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.appleEvent = event
        configuration.arguments = app.launchArguments
        configuration.environment = app.launchEnvironment
        configuration.activates = false
        // Opened from here the app gets this process's environment, and with XCTest's own in it it
        // would take itself for the host of the unit tests, which stays off the reflector.
        let mark = "XCTestConfigurationFilePath"
        let marked = ProcessInfo.processInfo.environment[mark]
        unsetenv(mark)
        defer { if let marked { setenv(mark, marked, 1) } }
        // The build under test, which is beside what runs the tests, and no other there may be.
        var products = Bundle.main.bundleURL
        products.deleteLastPathComponent()
        let build = products.appending(path: "Git Reflector.app")
        let started = try await NSWorkspace.shared.openApplication(at: build, configuration: configuration)
        // XCTest waits forever to end an app it didn't start, so that isn't left to tearDown.
        let process = started.processIdentifier
        defer {
            kill(process, SIGKILL)
            wait("the app to end") { kill(process, 0) != 0 }
            app = nil
        }
        XCTAssertEqual(started.bundleURL?.standardizedFileURL, build.standardizedFileURL)

        wait("the app to connect") { self.reflector.requests.contains("POST /prompts/p1/seen") }
        // Long enough for a window that would come after all.
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(app.windows.count, 0, "a window was opened at login")
        XCTAssertEqual(started.activationPolicy, .accessory, "the app is in the Dock with no window")

        // Opened by the user from then on, it has its window.
        try await NSWorkspace.shared.openApplication(at: build, configuration: NSWorkspace.OpenConfiguration())
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        wait("the app to be in the Dock") { started.activationPolicy == .regular }
    }

    // MARK: - Settings

    @MainActor func testMovesToTheReflectorAtAnotherSocket() throws {
        let other = MockReflector(
            socketPath: "/tmp/gr-ui-\(UUID().uuidString.prefix(8)).sock", state: MockReflector.state())
        try other.start()
        defer { other.stop() }
        other.startTransfer(identity: "dev-box", repository: "git@example.com:other/reflector")

        app.launch()
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/backend"].waitForExistence(timeout: 10))
        wait("the app to follow the first reflector") { self.reflector.followerCount == 1 }
        XCTAssertEqual(other.followerCount, 0)

        openSettings("Reflectors")
        let field = app.textFields["Control socket"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, reflector.socketPath)
        // The path is the one in use, so there is nothing to connect to yet.
        XCTAssertFalse(app.buttons["Connect"].isEnabled)

        // Return in the field takes the new path.
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(other.socketPath + "\n")
        XCTAssertTrue(app.staticTexts["git@example.com:other/reflector"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["git@github.com:myorg/backend"].exists)
        wait("the app to leave the first reflector for the other") {
            self.reflector.followerCount == 0 && other.followerCount == 1
        }
        XCTAssertFalse(app.buttons["Connect"].isEnabled)

        // And so does the button, here on the way back.
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(reflector.socketPath)
        XCTAssertTrue(app.buttons["Connect"].isEnabled)
        app.buttons["Connect"].click()
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/backend"].waitForExistence(timeout: 10))
        wait("the app to come back to the first reflector") {
            self.reflector.followerCount == 1 && other.followerCount == 0
        }
    }

    /// "Use Default" goes to the socket in the home folder. The app is given a home of the
    /// test's making here, so that it is the test's reflector it finds there and not the user's.
    @MainActor func testGoesBackToTheDefaultSocket() throws {
        let home = URL(fileURLWithPath: "/tmp/gr-ui-\(UUID().uuidString.prefix(8))-home")
        try FileManager.default.createDirectory(
            at: home.appending(path: ".git-reflector"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let atHome = MockReflector(
            socketPath: home.appending(path: ".git-reflector/control.sock").path, state: MockReflector.state())
        try atHome.start()
        defer { atHome.stop() }
        atHome.startTransfer(identity: "dev-box", repository: "git@example.com:at/home")
        app.launchEnvironment["CFFIXED_USER_HOME"] = home.path

        app.launch()
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/backend"].waitForExistence(timeout: 10))
        openSettings("Reflectors")
        let field = app.textFields["Control socket"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        app.buttons["Use Default"].click()

        XCTAssertEqual(field.value as? String, atHome.socketPath)
        XCTAssertTrue(app.staticTexts["git@example.com:at/home"].waitForExistence(timeout: 10))
        wait("the app to move to the reflector at the default socket") {
            self.reflector.followerCount == 0 && atHome.followerCount == 1
        }
    }

    @MainActor func testKeepsTheSocketItWasGiven() throws {
        let other = MockReflector(
            socketPath: "/tmp/gr-ui-\(UUID().uuidString.prefix(8)).sock", state: MockReflector.state())
        try other.start()
        defer { other.stop() }
        other.startTransfer(identity: "dev-box", repository: "git@example.com:other/reflector")

        // Named on the command line, a reflector is for that run alone. Here it is set up, the way
        // the version that knew of one reflector kept it.
        app.launchArguments.removeFirst(2)
        XCTAssertFalse(app.launchArguments.contains("-socketPath"))
        TestSettings.set(["socketPath": reflector.socketPath])

        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        openSettings("Reflectors")
        let field = app.textFields["Control socket"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(other.socketPath + "\n")
        XCTAssertTrue(app.staticTexts["git@example.com:other/reflector"].waitForExistence(timeout: 10))

        // Started again, the app goes to the one it was last given.
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["git@example.com:other/reflector"].waitForExistence(timeout: 10))
        wait("the app to follow the reflector it was given") { other.followerCount == 1 }
        XCTAssertEqual(reflector.followerCount, 0)
    }

    /// Two reflectors at once, the second behind an ssh server: both followed, the prompts of
    /// both to answer, and each answer to the one that asked. The server is one of the test's own
    /// on this Mac, and the user's ssh setup has no part in it.
    @MainActor func testManagesTwoReflectorsAtOnceOneOverSSH() throws {
        let server = try MockSSHServer()
        try server.start()
        defer { server.stop() }
        let socket = server.runtime.appending(path: "git-reflector/control.sock")
        try FileManager.default.createDirectory(
            at: socket.deletingLastPathComponent(), withIntermediateDirectories: true)
        let other = MockReflector(socketPath: socket.path, state: MockReflector.state())
        try other.start()
        defer { other.stop() }
        other.startTransfer(identity: "dev-box", repository: "git@example.com:other/reflector")
        // At first ssh doesn't know the server.
        try server.trust(hostKey: nil)

        app.launchEnvironment["GIT_REFLECTOR_SSH_CONFIG"] = server.configFile.path
        app.launchArguments += ["-showsPromptPanel", "<true/>"]
        app.launch()
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/backend"].waitForExistence(timeout: 10))
        // With one there is nothing to pick from.
        let box = app.outlines.descendants(matching: .any)["sidebar-reflectors"]
        XCTAssertFalse(box.exists)

        openSettings("Reflectors")
        let add = app.buttons["Add Reflector…"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.click()
        // There is no saying where to yet.
        XCTAssertFalse(app.buttons["Connect"].isEnabled)
        let destination = app.textFields["SSH destination"]
        destination.click()
        destination.typeText(MockSSHServer.host)
        app.buttons["Connect"].click()
        app.typeKey("w", modifierFlags: .command)

        // The window goes on showing the first, and the second is there to pick.
        let second = app.outlines.buttons.matching(NSPredicate(format: "label CONTAINS %@", "mock-host")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/backend"].exists)
        XCTAssertTrue(app.outlines.staticTexts["Service"].exists)
        XCTAssertTrue(box.exists)
        // All of its row is there to click, down to the edge.
        XCTAssertGreaterThanOrEqual(second.frame.height, 28)
        second.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0))
            .withOffset(CGVector(dx: 0, dy: second.frame.height - 2)).click()
        let refusal = app.staticTexts.matching(
            NSPredicate(format: "value BEGINSWITH %@", "ssh doesn't know mock-host yet.")
        ).firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["git@github.com:myorg/backend"].exists)

        try server.trust(hostKey: "host")
        XCTAssertTrue(app.staticTexts["Connected to mock-host"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["git@example.com:other/reflector"].waitForExistence(timeout: 5))
        XCTAssertEqual(server.connectionCount, 1)
        XCTAssertEqual(reflector.followerCount, 1)
        XCTAssertEqual(other.followerCount, 1)
        // The service is this Mac's, and not to be taken for that of the one shown.
        XCTAssertFalse(app.outlines.staticTexts["Service"].exists)
        XCTAssertTrue(app.outlines.staticTexts["Upstreams"].exists)

        // A prompt of each. The panel has both, whichever the window shows, and says whose they are.
        let theirs = other.openPrompt(identity: "ci-runner", repository: "git@example.com:other/asks")
        let panel = app.windows["prompts-panel"].exists ? app.windows["prompts-panel"] : app.dialogs["prompts-panel"]
        XCTAssertTrue(panel.staticTexts["git@example.com:other/asks"].waitForExistence(timeout: 5))
        XCTAssertTrue(panel.staticTexts["mock-host"].exists)
        let first = panel.staticTexts["git@example.com:other/asks"].frame.midY
        let allow = panel.buttons.matching(identifier: "Allow").allElementsBoundByIndex
            .min { abs($0.frame.midY - first) < abs($1.frame.midY - first) }
        try XCTUnwrap(allow).click()
        wait("the answer to reach the one that asked") {
            other.requests.contains(#"POST /prompts/\#(theirs) {"answer":"allow"}"#)
        }
        XCTAssertFalse(reflector.requests.contains { $0.contains("answer") })

        // Settings has the sidebar show them another way.
        openSettings("Reflectors")
        XCTAssertTrue(app.buttons["Remove…"].waitForExistence(timeout: 5))
        let kind = app.popUpButtons["In the sidebar"]
        XCTAssertFalse(app.outlines.buttons["reflector-switcher"].exists)
        kind.click()
        app.menuItems["A switcher"].click()
        XCTAssertTrue(app.outlines.buttons["reflector-switcher"].waitForExistence(timeout: 5))
        kind.click()
        app.menuItems["A list"].click()
        XCTAssertTrue(second.waitForExistence(timeout: 5))

        // One that is removed is left at once, and the other stays as it was.
        app.buttons["Remove…"].click()
        let confirm = app.sheets.buttons["Remove"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        wait("ssh to log out") { server.connectionCount == 0 }
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/backend"].waitForExistence(timeout: 5))
        XCTAssertEqual(reflector.followerCount, 1)
        XCTAssertFalse(box.exists)
        XCTAssertTrue(app.outlines.staticTexts["Service"].exists)
    }

    /// Reflectors by these names after the first, "This Mac", all of them connected.
    @MainActor private func launch(alongside names: [String]) throws -> [MockReflector] {
        var entries = ["{id=main;name=\"This Mac\";socketPath=\"\(reflector.socketPath)\";}"]
        var others: [MockReflector] = []
        for (index, name) in names.enumerated() {
            let other = MockReflector(
                socketPath: "/tmp/gr-ui-\(UUID().uuidString.prefix(8)).sock", state: MockReflector.state())
            try other.start()
            addTeardownBlock { other.stop() }
            other.startTransfer(identity: "dev-box", repository: "git@github.com:myorg/service-\(index + 1)")
            others.append(other)
            entries.append("{id=r\(index + 1);name=\"\(name)\";socketPath=\"\(other.socketPath)\";}")
        }
        // In place of the one socket.
        app.launchArguments.removeFirst(2)
        app.launchArguments += ["-reflectors", "(\(entries.joined(separator: ",")))", "-selectedReflector", "main"]
        app.launch()
        wait("all to be connected", timeout: 15) { others.allSatisfy { $0.followerCount == 1 } }
        return others
    }

    /// Fifteen take no more room than a few, and each is still a click or a few letters away.
    @MainActor func testFindsItsWayAmongFifteenReflectors() throws {
        let others = try launch(alongside: (2...15).map { "Server \($0)" })
        let switcher = app.outlines.buttons["reflector-switcher"]
        XCTAssertTrue(switcher.waitForExistence(timeout: 10))
        XCTAssertTrue(app.outlines.staticTexts["Upstreams"].isHittable)
        others[13].openPrompt(identity: "ci-runner", repository: "git@example.com:fifteenth/asks")
        wait("word of the prompt elsewhere") { switcher.label.hasSuffix("Prompts at 1 other") }

        switcher.click()
        let search = app.popovers.textFields["Find a reflector"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.typeText("15\r")
        XCTAssertTrue(app.staticTexts["Connected to Server 15"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/service-14"].exists)
        XCTAssertFalse(search.exists)

        // The Service pane is this Mac's, and gives way to a reflector that is picked.
        open("Service")
        wait("the Service pane") { !self.app.staticTexts["git@github.com:myorg/service-14"].exists }
        switcher.click()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.typeText("Server 14\r")
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/service-13"].waitForExistence(timeout: 5))

        // What the menu bar opens ends above the bottom of the screen.
        openMenu()
        XCTAssertTrue(app.staticTexts["15 of 15 reflectors connected"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Quit"].isHittable)
        // With all it has to say it is taller than the screen, and scrolls.
        for (index, other) in others.prefix(6).enumerated() {
            other.openPrompt(identity: "ci-runner", repository: "git@example.com:asks/\(index)")
        }
        XCTAssertTrue(app.staticTexts["and 4 more, in the app"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Quit"].isHittable)
        app.typeKey(.escape, modifierFlags: [])

        openSettings("Reflectors")
        let connect = app.buttons["Connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Remove…"].isHittable)
    }

    // MARK: - Whether the reflector is there

    @MainActor func testSaysWhenThereIsNoReflectorAndFindsOneThatComes() throws {
        reflector.stop()
        app.launch()
        XCTAssertTrue(app.staticTexts["No reflector"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Nothing is listening on \(reflector.socketPath)."].exists)
        XCTAssertTrue(app.buttons["Try Again"].exists)

        // The app keeps trying by itself, so there is no saying whether the button is still
        // there to press by now.
        try reflector.start()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/backend"].waitForExistence(timeout: 5))
    }

    @MainActor func testTriesAgainWhenAsked() throws {
        reflector.stop()
        app.launch()
        XCTAssertTrue(app.staticTexts["No reflector"].waitForExistence(timeout: 10))
        // Left alone for a while the app tries less and less often, up to every five seconds.
        sleep(8)
        XCTAssertTrue(app.buttons["Try Again"].exists)

        try reflector.start()
        app.buttons["Try Again"].click()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 3))
    }

    /// With socket activation the socket is there before the reflector: the app waits for the
    /// reflector to come up, and doesn't say that there is none.
    @MainActor func testWaitsForAReflectorThatIsStarting() {
        reflector.beginStarting()
        app.launch()
        XCTAssertTrue(app.staticTexts["Connecting…"].waitForExistence(timeout: 10))
        sleep(3)
        XCTAssertFalse(app.staticTexts["No reflector"].exists)
        XCTAssertTrue(app.staticTexts["Connecting…"].exists)

        reflector.finishStarting()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/backend"].exists)
    }

    @MainActor func testComesBackToAReflectorThatRestarted() {
        app.launch()
        XCTAssertTrue(app.staticTexts["git@github.com:myorg/backend"].waitForExistence(timeout: 10))

        reflector.restart(with: MockReflector.state())
        XCTAssertTrue(app.staticTexts["Nothing in progress"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 5))
    }

    /// The Metrics pane has what the reflector counted, and keeps up with it.
    @MainActor func testShowsWhatTheReflectorCounted() {
        app.launch()
        open("Metrics")
        XCTAssertTrue(app.staticTexts["Open connections"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Requests by identity"].exists)
        XCTAssertTrue(app.staticTexts["alice"].exists)
        XCTAssertTrue(app.staticTexts["Allowed"].exists)

        // Every metric as the reflector gives it, with a search through them, and back.
        XCTAssertFalse(app.searchFields.firstMatch.exists)
        // The switch between the two stays where it is when the search field comes.
        let place = app.radioButtons["All Metrics"].frame
        app.radioButtons["All Metrics"].click()
        let series = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "git_reflector_connections_total{result=\"accepted\"}"))
            .firstMatch
        XCTAssertTrue(series.waitForExistence(timeout: 5), "no series written as a query for it is")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.exists)
        // But for the little by which the chosen one of the two is wider.
        XCTAssertEqual(app.radioButtons["All Metrics"].frame.minX, place.minX, accuracy: 4)
        search.click()
        search.typeText("logins unknown")
        wait("the search to leave what it didn't find") { !series.exists }
        search.typeKey("a", modifierFlags: .command)
        search.typeKey(.delete, modifierFlags: [])
        XCTAssertFalse(app.staticTexts["Open connections"].exists)
        app.radioButtons["Overview"].click()
        XCTAssertTrue(app.staticTexts["Open connections"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.searchFields.firstMatch.exists)

        reflector.metrics = "git_reflector_connections_open 77\n"
        XCTAssertTrue(app.staticTexts["77"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["alice"].exists)

        // A reflector that counts nothing gives an empty page.
        reflector.metrics = ""
        XCTAssertTrue(app.staticTexts["Nothing counted"].waitForExistence(timeout: 15))
    }

    // MARK: -

    @MainActor private func open(_ pane: String) {
        let item = app.outlines.staticTexts[pane]
        XCTAssertTrue(item.waitForExistence(timeout: 10), "no \(pane) in the sidebar")
        item.click()
    }

    /// The path of the configuration file, as the bar under a pane shows it.
    @MainActor private var configurationFile: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "value == %@", "/Users/me/.git-reflector/config.toml")).firstMatch
    }

    /// Presses "Open in Editor" under a pane of the configuration.
    @MainActor private func openConfigurationFile() {
        open("Identities")
        XCTAssertTrue(app.buttons["Open in Editor"].waitForExistence(timeout: 10))
        XCTAssertTrue(configurationFile.exists)
        app.buttons["Open in Editor"].click()
    }

    /// The apps the app would have opened the file in so far, had it been let: a line for
    /// each, as the app writes them.
    private var opened: [String] {
        ((try? String(contentsOf: editorLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    /// Starts the app as a user has it who wants to be notified of prompts.
    @MainActor private func launchWantingNotifications() {
        // Of prompts, and of nothing else: the tests are about those.
        let place = app.launchArguments.firstIndex(of: "-notifiesOfPrompts")
        XCTAssertNotNil(place)
        if let place { app.launchArguments[place + 1] = "<true/>" }
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
    }

    /// What draws Live Activities by the menu bar.
    private static let menuBarAgent = "com.apple.MenuBarAgent"
    private static var hasLiveActivities: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0))
    }

    /// Clicks the middle of it. Left to find a place to click by itself, XCTest may ask the process
    /// of macOS that draws Live Activities, WidgetRenderer_Activities. That one never answers, XCTest
    /// waits for a minute, and what shows a key or a refusal is gone by then.
    @MainActor private func clickLiveActivity() {
        liveActivity.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }

    /// The app's Live Activity as it sits in the menu bar.
    @MainActor private var liveActivity: XCUIElement {
        XCUIApplication(bundleIdentifier: Self.menuBarAgent).menuBarItems
            .matching(NSPredicate(format: "identifier BEGINSWITH 'live-activity-pill' AND label == 'Git Reflector'"))
            .firstMatch
    }

    @MainActor private func launchShowingLiveActivities(with state: [String: Any]? = nil) throws {
        try XCTSkipUnless(Self.hasLiveActivities, "macOS has Live Activities of apps from 27.3")
        if let state { reflector.restart(with: state) }
        app.launchArguments += ["-showsLiveActivity", "<true/>"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
    }

    private static let systemSettings = "com.apple.systempreferences"
    private static let notificationCenter = "com.apple.notificationcenterui"
    /// What macOS allows the app, once a test has seen to it, so that the next needn't look.
    nonisolated(unsafe) private static var notificationsAllowed: Bool?

    /// Has macOS allow the app's notifications, or not, the way a user does: with the switch
    /// in System Settings. Nothing else does it, and no machine starts out with them allowed.
    @MainActor private func haveMacOS(allowNotifications allowed: Bool) throws {
        if allowed { try haveNotificationCenterRun() }
        guard Self.notificationsAllowed != allowed else { return }
        let systemSettings = XCUIApplication(bundleIdentifier: Self.systemSettings)
        defer { systemSettings.terminate() }
        let page = URL(
            string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Self.appIdentifier)")!
        let allow = systemSettings.switches["allow-notifications"]
        NSWorkspace.shared.open(page)
        if !allow.waitForExistence(timeout: 20) {
            // macOS lists the app once it has asked to notify, which it does when it starts.
            systemSettings.terminate()
            launchWantingNotifications()
            app.terminate()
            NSWorkspace.shared.open(page)
            try XCTSkipUnless(
                allow.waitForExistence(timeout: 20), "System Settings has no switch for the app's notifications")
        }
        if ("\(allow.value ?? "")" == "1") != allowed { allow.click() }
        wait("macOS to take the switch") { ("\(allow.value ?? "")" == "1") == allowed }
        Self.notificationsAllowed = allowed
    }

    /// Notification Center is what puts a notification on the screen. A machine that is set
    /// up to run without it, as the ones CI is given are, shows none, also once it is started
    /// there: such a machine has nothing to test.
    @MainActor private func haveNotificationCenterRun() throws {
        let center = XCUIApplication(bundleIdentifier: Self.notificationCenter)
        try XCTSkipIf(center.state == .notRunning, "Notification Center isn't running on this machine")
    }

    /// A notification on the screen with this in its title.
    @MainActor private func notification(saying title: String) -> XCUIElement {
        XCUIApplication(bundleIdentifier: Self.notificationCenter)
            .groups.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    /// What Notification Center has on the screen, in a line, for when a notification that
    /// ought to be there isn't: on a machine nobody can look at, it is all there is to go by.
    @MainActor private var whatMacOSShows: String {
        let center = XCUIApplication(bundleIdentifier: Self.notificationCenter)
        let groups = center.groups.allElementsBoundByIndex.prefix(8).map { "\"\($0.label)\"" }
        return "Notification Center is \(center.state == .notRunning ? "not running" : "running") with "
            + "\(center.windows.count) windows and \(center.groups.count) groups: \(groups.joined(separator: ", "))"
    }

    /// Picks one of the two actions of a notification, which macOS keeps in a menu that
    /// shows with the pointer over the notification. The menu's items aren't there for a
    /// test to find, so they are picked with the keys: Allow is the first, Deny the second.
    @MainActor private func choose(_ action: String, in note: XCUIElement) {
        point(at: note)
        let options = note.menuButtons["Options"]
        XCTAssertTrue(options.waitForExistence(timeout: 5), "the notification has no menu of actions")
        options.click()
        let center = XCUIApplication(bundleIdentifier: Self.notificationCenter)
        for _ in 0...(action == "Deny" ? 1 : 0) { center.typeKey(.downArrow, modifierFlags: []) }
        center.typeKey(.return, modifierFlags: [])
    }

    /// Puts the pointer over a notification, from somewhere else: where it already is over
    /// it, nothing moves, and the notification doesn't show what it shows under a pointer.
    /// A notification is gone in seconds unless the pointer is over it, so there is no time to
    /// ask another app where its things are: the pointer is put in the middle of the screen
    /// as it is, and moved from there.
    @MainActor private func point(at note: XCUIElement) {
        let screen = CGDisplayBounds(CGMainDisplayID())
        CGWarpMouseCursorPosition(CGPoint(x: screen.midX, y: screen.midY))
        note.hover()
    }

    /// Opens the settings on one of their tabs.
    @MainActor private func openSettings(_ tab: String) {
        app.typeKey(",", modifierFlags: .command)
        let button = app.toolbars.buttons[tab]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "the settings have no \(tab) tab")
        button.click()
    }

    /// Opens what the app's item in the menu bar opens.
    @MainActor private func openMenu() {
        let item = app.statusItems.firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), "no item in the menu bar")
        item.click()
    }

    /// Gives the user back what they had copied before a test copied something.
    @MainActor private func restore(_ text: String?) {
        NSPasteboard.general.clearContents()
        if let text { NSPasteboard.general.setString(text, forType: .string) }
    }

    @MainActor private func wait(_ what: String, timeout: TimeInterval = 5, until holds: @escaping () -> Bool) {
        let deadline = Date.now.addingTimeInterval(timeout)
        while !holds(), Date.now < deadline { usleep(50_000) }
        XCTAssertTrue(holds(), "waited for \(what)")
    }
}
