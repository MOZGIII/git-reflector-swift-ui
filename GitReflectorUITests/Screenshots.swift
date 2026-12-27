import AppKit
import ReflectorMock
import XCTest

/// The pictures of the app that the README shows. No test of anything: it is skipped unless
/// `Scripts/screenshot` runs it, which says where the pictures go.
nonisolated final class Screenshots: XCTestCase {
    private static let appIdentifier = "com.github.mozgiii.git-reflector-swift-ui"
    /// How much around the window is in the picture, for its shadow.
    private static let margin: CGFloat = 80
    /// The size of the window in the pictures, whatever the user's own is.
    private static let size = CGSize(width: 920, height: 580)
    /// How wide the part of the screen is that macOS shows its notifications in, at the right.
    private static let notifications: CGFloat = 400

    /// The app in light and in dark, each before the color GitHub has behind a README then, so
    /// that the picture has no edge on the page.
    private enum Look: String, CaseIterable {
        case light, dark

        var backdrop: NSColor {
            switch self {
            case .light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            case .dark: NSColor(srgbRed: 0x0D / 255, green: 0x11 / 255, blue: 0x17 / 255, alpha: 1)
            }
        }
    }

    @MainActor func testHero() throws {
        guard let folder = ProcessInfo.processInfo.environment["SCREENSHOTS_DIR"], !folder.isEmpty else {
            throw XCTSkip("Scripts/screenshot takes the pictures")
        }
        // What macOS keeps of the app's windows, to give back: where they are, for one.
        let settings = UserDefaults.standard.persistentDomain(forName: Self.appIdentifier)
        defer {
            if let settings {
                UserDefaults.standard.setPersistentDomain(settings, forName: Self.appIdentifier)
            } else {
                UserDefaults.standard.removePersistentDomain(forName: Self.appIdentifier)
            }
        }
        for look in Look.allCases {
            let picture = try take(look)
            try picture.write(to: URL(fileURLWithPath: folder).appendingPathComponent("hero-\(look.rawValue).png"))
        }
    }

    /// The main window with a reflector that has things going on, as a PNG.
    @MainActor private func take(_ look: Look) throws -> Data {
        let state = Self.busy()
        let reflector = MockReflector(socketPath: "/tmp/gr-ui-\(UUID().uuidString.prefix(8)).sock", state: state)
        try reflector.start()
        defer { reflector.stop() }

        // Whatever is on the screen is behind a window of one color, and the app before it.
        let screen = try XCTUnwrap(NSScreen.main)
        let backdrop = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        backdrop.isReleasedWhenClosed = false
        backdrop.backgroundColor = look.backdrop
        backdrop.orderFrontRegardless()
        defer { backdrop.close() }

        let app = XCUIApplication()
        TestSettings.use(in: app)
        defer { TestSettings.clear() }
        app.launchEnvironment["GIT_REFLECTOR_APPEARANCE"] = look.rawValue
        app.launchArguments = [
            "-socketPath", reflector.socketPath, "-answersPrompts", "<true/>",
            "-notifiesOfPrompts", "<false/>",
            "-notifiesOfUnknownKeys", "<false/>", "-notifiesOfRefusals", "<false/>",
            "-showsPromptPanel", "<false/>", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
        ]
        // macOS puts its notifications at the top right, and some of them stay for as long as
        // nobody answers them. The window goes to the left, where with its margin it is clear
        // of them. The screen is as big as it happens to be, a virtual machine's above all,
        // and it has to hold the window, its margin, and the notifications beside it.
        let place = CGPoint(x: Self.margin + 8, y: Self.margin + 48)
        let needed = CGSize(
            width: place.x + Self.size.width + Self.margin + Self.notifications,
            height: place.y + Self.size.height + Self.margin)
        guard screen.frame.width >= needed.width, screen.frame.height >= needed.height else {
            XCTFail(
                "the screen is \(Int(screen.frame.width)) by \(Int(screen.frame.height)) points, and the pictures need \(Int(needed.width)) by \(Int(needed.height))"
            )
            throw CancellationError()
        }
        app.launchEnvironment["GIT_REFLECTOR_WINDOW_FRAME"] =
            "\(Int(place.x)),\(Int(place.y)),\(Int(Self.size.width)),\(Int(Self.size.height))"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 10))
        // Some of the transfers end with the app watching, which is how it comes to list them.
        for (id, ending) in Self.endings {
            let relayed = ((state["transfers"] as? MockReflector.JSON)?[id] as? MockReflector.JSON)?["relayed"]
            reflector.change(["type": "transfer_ended", "id": id, "relayed": relayed ?? [:], "ending": ending])
        }
        let main = app.windows.firstMatch
        // Away from the window, where the pointer would light up what it is over.
        CGWarpMouseCursorPosition(CGPoint(x: 2, y: screen.frame.height / 2))
        // What moved into place has come to rest.
        sleep(2)

        let window = main.frame
        // A notification of macOS's, or anything else that comes up over the backdrop, would
        // be in the picture. Most go by themselves, so this waits for a clear one.
        for _ in 0..<20 {
            let shot = XCUIScreen.main.screenshot().image
            let whole = try XCTUnwrap(shot.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let scale = CGFloat(whole.width) / screen.frame.width
            let around = window.insetBy(dx: -Self.margin, dy: -Self.margin)
            let part = CGRect(
                x: around.minX * scale, y: around.minY * scale, width: around.width * scale,
                height: around.height * scale)
            let picture = NSBitmapImageRep(cgImage: try XCTUnwrap(whole.cropping(to: part.integral)))
            if Self.hasClearEdges(picture) {
                return try XCTUnwrap(picture.representation(using: .png, properties: [:]))
            }
            sleep(2)
        }
        XCTFail(
            "something stays over the backdrop, in the way of the picture: a notification of macOS's?  The window is at \(window)"
        )
        throw CancellationError()
    }

    /// Whether the rim of a picture is the backdrop and nothing else: one color all round.
    private static func hasClearEdges(_ picture: NSBitmapImageRep) -> Bool {
        let (width, height) = (picture.pixelsWide, picture.pixelsHigh)
        guard width > 8, height > 8, let first = picture.colorAt(x: 2, y: height - 3) else { return false }
        func same(_ x: Int, _ y: Int) -> Bool {
            guard let color = picture.colorAt(x: x, y: y) else { return false }
            let parts = [
                color.redComponent - first.redComponent, color.greenComponent - first.greenComponent,
                color.blueComponent - first.blueComponent,
            ]
            return parts.allSatisfy { abs($0) < 0.03 }
        }
        for x in stride(from: 2, to: width - 2, by: 4) where !same(x, 2) || !same(x, height - 3) { return false }
        for y in stride(from: 2, to: height - 2, by: 4) where !same(2, y) || !same(width - 3, y) { return false }
        return true
    }

    /// A reflector in the middle of a working day.
    private static func busy(now: Date = .now) -> MockReflector.JSON {
        let now = Int(now.timeIntervalSince1970)
        var state = MockReflector.scene()
        state["transfers"] = [
            "t1": [
                "identity": "dev-box", "peer": "192.0.2.10:50001", "service": "git-receive-pack",
                "repository": "git@github.com:myorg/backend", "started_at": now - 94,
                "relayed": ["bytes_to_upstream": 14_500_000, "bytes_to_client": 3100],
            ],
            "t2": [
                "identity": "ci-runner", "peer": "192.0.2.77:50120", "service": "git-upload-pack",
                "repository": "git@github.com:myorg/frontend", "started_at": now - 41,
                "relayed": ["bytes_to_upstream": 5200, "bytes_to_client": 48_300_000],
            ],
            "t3": [
                "identity": "dev-box", "peer": "192.0.2.10:50007", "service": "git-upload-pack",
                "repository": "git@github.com:myorg/infrastructure", "started_at": now - 7,
                "relayed": ["bytes_to_upstream": 1900, "bytes_to_client": 2_750_000],
            ],
            "t4": [
                "identity": "ci-runner", "peer": "192.0.2.77:50102", "service": "git-upload-pack",
                "repository": "git@github.com:myorg/backend", "started_at": now - 260,
                "relayed": ["bytes_to_upstream": 6100, "bytes_to_client": 121_400_000],
            ],
            "t5": [
                "identity": "dev-box", "peer": "192.0.2.10:49988", "service": "git-receive-pack",
                "repository": "git@github.com:myorg/frontend", "started_at": now - 410,
                "relayed": ["bytes_to_upstream": 842_000, "bytes_to_client": 2700],
            ],
            "t6": [
                "identity": "ci-runner", "peer": "192.0.2.77:50064", "service": "git-upload-pack",
                "repository": "git@github.com:someone/their-lib", "started_at": now - 655,
                "relayed": ["bytes_to_upstream": 4800, "bytes_to_client": 9_300_000],
            ],
        ]
        return state
    }

    /// How the transfers that end, end.
    private static var endings: [(String, MockReflector.JSON)] {
        [
            ("t6", ["outcome": "finished", "exit_status": 0]),
            ("t5", ["outcome": "failed", "reason": "the upstream closed the connection"]),
            ("t4", ["outcome": "finished", "exit_status": 0]),
        ]
    }
}
