import Foundation
import Testing

@testable import GitReflector

/// "Open in Editor": the app picks no editor of its own. It is macOS's choice until the user
/// names an app or writes a command in Settings.
@Suite struct OpeningInAnEditor {
    private let file = "/Users/me/.git-reflector/config.toml"

    private func model(_ harness: Harness) -> AppModel {
        AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
    }

    @Test func leavesItToMacOSUntilToldOtherwise() {
        let harness = Harness()
        model(harness).openInEditor(file)
        #expect(harness.opened.value == ["system: /Users/me/.git-reflector/config.toml"])
    }

    @Test func opensInTheAppThatWasChosen() {
        let harness = Harness()
        let model = model(harness)
        model.editorKind = .app
        model.editorApp = "/Applications/Some Editor.app"
        model.openInEditor(file)
        #expect(harness.opened.value == ["app /Applications/Some Editor.app: /Users/me/.git-reflector/config.toml"])
    }

    @Test func runsTheCommandThatWasWritten() {
        let harness = Harness()
        let model = model(harness)
        model.editorKind = .command
        model.editorCommand = "edit --wait {file}"
        model.openInEditor(file)
        #expect(harness.opened.value == ["run: edit --wait '/Users/me/.git-reflector/config.toml'"])
    }

    /// Only the kind in use counts: the app and the command of the other kinds are kept for
    /// when the user goes back to them, and open nothing meanwhile.
    @Test func goesByTheKindThatIsSet() {
        let harness = Harness()
        let model = model(harness)
        model.editorApp = "/Applications/Some Editor.app"
        model.editorCommand = "edit"

        for kind in [EditorKind.system, .app, .command, .system] {
            model.editorKind = kind
            model.openInEditor(file)
        }
        #expect(
            harness.opened.value == [
                "system: \(file)", "app /Applications/Some Editor.app: \(file)", "run: edit '\(file)'",
                "system: \(file)",
            ])
    }

    @Test func leavesItToMacOSWhileNoAppIsChosen() {
        let harness = Harness()
        let model = model(harness)
        model.editorKind = .app
        model.openInEditor(file)
        #expect(harness.opened.value == ["system: \(file)"])
    }

    @Test(arguments: ["", "   ", "\n\t"])
    func leavesItToMacOSWhileNoCommandIsWritten(command: String) {
        let harness = Harness()
        let model = model(harness)
        model.editorKind = .command
        model.editorCommand = command
        model.openInEditor(file)
        #expect(harness.opened.value == ["system: \(file)"])
    }

    @Test func opensTheFileOfAPathThatStartsAtHome() {
        let harness = Harness()
        model(harness).openInEditor("~/.git-reflector/config.toml")
        #expect(harness.opened.value == ["system: \(NSHomeDirectory())/.git-reflector/config.toml"])
    }

    @Test func saysWhatWentWrongAndForgetsItOnceItWorks() {
        let harness = Harness()
        let model = model(harness)
        #expect(model.editorError == nil)

        harness.editorFailure.value = "The command exited with status 127:\nzsh: command not found: edit"
        model.openInEditor(file)
        #expect(model.editorError == "The command exited with status 127:\nzsh: command not found: edit")

        harness.editorFailure.value = nil
        model.openInEditor(file)
        #expect(model.editorError == nil)
    }
}

@Suite struct EditorCommands {
    @Test func putsThePathWhereTheCommandSays() {
        #expect(EditorCommand.line("edit --wait {file}", file: "/tmp/a.toml") == "edit --wait '/tmp/a.toml'")
        #expect(
            EditorCommand.line("open -a Thing {file} --args -n", file: "/tmp/a.toml")
                == "open -a Thing '/tmp/a.toml' --args -n")
    }

    @Test func putsThePathAtTheEndWhenTheCommandDoesntSay() {
        #expect(EditorCommand.line("edit", file: "/tmp/a.toml") == "edit '/tmp/a.toml'")
        #expect(EditorCommand.line("  edit -n \n", file: "/tmp/a.toml") == "edit -n '/tmp/a.toml'")
    }

    @Test func putsThePathEverywhereItIsAskedFor() {
        #expect(EditorCommand.line("cp {file} {file}.bak", file: "/tmp/a.toml") == "cp '/tmp/a.toml' '/tmp/a.toml'.bak")
    }

    @Test func isNoCommandWhenThereIsNothingToRun() {
        #expect(EditorCommand.line("", file: "/tmp/a.toml") == nil)
        #expect(EditorCommand.line("  \n", file: "/tmp/a.toml") == nil)
    }

    @Test func quotesAPathAsOneWord() {
        #expect(
            EditorCommand.line("edit", file: "/Users/me/My Files/it's.toml")
                == #"edit '/Users/me/My Files/it'\''s.toml'"#)
    }
}

/// The launcher itself, where it can be tried without an editor coming up: a command is one
/// that the test writes, and it only writes a file.
@Suite(.serialized) struct RunningAnEditorCommand {
    private func run(_ line: String) async -> String? {
        await withCheckedContinuation { continuation in
            EditorLauncher().run(line) { continuation.resume(returning: $0) }
        }
    }

    private func scratch() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "gr-editor-\(UUID().uuidString)")
    }

    @Test func runsTheLineInAShell() async throws {
        let output = scratch()
        defer { try? FileManager.default.removeItem(at: output) }
        let line = try #require(
            EditorCommand.line("printf '%s' {file} >\(Shell.quote(output.path))", file: "/Users/me/My Files/it's.toml"))

        #expect(await run(line) == nil)
        #expect(try String(contentsOf: output, encoding: .utf8) == "/Users/me/My Files/it's.toml")
    }

    /// A login shell, for the `PATH` the user has in a terminal.
    @Test func runsItInALoginShell() async throws {
        let output = scratch()
        defer { try? FileManager.default.removeItem(at: output) }
        // Both zsh and bash say so in `$-` or `$0`; `shopt` and `[[ -o login ]]` are theirs.
        let line =
            "{ [[ -o login ]] 2>/dev/null || shopt -q login_shell 2>/dev/null; } && printf login >\(Shell.quote(output.path))"

        #expect(await run(line) == nil)
        #expect(try String(contentsOf: output, encoding: .utf8) == "login")
    }

    @Test func saysHowACommandFailed() async {
        let failure = await run("echo 'no such editor here' >&2; exit 3")
        #expect(failure == "The command exited with status 3:\nno such editor here")
    }

    @Test func saysSoWhenTheCommandIsNotThere() async throws {
        let failure = try #require(await run("gr-no-such-editor-\(UUID().uuidString) /tmp/a.toml"))
        #expect(failure.hasPrefix("The command exited with status 127:"))
        #expect(failure.contains("not found"))
    }

    /// One after another, these: the shell is the one the environment names, which this
    /// test changes for as long as it runs.
    @Test func saysSoWhenTheShellItselfIsNotThere() async throws {
        let shell = ProcessInfo.processInfo.environment["SHELL"]
        setenv("SHELL", "/nonexistent/gr-no-such-shell", 1)
        defer { if let shell { setenv("SHELL", shell, 1) } else { unsetenv("SHELL") } }

        let failure = try #require(await run("true"))
        #expect(!failure.isEmpty)
        #expect(!failure.hasPrefix("The command exited"))
    }

    /// With no shell named, as for an app that launchd started, it is zsh, which a Mac has.
    @Test func takesZshWhenNoShellIsNamed() async {
        let shell = ProcessInfo.processInfo.environment["SHELL"]
        unsetenv("SHELL")
        defer { if let shell { setenv("SHELL", shell, 1) } }
        #expect(await run("[ -n \"$ZSH_VERSION\" ]") == nil)
    }

    @Test func saysOnlyTheStatusOfACommandThatSaidNothing() async {
        #expect(await run("exit 7") == "The command exited with status 7.")
    }

    @Test func keepsTheEndOfALongComplaint() {
        let said = String(repeating: "x", count: 1000) + "the end"
        let failure = EditorLauncher.failure(status: 1, said: said)
        #expect(failure.hasSuffix("the end"))
        #expect(failure.count < 700)
    }

    /// A command that leaves something running doesn't hold up the answer.
    @Test func doesntWaitForWhatTheCommandLeavesRunning() async {
        let clock = ContinuousClock()
        let started = clock.now
        #expect(await run("sleep 20 &") == nil)
        #expect(clock.now - started < .seconds(10))
    }

    /// The stand-in that the UI tests ask for writes down the apps it would have opened.
    @Test func theOneThatOnlyTakesNotesOpensNoApp() async throws {
        let log = scratch()
        defer { try? FileManager.default.removeItem(at: log) }
        setenv("GIT_REFLECTOR_EDITOR_LOG", log.path, 1)
        defer { unsetenv("GIT_REFLECTOR_EDITOR_LOG") }

        let launcher = EditorLauncher.ofThisMac
        let file = URL(fileURLWithPath: "/Users/me/.git-reflector/config.toml")
        let first: String? = await withCheckedContinuation { continuation in
            launcher.openWithSystem(file) { continuation.resume(returning: $0) }
        }
        let second: String? = await withCheckedContinuation { continuation in
            launcher.openInApp(file, URL(fileURLWithPath: "/Applications/Some Editor.app")) {
                continuation.resume(returning: $0)
            }
        }
        #expect(first == nil && second == nil)
        #expect(
            try String(contentsOf: log, encoding: .utf8)
                == "system\t/Users/me/.git-reflector/config.toml\napp\t/Users/me/.git-reflector/config.toml\t/Applications/Some Editor.app\n"
        )
    }
}
