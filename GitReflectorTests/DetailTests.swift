import AppKit
import Foundation
import ReflectorKit
import Testing

@testable import GitReflector

/// Small things the views lean on.
@Suite struct Details {
    /// The settings' window as a taller tab grows it: back onto the screen, and no more.
    @Test func keepsAWindowOnTheScreen() {
        // The visible part of a screen, in AppKit's way: from the Dock's top up to the menu bar.
        let visible = CGRect(x: 0, y: 80, width: 1680, height: 792)
        let fits = CGRect(x: 600, y: 300, width: 480, height: 400)
        #expect(KeptOnScreen.place(fits, within: visible) == fits)

        // Grown downwards past the Dock, it moves up by as much as it is past it.
        let under = CGRect(x: 600, y: 20, width: 480, height: 700)
        #expect(KeptOnScreen.place(under, within: visible) == CGRect(x: 600, y: 80, width: 480, height: 700))

        // Taller than the screen, its top stays where the title bar can be reached.
        let tall = CGRect(x: 600, y: 20, width: 480, height: 900)
        #expect(KeptOnScreen.place(tall, within: visible).maxY == visible.maxY)
    }

    /// The app is in the Dock for a window of its own that is open, and for no other.
    @Test func isInTheDockForAWindowAndNotForAPanel() {
        let frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        #expect(!AppDelegate.keepsTheAppInTheDock(window))
        window.orderFront(nil)
        #expect(AppDelegate.keepsTheAppInTheDock(window))
        window.close()
        #expect(!AppDelegate.keepsTheAppInTheDock(window))

        // The panel of prompts, and what the menu bar item opens.
        let panel = NSPanel(
            contentRect: frame, styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.orderFront(nil)
        #expect(!AppDelegate.keepsTheAppInTheDock(panel))
        panel.close()
        let bare = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        bare.isReleasedWhenClosed = false
        bare.orderFront(nil)
        #expect(!AppDelegate.keepsTheAppInTheDock(bare))
        bare.close()
    }

    /// One of a thing and several of it read differently, and the string catalog says how.
    @Test func countsInTheSingularAndThePlural() {
        let app = Bundle.main
        #expect(String(localized: "\(1) rules", bundle: app) == "1 rule")
        #expect(String(localized: "\(3) rules", bundle: app) == "3 rules")
        #expect(String(localized: "\(1) unknown keys offered", bundle: app) == "1 unknown key offered")
        #expect(String(localized: "\(2) unknown keys offered", bundle: app) == "2 unknown keys offered")
        let once: UInt64 = 1
        let often: UInt64 = 12
        #expect(
            String(localized: "Offered \(once) times, last as \("git") from \("10.0.0.7"), \("5 min") ago", bundle: app)
                == "Offered 1 time, last as git from 10.0.0.7, 5 min ago")
        #expect(
            String(
                localized: "Offered \(often) times, last as \("git") from \("10.0.0.7"), \("5 min") ago", bundle: app)
                == "Offered 12 times, last as git from 10.0.0.7, 5 min ago")
    }

    @Test func takesAKeyApart() {
        let whole = PublicKeyParts("ssh-ed25519 AAAAC3Nz someone@laptop")
        #expect(whole.type == "ssh-ed25519")
        #expect(whole.comment == "someone@laptop")
        // A comment is whatever follows the key, spaces and all.
        #expect(PublicKeyParts("ssh-rsa AAAA my work laptop").comment == "my work laptop")
    }

    @Test func takesAKeyWithNoCommentAsItIs() {
        let bare = PublicKeyParts("ssh-ed25519 AAAAC3Nz")
        #expect(bare.type == "ssh-ed25519")
        #expect(bare.comment == "")
    }

    @Test func makesNothingOfNoKey() {
        #expect(PublicKeyParts("").type == "")
        #expect(PublicKeyParts("").comment == "")
    }

    /// The order things are listed in: prompts by when they were asked, unknown keys by when
    /// they were last seen, the latest first, and what ties by its name.
    @Test func listsThingsInOrder() async throws {
        let harness = Harness()
        let now = 1_800_000_000
        func prompt(askedAt: Int) -> String {
            """
            {"identity": "dev-box", "peer": "192.0.2.77:50123", "service": "git-upload-pack",
             "repository": "git@github.com:someone/their-lib", "asked_at": \(askedAt), "expires_at": \(now + 60)}
            """
        }
        func key(lastSeen: Int) -> String {
            """
            {"key": "ssh-ed25519 AAAA someone", "fingerprint": "SHA256:x", "attempts": 1, "first_seen": \(now - 900),
             "last_seen": \(lastSeen), "last_peer": "192.0.2.200:41234", "last_user": "git"}
            """
        }
        func transfer(startedAt: Int, repository: String) -> String {
            """
            {"identity": "dev-box", "peer": "192.0.2.10:50001", "service": "git-upload-pack", "repository": "\(repository)",
             "started_at": \(startedAt), "relayed": {"bytes_to_upstream": 1, "bytes_to_client": 1}}
            """
        }
        let model = try await harness.connectedModel(
            Fixture.message(
                """
                {"type": "snapshot", "instance": "one", "revision": 1, "state": {
                  "transfers": {"t-late": \(transfer(startedAt: now - 5, repository: "a")),
                                "t-b": \(transfer(startedAt: now - 50, repository: "b")),
                                "t-a": \(transfer(startedAt: now - 50, repository: "a"))},
                  "prompts": {"p-late": \(prompt(askedAt: now - 1)), "p-early": \(prompt(askedAt: now - 30)),
                              "p-same-b": \(prompt(askedAt: now - 10)), "p-same-a": \(prompt(askedAt: now - 10))},
                  "unknown_keys": {"k-old": \(key(lastSeen: now - 600)), "k-new": \(key(lastSeen: now - 6)),
                                   "k-same-b": \(key(lastSeen: now - 60)), "k-same-a": \(key(lastSeen: now - 60))},
                  "settings": \(Fixture.settings)}}
                """))

        #expect(model.transfers.map(\.id) == ["t-a", "t-b", "t-late"])
        #expect(model.prompts.map(\.id) == ["p-early", "p-same-a", "p-same-b", "p-late"])
        #expect(model.unknownKeys.map(\.id) == ["k-new", "k-same-a", "k-same-b", "k-old"])
    }

    @Test func listsNothingWithNoState() {
        let harness = Harness()
        let model = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        #expect(model.transfers.isEmpty)
        #expect(model.prompts.isEmpty)
        #expect(model.unknownKeys.isEmpty)
    }
}
