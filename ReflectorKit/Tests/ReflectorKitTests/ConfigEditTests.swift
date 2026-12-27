import ReflectorKit
import Testing

/// Turning the control socket on in a configuration file, with the rest of it left alone.
@Suite struct EditingTheConfiguration {
    private func turnedOn(_ text: String) throws -> String? {
        switch try ConfigEdit.turningOnControlSocket(in: text) {
        case .alreadyOn: nil
        case .changed(let text): text
        }
    }

    @Test func uncommentsTheLineOfTheStarterConfiguration() throws {
        let text = """
            # git-reflector configuration
            listen = "127.0.0.1:2222"   # where clients come
            # `true` puts the socket where a client looks without being told.
            # control_socket = true
            # known_hosts = "~/.ssh/known_hosts"  # host keys for upstreams

            [identities]
            dev-box = ["ssh-ed25519 AAAA dev-box"]

            """
        #expect(
            try turnedOn(text) == """
                # git-reflector configuration
                listen = "127.0.0.1:2222"   # where clients come
                # `true` puts the socket where a client looks without being told.
                control_socket = true
                # known_hosts = "~/.ssh/known_hosts"  # host keys for upstreams

                [identities]
                dev-box = ["ssh-ed25519 AAAA dev-box"]

                """)
    }

    @Test func writesTrueWhereItSaysFalse() throws {
        let text = "listen = \"127.0.0.1:2222\"\n  control_socket   =  false   # not yet\n\n[hosts]\n"
        #expect(
            try turnedOn(text) == "listen = \"127.0.0.1:2222\"\n  control_socket   =  true   # not yet\n\n[hosts]\n")
    }

    @Test func leavesAFileThatHasItOn() throws {
        #expect(try turnedOn("control_socket = true\n") == nil)
        #expect(try turnedOn("control_socket = \"control.sock\"  # here\n[hosts]\n") == nil)
        #expect(try turnedOn("\"control_socket\" = 'control.sock'\n") == nil)
        // On, and the commented line of the starter configuration is still there.
        #expect(try turnedOn("# control_socket = true\ncontrol_socket = true\n") == nil)
    }

    @Test func addsALineAfterTheLastKeyOfTheTopLevel() throws {
        let text = """
            listen = "127.0.0.1:2222"
            audit_log = "audit.jsonl"

            # Who may come.
            [identities]
            dev-box = ["ssh-ed25519 AAAA dev-box"]
            """
        #expect(
            try turnedOn(text) == """
                listen = "127.0.0.1:2222"
                audit_log = "audit.jsonl"
                control_socket = true

                # Who may come.
                [identities]
                dev-box = ["ssh-ed25519 AAAA dev-box"]
                """)
    }

    @Test func addsALineToAFileWithNoKeysAtTheTopLevel() throws {
        #expect(try turnedOn("") == "control_socket = true\n")
        #expect(try turnedOn("[identities]\n") == "control_socket = true\n\n[identities]\n")
        #expect(
            try turnedOn("# Mine.\n[identities]\n") == "# Mine.\n\ncontrol_socket = true\n\n[identities]\n")
    }

    /// A key of that name in a table is a table's, and a line inside a value is no line of
    /// keys: neither is taken for the setting.
    @Test func looksOnlyAtTheTopLevel() throws {
        let text = """
            host_keys = [
              "host_ed25519_key",
              # control_socket = true
            ]
            motd = \"\"\"
            control_socket = false
            [not a table]
            \"\"\"

            [limits]
            control_socket = false
            """
        #expect(
            try turnedOn(text) == """
                host_keys = [
                  "host_ed25519_key",
                  # control_socket = true
                ]
                motd = \"\"\"
                control_socket = false
                [not a table]
                \"\"\"
                control_socket = true

                [limits]
                control_socket = false
                """)
    }

    @Test func keepsTheLineEndingsOfTheFile() throws {
        #expect(
            try turnedOn("listen = \"x\"\r\n\r\n[hosts]\r\n")
                == "listen = \"x\"\r\ncontrol_socket = true\r\n\r\n[hosts]\r\n")
        #expect(try turnedOn("# control_socket = true\r\n") == "control_socket = true\r\n")
        #expect(try turnedOn("control_socket = false\r\n") == "control_socket = true\r\n")
        #expect(try ConfigEdit.turningOnControlSocket(in: "control_socket = true\r\n") == .alreadyOn)
    }

    @Test func refusesAValueItDoesntKnow() {
        #expect(throws: ConfigEdit.Failure.notUnderstood(line: 2)) {
            try ConfigEdit.turningOnControlSocket(in: "listen = \"x\"\ncontrol_socket = 3\n")
        }
    }

    @Test func leavesACommentThatOnlyMentionsIt() throws {
        let text = "# control_socket = true puts the socket where a client looks\nlisten = \"x\"\n"
        #expect(
            try turnedOn(text)
                == "# control_socket = true puts the socket where a client looks\nlisten = \"x\"\ncontrol_socket = true\n"
        )
    }

    /// What looks like a table or the key, inside a string or an array, is neither.
    @Test func readsPastValuesOfSeveralLines() throws {
        let strings =
            "a = \"\"\"\n[not a table]\ncontrol_socket = false \\\"\"\" still\n\"\"\"\nb = '''\n[nor this]\n'''\n"
        #expect(try turnedOn(strings) == strings + "control_socket = true\n")
        let array = "a = [\n  \"]\", # ]\n  '[',\n  \"\\\"]\",\n]\nb = { c = 1 }\n"
        #expect(try turnedOn(array) == array + "control_socket = true\n")
    }

    @Test func knowsTheKeyInQuotesAndNotItsNamesakes() throws {
        #expect(try turnedOn("\"control_socket\" = false\n") == "\"control_socket\" = true\n")
        #expect(try turnedOn("'control_socket'=false # off\n") == "'control_socket'=true # off\n")
        #expect(
            try turnedOn("control_socket_mode = 1\n") == "control_socket_mode = 1\ncontrol_socket = true\n")
    }
}
