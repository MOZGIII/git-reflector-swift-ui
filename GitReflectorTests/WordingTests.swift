import Foundation
import ReflectorKit
import Testing

@testable import GitReflector

/// What the app says of what went wrong: each names the thing, and what to do about it.
@Suite struct Wording {
    @Test func ofATunnel() {
        func says(_ failure: TunnelFailure, _ parts: String...) {
            for part in parts {
                #expect(failure.localizedDescription.contains(part), "\(failure.localizedDescription)")
            }
        }
        says(.badDestination("a b"), "\"a b\"", "user@host")
        says(.badSocketPath("x"), "x is no full path", "~/")
        says(.unknownHost("h"), "ssh h", "accept")
        says(.changedHost("h"), "h has another host key")
        says(.notLetIn("h", said: "Permission denied (publickey)."), "Permission denied (publickey).", "ssh agent")
        says(.noSocket("h", path: ""), "control_socket = true", "h")
        says(.noSocket("h", path: "/s"), "There is no control socket at /s on h.")
        says(.unusableSocket("h", path: "/${X}"), "h", "/${X}")
        says(.ended("h", said: ""), "The ssh connection to h ended.")
        says(.ended("h", said: "Broken pipe"), "The ssh connection to h ended: Broken pipe")
    }

    /// ssh says it in its own words, among warnings and banners.
    @Test(arguments: [
        (
            "@@@\nWARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!\nHost key verification failed.",
            TunnelFailure.changedHost("h")
        ),
        ("No ED25519 host key is known\nHost key verification failed.", .unknownHost("h")),
        ("Welcome\nme@h: Permission denied (publickey).", .notLetIn("h", said: "me@h: Permission denied (publickey).")),
        (
            "Received disconnect: Too many authentication failures",
            .notLetIn("h", said: "Received disconnect: Too many authentication failures")
        ),
        (
            "ssh: connect to host h port 22: Operation timed out\r\n",
            .ended("h", said: "ssh: connect to host h port 22: Operation timed out")
        ),
        ("", .ended("h", said: "")),
    ])
    func fromSSH(said: String, means failure: TunnelFailure) {
        #expect(TunnelFailure(host: "h", said: said) == failure)
    }

    @Test func ofTheService() {
        #expect(ServiceFailure.noProgram.localizedDescription == "git-reflector wasn't found on this Mac.")
        #expect(ServiceFailure.notTOML("c.yaml").localizedDescription.contains("c.yaml isn't TOML"))
        #expect(ServiceFailure.notRead("c", "why").localizedDescription == "c couldn't be read: why")
        #expect(ServiceFailure.notWritten("c", "why").localizedDescription == "c couldn't be written: why")
        #expect(ServiceFailure.notUnderstood("c", line: 3).localizedDescription.hasPrefix("Line 3 of c"))
        #expect(ServiceFailure.invalid("bad key").localizedDescription.hasSuffix("put back:\nbad key"))
    }

    @Test func ofHowATransferEnded() {
        #expect(Ending.finished(exitStatus: 0).summary == "Finished")
        #expect(Ending.finished(exitStatus: 128).summary == "Exited with status 128")
        #expect(Ending.denied(reason: "no rule").summary == "Denied: no rule")
        #expect(Ending.failed(reason: "timed out").summary == "Failed: timed out")
        #expect(Ending.terminated.summary == "Terminated")
        #expect(Ending.other("eaten").summary == "eaten")
        #expect(Ending.finished(exitStatus: 0).isSuccess)
        #expect(!Ending.finished(exitStatus: 1).isSuccess)
        #expect(!Ending.terminated.isSuccess)
    }
}
