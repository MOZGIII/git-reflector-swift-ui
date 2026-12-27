import Foundation
import ReflectorKit
import Testing

/// What a reflector may say that isn't what the client hoped for, and what the client makes of it.
@Suite struct ReadingBadResponses {
    private func feed(_ response: String) throws -> [HTTPResponseParser.Event] {
        var parser = HTTPResponseParser()
        return try parser.feed(Data(response.utf8))
    }

    @Test(arguments: [
        "nonsense\r\n\r\n", "HTTP/1.1\r\n\r\n", "HTTP/1.1 fine\r\n\r\n", "SMTP/1.1 200 OK\r\n\r\n", "\r\n\r\n",
        "HTTP/1.1 200 OK\r\nContent-Length: many\r\n\r\n", "HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\n",
    ])
    func refusesAHeadThatIsNone(response: String) {
        #expect(throws: HTTPResponseParser.ParseError.malformedHead) { try feed(response) }
    }

    @Test func refusesAHeadThatIsNoText() {
        var parser = HTTPResponseParser()
        #expect(throws: HTTPResponseParser.ParseError.malformedHead) {
            try parser.feed(Data([0xFF, 0xFE]) + Data("\r\n\r\n".utf8))
        }
    }

    /// Something that never stops talking doesn't fill the memory.
    @Test func refusesAHeadWithoutEnd() {
        #expect(throws: HTTPResponseParser.ParseError.headTooLarge) {
            try feed("HTTP/1.1 200 OK\r\nX: " + String(repeating: "x", count: 64 * 1024))
        }
    }

    @Test(arguments: ["zz\r\n", "-1\r\n", "\r\n", "2\r\nabXX"])
    func refusesAChunkThatIsNone(body: String) {
        #expect(throws: HTTPResponseParser.ParseError.malformedChunk) {
            try feed("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" + body)
        }
    }

    @Test func readsPastWhatItHasNoUseFor() throws {
        let events = try feed(
            "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nno colon here\r\nTransfer-Encoding: Chunked\r\n\r\n"
                + "2;name=value\r\nab\r\n0\r\nTrailer: x\r\n\r\nand then some")
        #expect(
            events == [
                .head(status: 200, headers: ["transfer-encoding": "Chunked"]), .body(Data("ab".utf8)), .end,
            ])
    }

    @Test func aFinishedResponseMayBeClosed() throws {
        var parser = HTTPResponseParser()
        _ = try parser.feed(Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n".utf8))
        #expect(try parser.finish().isEmpty)
    }
}

@Suite struct ReadingMessages {
    private func message(_ json: String) throws -> Message {
        try JSONDecoder().decode(Message.self, from: Data(json.utf8))
    }

    private static let prompt =
        #"{"identity":"ci","peer":"192.0.2.1:5","service":"git-upload-pack","repository":"r","asked_at":1,"expires_at":2}"#

    /// One of each kind that comes after a prompt or changes the settings, applied in turn.
    @Test func followsAPromptAndTheSettings() throws {
        guard
            case .snapshot(let snapshot) = try message(
                #"{"type":"snapshot","instance":"i","revision":1,"state":{"started_at":1,"transfers":{},"prompts":{},"unknown_keys":{},"settings":{"identities":{},"repositories":[]}}}"#
            )
        else {
            Issue.record("no snapshot")
            return
        }
        var live = LiveState(snapshot)
        func apply(_ json: String) throws {
            guard case .change(let change, let revision) = try message(json) else { return }
            try live.apply(change, revision: revision)
        }
        try apply(#"{"type":"prompt_opened","revision":2,"id":"p1","prompt":\#(Self.prompt)}"#)
        #expect(live.state.prompts["p1"]?.identity == "ci")
        #expect(live.state.prompts["p1"]?.seen == false)
        try apply(#"{"type":"prompt_seen","revision":3,"id":"p1"}"#)
        #expect(live.state.prompts["p1"]?.seen == true)
        try apply(
            #"{"type":"settings_changed","revision":4,"settings":{"config_file":"/etc/r.toml","identities":{},"repositories":[]}}"#
        )
        #expect(live.state.settings.configFile == "/etc/r.toml")
        // What a later reflector may add counts as a revision, and changes nothing.
        let before = live.state
        try apply(#"{"type":"moon_phase","revision":5,"id":"m1"}"#)
        #expect(live.revision == 5)
        #expect(live.state == before)
    }

    @Test func refusesAChangeWithoutWhatItChanges() {
        #expect(throws: DecodingError.self) { try message(#"{"type":"prompt_opened","revision":2,"id":"p1"}"#) }
        #expect(throws: DecodingError.self) { try message(#"{"type":"prompt_seen","id":"p1"}"#) }
    }

    @Test func namesTheServicesAsGitDoes() {
        #expect(GitService.uploadPack.verb == "fetch")
        #expect(GitService.uploadArchive.verb == "archive")
        #expect(GitService.receivePack.verb == "push")
        #expect(GitService(rawValue: "git-other").verb == "git-other")
    }
}

@Suite struct SayingWhatWentWrong {
    @Test func saysItInWords() {
        #expect(ControlError.notListening(socketPath: "/s").localizedDescription == "Nothing is listening on /s.")
        #expect(
            ControlError.api(status: 500, code: nil, message: "").localizedDescription
                == "The reflector answered with status 500.")
        #expect(
            ControlError.api(status: 404, code: "x", message: "No such prompt").localizedDescription == "No such prompt"
        )
    }

    @Test func looksForTheSocketBesideTheConfiguration() {
        #expect(ControlClient.defaultSocketPath.hasSuffix("/.git-reflector/control.sock"))
        #expect(ControlClient.defaultSocketPath.hasPrefix("/"))
    }
}
