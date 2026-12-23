import AppKit
import Foundation

/// What "Open in Editor" opens a file with. The app picks no editor by itself: it is macOS's
/// choice until the user makes their own in Settings.
enum EditorKind: String {
    /// Whatever macOS opens the file in, as a double click in Finder would.
    case system
    /// The app the user chose.
    case app
    /// The command the user wrote.
    case command
}

enum EditorCommand {
    /// Where the file's path goes in a command.
    static let placeholder = "{file}"

    /// The line to hand to a shell for the user's command and a file, or nil for no command.
    /// The path is quoted as one word, wherever `{file}` stands, or at the end with no `{file}`.
    static func line(_ command: String, file: String) -> String? {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return nil }
        let quoted = Shell.quote(file)
        guard command.contains(placeholder) else { return command + " " + quoted }
        return command.replacingOccurrences(of: placeholder, with: quoted)
    }
}

/// The ways out of the app to an editor, as values, so that a test can stand in for them. Each
/// says how it went when it knows: nil for no trouble, or what the trouble was.
struct EditorLauncher {
    typealias Done = @MainActor (String?) -> Void

    var openWithSystem: (_ file: URL, _ done: @escaping Done) -> Void = { file, done in
        NSWorkspace.shared.open(file, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            let failure = error?.localizedDescription
            Task { @MainActor in done(failure) }
        }
    }

    var openInApp: (_ file: URL, _ app: URL, _ done: @escaping Done) -> Void = { file, app, done in
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) {
            _, error in
            let failure = error?.localizedDescription
            Task { @MainActor in done(failure) }
        }
    }

    /// Runs a line in the user's login shell, which has the `PATH` they have in a terminal:
    /// an app started from the Dock has next to none, and `code` or `subl` wouldn't be found.
    var run: (_ line: String, _ done: @escaping Done) -> Void = { line, done in
        let shell = Process()
        let errors = FileManager.default.temporaryDirectory.appending(path: "git-reflector-editor-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: errors.path, contents: nil)
        shell.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        shell.arguments = ["-l", "-c", line]
        shell.standardInput = FileHandle.nullDevice
        shell.standardOutput = FileHandle.nullDevice
        // To a file and not a pipe: an editor the command leaves running keeps a pipe open,
        // and reading it to its end would wait for the editor to quit.
        shell.standardError = FileHandle(forWritingAtPath: errors.path)
        shell.terminationHandler = { shell in
            let said = (try? String(contentsOf: errors, encoding: .utf8)) ?? ""
            try? FileManager.default.removeItem(at: errors)
            let status = shell.terminationStatus
            let failure = status == 0 ? nil : Self.failure(status: status, said: said)
            Task { @MainActor in done(failure) }
        }
        do {
            try shell.run()
        } catch {
            try? FileManager.default.removeItem(at: errors)
            let failure = error.localizedDescription
            Task { @MainActor in done(failure) }
        }
    }

    /// What to tell the user of a command that failed: its status, and the end of what it said.
    nonisolated static func failure(status: Int32, said: String) -> String {
        let said = said.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else { return String(localized: "The command exited with status \(status).") }
        return String(localized: "The command exited with status \(status):\n\(String(said.suffix(600)))")
    }

    /// The launcher of this Mac. With `GIT_REFLECTOR_EDITOR_LOG` in the environment no app is
    /// opened: what would have been is written to the file named there, a line for each, with
    /// tabs between `system` or `app`, the file, and the app. That is for the UI tests, which
    /// can't have an editor come up on every run. A command is run all the same: a test writes
    /// its own.
    static var ofThisMac: EditorLauncher {
        var launcher = EditorLauncher()
        guard let log = ProcessInfo.processInfo.environment["GIT_REFLECTOR_EDITOR_LOG"], !log.isEmpty else {
            return launcher
        }
        let note: (String) -> Void = { line in
            let line = Data((line + "\n").utf8)
            if let handle = FileHandle(forWritingAtPath: log) {
                handle.seekToEndOfFile()
                handle.write(line)
                try? handle.close()
            } else {
                try? line.write(to: URL(fileURLWithPath: log))
            }
        }
        launcher.openWithSystem = { file, done in
            note("system\t\(file.path)")
            done(nil)
        }
        launcher.openInApp = { file, app, done in
            note("app\t\(file.path)\t\(app.path)")
            done(nil)
        }
        return launcher
    }
}
