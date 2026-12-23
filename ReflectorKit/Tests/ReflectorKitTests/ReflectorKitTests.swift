import Foundation
import Testing

@testable import ReflectorKit

private func message(_ json: String) throws -> Message {
    try JSONDecoder().decode(Message.self, from: Data(json.utf8))
}

private let snapshotJSON = """
    {"type":"snapshot","instance":"run-1","revision":7,"state":{
      "transfers":{"t1":{"identity":"dev_box","peer":"10.0.0.5:51000","service":"git-upload-pack",
        "repository":"git@github.com:myorg/backend","started_at":1700000000,
        "relayed":{"bytes_to_upstream":120,"bytes_to_client":4096}}},
      "prompts":{"p1":{"identity":"ci","peer":"10.0.0.6:1","service":"git-receive-pack",
        "repository":"git@github.com:myorg/backend","asked_at":1700000001,"expires_at":1700000061}},
      "unknown_keys":{},
      "settings":{"config_file":"/etc/gr/config.toml",
        "identities":{"dev_box":["ssh-ed25519 AAAA dev"],"ci":[]},
        "repositories":[{"identities":["dev_box"],"urls":["git@github.com:myorg/*"],
          "upstream_credential":"me","fetch":true,
          "push":[{"refs":["refs/heads/*"],"create":true,"update":true,"delete":false}],
          "confirm":true}],
        "rewrites":[{"path":"/github/*","url":"git@github.com:*"}],
        "hosts":{"github.com":{"keys":["ssh-ed25519 AAAA"]},"git.example":{}},
        "upstream_credentials":{"me":[{"agent":"*"},{"key_file":"/k","passphrase_env":null}]},
        "upstream_paths":[{"url":"git@github.com:**","mode":"forge","case":null}]}}}
    """

@Test func decodesASnapshot() throws {
    guard case .snapshot(let snapshot) = try message(snapshotJSON) else {
        Issue.record("not a snapshot")
        return
    }
    #expect(snapshot.instance == "run-1")
    #expect(snapshot.revision == 7)
    let state = snapshot.state
    #expect(state.transfers["t1"]?.service == .uploadPack)
    #expect(state.transfers["t1"]?.relayed == RelayedBytes(toUpstream: 120, toClient: 4096))
    #expect(state.prompts["p1"]?.seen == false)
    // Names with underscores stay as they are.
    #expect(state.settings.identities["dev_box"] == ["ssh-ed25519 AAAA dev"])
    #expect(state.settings.repositories[0].confirm)
    #expect(state.settings.repositories[0].push[0].delete == false)
    #expect(state.settings.hosts["git.example"]?.keys == [])
    #expect(
        state.settings.upstreamCredentials["me"]
            == [.agent("*"), .keyFile(path: "/k", passphraseEnv: nil)])
    #expect(state.settings.upstreamPaths[0].mode == "forge")
}

@Test func decodesAStateWithOnlyWhatIsRequired() throws {
    let json = #"{"type":"snapshot","instance":"i","revision":0,"state":{"transfers":{}}}"#
    guard case .snapshot(let snapshot) = try message(json) else {
        Issue.record("not a snapshot")
        return
    }
    #expect(snapshot.state.settings == ReflectorSettings())
    #expect(snapshot.state.prompts.isEmpty)
}

@Test func appliesChangesInOrder() throws {
    guard case .snapshot(let snapshot) = try message(snapshotJSON) else { return }
    var live = LiveState(snapshot)
    let changes = [
        #"{"type":"transfer_progressed","revision":8,"id":"t1","relayed":{"bytes_to_upstream":200,"bytes_to_client":9000}}"#,
        #"{"type":"prompt_seen","revision":9,"id":"p1"}"#,
        #"{"type":"unknown_key_seen","revision":10,"id":"k1","unknown_key":{"key":"ssh-ed25519 AAAA x","fingerprint":"SHA256:abc","attempts":2,"first_seen":1,"last_seen":2,"last_peer":"1.2.3.4:5","last_user":"git"}}"#,
        #"{"type":"something_new","revision":11,"whatever":true}"#,
        #"{"type":"prompt_closed","revision":12,"id":"p1","outcome":"allowed"}"#,
        #"{"type":"transfer_started","revision":13,"id":"t2","transfer":{"identity":"ci","peer":"p","service":"git-receive-pack","repository":"r","started_at":5,"relayed":{"bytes_to_upstream":0,"bytes_to_client":0}}}"#,
        #"{"type":"transfer_ended","revision":14,"id":"t1","relayed":{"bytes_to_upstream":200,"bytes_to_client":9000},"ending":{"outcome":"finished","exit_status":0}}"#,
        #"{"type":"unknown_key_forgotten","revision":15,"id":"k1"}"#,
        #"{"type":"access_refusal_seen","revision":16,"id":"r1","access_refusal":{"identity":"ci","repository":"git@github.com:myorg/secrets","reason":"unknown_repository","read":true,"write":false,"attempts":1,"first_seen":3,"last_seen":3,"last_peer":"1.2.3.4:5"}}"#,
        #"{"type":"access_refusal_seen","revision":17,"id":"r1","access_refusal":{"identity":"ci","repository":"git@github.com:myorg/secrets","reason":"some_new_reason","read":true,"write":true,"attempts":2,"first_seen":3,"last_seen":4,"last_peer":"1.2.3.4:6"}}"#,
        #"{"type":"access_refusal_forgotten","revision":18,"id":"r1"}"#,
    ]
    var seenAfterNine = false
    for json in changes {
        guard case .change(let change, let revision) = try message(json) else {
            Issue.record("not a change: \(json)")
            return
        }
        try live.apply(change, revision: revision)
        if revision == 8 { #expect(live.state.transfers["t1"]?.relayed.toClient == 9000) }
        if revision == 9 { seenAfterNine = live.state.prompts["p1"]?.seen == true }
        if revision == 10 { #expect(live.state.unknownKeys["k1"]?.attempts == 2) }
        if revision == 16 {
            let refusal = live.state.accessRefusals["r1"]
            #expect(refusal?.reason == .unknownRepository)
            #expect(refusal?.read == true && refusal?.write == false)
            #expect(refusal?.repository == "git@github.com:myorg/secrets")
        }
        // Seen again, it is the one refusal with more to it; a reason nobody knows yet stays
        // as it was written.
        if revision == 17 {
            #expect(live.state.accessRefusals.count == 1)
            #expect(live.state.accessRefusals["r1"]?.attempts == 2)
            #expect(live.state.accessRefusals["r1"]?.reason.rawValue == "some_new_reason")
        }
    }
    #expect(seenAfterNine)
    #expect(live.revision == 18)
    #expect(live.state.accessRefusals.isEmpty)
    #expect(live.state.prompts.isEmpty)
    #expect(live.state.unknownKeys.isEmpty)
    #expect(Array(live.state.transfers.keys) == ["t2"])
}

@Test func refusesASkippedRevision() throws {
    guard case .snapshot(let snapshot) = try message(snapshotJSON) else { return }
    var live = LiveState(snapshot)
    #expect(throws: LiveState.RevisionGap(have: 7, got: 9)) {
        try live.apply(.promptSeen(id: "p1"), revision: 9)
    }
}

@Test func decodesEndings() throws {
    func ending(_ json: String) throws -> Ending {
        try JSONDecoder().decode(Ending.self, from: Data(json.utf8))
    }
    #expect(try ending(#"{"outcome":"finished","exit_status":1}"#) == .finished(exitStatus: 1))
    #expect(try ending(#"{"outcome":"denied","reason":"no"}"#) == .denied(reason: "no"))
    #expect(try ending(#"{"outcome":"terminated"}"#) == .terminated)
    #expect(try ending(#"{"outcome":"novel"}"#) == .other("novel"))
}

// MARK: - HTTP

/// Feeds the response in pieces of `size` bytes, and gives the events with the body joined.
private func parse(_ response: String, pieces size: Int, thenClose: Bool = false) throws
    -> (status: Int?, body: String, ended: Bool)
{
    var parser = HTTPResponseParser()
    var events: [HTTPResponseParser.Event] = []
    let bytes = Array(response.utf8)
    for start in stride(from: 0, to: bytes.count, by: size) {
        events += try parser.feed(Data(bytes[start..<min(start + size, bytes.count)]))
    }
    if thenClose { events += try parser.finish() }
    var status: Int?
    var body = Data()
    var ended = false
    for event in events {
        switch event {
        case .head(let s, _): status = s
        case .body(let data): body.append(data)
        case .end: ended = true
        }
    }
    return (status, String(decoding: body, as: UTF8.self), ended)
}

@Test(arguments: [1, 2, 3, 7, 1000])
func parsesAChunkedBody(pieces: Int) throws {
    let response =
        "HTTP/1.1 200 OK\r\nContent-Type: application/x-ndjson\r\nTransfer-Encoding: chunked\r\n\r\n"
        + "6\r\n{\"a\":1\r\n" + "2;ext=1\r\n}\n\r\n" + "A\r\n0123456789\r\n" + "0\r\nTrailer: x\r\n\r\n"
    let result = try parse(response, pieces: pieces)
    #expect(result.status == 200)
    #expect(result.body == "{\"a\":1}\n0123456789")
    #expect(result.ended)
}

@Test(arguments: [1, 5, 1000])
func parsesABodyWithALength(pieces: Int) throws {
    let result = try parse(
        "HTTP/1.1 404 Not Found\r\ncontent-length: 5\r\n\r\nhello", pieces: pieces)
    #expect(result.status == 404)
    #expect(result.body == "hello")
    #expect(result.ended)
}

@Test func parsesResponsesWithoutABody() throws {
    #expect(try parse("HTTP/1.1 204 No Content\r\n\r\n", pieces: 4).ended)
    #expect(try parse("HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\n\r\n", pieces: 4).ended)
}

@Test func parsesABodyThatRunsUntilTheConnectionCloses() throws {
    let open = try parse("HTTP/1.1 200 OK\r\n\r\nabc", pieces: 2)
    #expect(open.body == "abc")
    #expect(!open.ended)
    #expect(try parse("HTTP/1.1 200 OK\r\n\r\nabc", pieces: 2, thenClose: true).ended)
}

@Test func refusesAResponseCutShort() throws {
    #expect(throws: HTTPResponseParser.ParseError.truncated) {
        _ = try parse("HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nabc", pieces: 100, thenClose: true)
    }
}

@Test func splitsLines() {
    var splitter = LineSplitter()
    #expect(splitter.feed(Data("ab".utf8)).isEmpty)
    #expect(splitter.feed(Data("c\nde\n\nf".utf8)).map { String(decoding: $0, as: UTF8.self) } == ["abc", "de", ""])
    #expect(splitter.feed(Data("\n".utf8)).map { String(decoding: $0, as: UTF8.self) } == ["f"])
}
