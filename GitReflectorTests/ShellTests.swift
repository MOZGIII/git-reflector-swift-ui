import Foundation
import Testing

@testable import GitReflector

/// The command the app writes for the user to run. What it quotes comes from outside: a key's
/// comment is whatever the client that offered the key put there.
///
/// The texts here that try to get out of the quotes do nothing but `echo`, so that a quoting
/// that lets one out shows in the output and harms nothing.
@Suite struct ShellCommands {
    /// What `/bin/sh` prints for a script.
    private func run(_ script: String) throws -> (output: String, status: Int32) {
        let shell = Process()
        let output = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", script]
        shell.standardOutput = output
        shell.standardError = output
        try shell.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        shell.waitUntilExit()
        return (String(decoding: data, as: UTF8.self), shell.terminationStatus)
    }

    @Test func quotesPlainText() {
        #expect(Shell.quote("ci-runner") == "'ci-runner'")
        #expect(Shell.quote("") == "''")
        #expect(Shell.quote("it's") == #"'it'\''s'"#)
    }

    @Test(arguments: [
        "ci-runner", "", "two words", "it's", "''", "a'b'c", "'", #"back\slash"#, #"trailing\"#,
        "$(echo out)", "`echo out`", "$HOME", "${HOME}", "a; echo out", "a && echo out", "a | cat", "#comment",
        "~", "*", "!!", "-n", "%s%d", "tab\there", "line\nbreak", "ключ 🔑", "'; echo out #", #""double""#,
    ])
    func aShellReadsBackWhatWasQuoted(text: String) throws {
        let result = try run("printf '%s' \(Shell.quote(text))")
        #expect(result.output == text)
        #expect(result.status == 0)
    }

    /// A rule as JSON, as `git-reflector repositories insert` takes it, and as one word of
    /// the shell whatever the names have in them.
    @Test func writesTheCommandsThatAllowWhatWasRefused() throws {
        #expect(
            Shell.allowCommand(
                identity: "ci-runner", repository: "git@github.com:myorg/secrets", credential: "me", push: false)
                == #"git-reflector repositories insert --json '{"identities":["ci-runner"],"url":"git@github.com:myorg/secrets","upstream_credential":"me"}'"#
        )
        let odd = Shell.allowCommand(
            identity: "it's \"me\"", repository: "ssh://git@example.com/a b", credential: "x", push: true)
        #expect(odd.hasSuffix(#","push":true}'"#))
        // What the shell hands on is the JSON, and it reads back as what was meant.
        let said = try run("printf '%s' " + String(odd.dropFirst("git-reflector repositories insert --json ".count)))
            .output
        let rule = try #require(try JSONSerialization.jsonObject(with: Data(said.utf8)) as? [String: Any])
        #expect(rule["identities"] as? [String] == ["it's \"me\""])
        #expect(rule["url"] as? String == "ssh://git@example.com/a b")
        #expect(rule["push"] as? Bool == true)

        #expect(
            Shell.decidingRuleCommand(identity: "dev-box", repository: "git@github.com:myorg/backend")
                == "git-reflector repositories show --deciding 'dev-box' 'git@github.com:myorg/backend'")
    }

    @Test func writesTheCommandThatAddsAKey() {
        let command = Shell.addKeyCommand(identity: "ci-runner", key: "ssh-ed25519 AAAAC3Nz someone@laptop")
        #expect(
            command
                == "printf '%s\\n' 'ssh-ed25519 AAAAC3Nz someone@laptop' | git-reflector identities add 'ci-runner' -")
    }

    /// The whole command through a shell, with a `git-reflector` that says what it was given.
    @Test(arguments: [
        ["ci-runner", "ssh-ed25519 AAAAC3Nz someone@laptop"],
        ["my box", "ssh-ed25519 AAAAC3Nz it's mine"],
        ["$(echo out)", "ssh-ed25519 AAAAC3Nz `echo out` $HOME; echo out"],
        ["'; echo out #", "ssh-ed25519 AAAAC3Nz '; echo out #"],
        ["-", #"ssh-rsa AAAA %s %d \n"#],
    ])
    func theCommandHandsOverTheKeyAndTheIdentityAsTheyAre(pair: [String]) throws {
        let (identity, key) = (pair[0], pair[1])
        // The stand-in prints its arguments one to a line, then what it reads.
        let folder = FileManager.default.temporaryDirectory.appending(path: "gr-shell-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let standIn = folder.appending(path: "git-reflector")
        try Data("#!/bin/sh\nprintf '%s\\n' \"$@\"\ncat\n".utf8).write(to: standIn)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: standIn.path)

        let result = try run(
            "PATH=\(Shell.quote(folder.path)):$PATH; " + Shell.addKeyCommand(identity: identity, key: key))

        #expect(result.output == "identities\nadd\n\(identity)\n-\n\(key)\n")
        #expect(result.status == 0)
    }
}
