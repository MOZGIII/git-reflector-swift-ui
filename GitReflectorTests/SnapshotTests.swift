import AppKit
import ReflectorKit
import SwiftUI
import Testing

@testable import GitReflector

/// What the panes look like, against pictures kept in `Snapshots`.
///
/// A picture that is missing is made, and the test fails so that the new picture gets looked
/// at. To make them all again after a change that is meant to show, run the tests with
/// `TEST_RUNNER_SNAPSHOT_RECORD=1`. When a pane differs from its picture, what it looked like
/// is kept in `SNAPSHOT_ARTIFACTS`, or in the temporary directory, and attached to the test.
///
/// macOS draws its controls and its letters a little differently from one release to the
/// next, enough to change a few in a hundred pixels of every pane. So the pictures are of the
/// macOS named in `Snapshots/macOS.txt`, which making them writes, and on another the test is
/// skipped.
@Suite(.serialized) struct Snapshots {
    enum Pane: String, CaseIterable {
        case activity, unknownKeys, refusals, metrics, allMetrics, identities, rules, rewrites, upstreams
        case generalSettings, generalSettingsWaitingForMacOS, unknownKeySettings, refusalSettings, connectionSettings,
            connectionSettingsOverSSH, connectionSettingsOfSeveral, connectionSettingsOfMany, remoteRules,
            promptSettings,
            promptSettingsWithNotificationsOff, editorSettings
    }

    enum Look: String, CaseIterable {
        case light, dark

        var appearance: NSAppearance { NSAppearance(named: self == .light ? .aqua : .darkAqua)! }
    }

    /// This macOS, as far as it matters to what a pane looks like: "27.3".
    nonisolated static var macOS: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion)"
    }

    nonisolated static func madeOn(filePath: String = #filePath) -> URL {
        URL(fileURLWithPath: filePath).deletingLastPathComponent().appendingPathComponent("Snapshots/macOS.txt")
    }

    /// Whether the pictures are of this macOS, or are being made on it.
    nonisolated static var picturesAreOfThisMacOS: Bool {
        if ProcessInfo.processInfo.environment["SNAPSHOT_RECORD"] != nil { return true }
        guard let made = try? String(contentsOf: madeOn(), encoding: .utf8) else { return true }
        return made.trimmingCharacters(in: .whitespacesAndNewlines) == macOS
    }

    @Test(
        .enabled(if: picturesAreOfThisMacOS, "the pictures are of another macOS than this one"),
        arguments: Pane.allCases, Look.allCases)
    func looksAsItDid(pane: Pane, look: Look) async throws {
        let harness = Harness()
        harness.defaults.set("/tmp/git-reflector.sock", forKey: "socketPath")
        // No prompts: a prompt counts its seconds down, and no two pictures of it are the same.
        // Nor are there any of the panes with nothing in them, or of the one for no reflector:
        // those are the system's own layout, which macOS 27.3.1 moved. The UI tests see to
        // what all of these say.
        harness.defaults.set(pane == .promptSettingsWithNotificationsOff, forKey: "answersPrompts")
        if pane == .promptSettingsWithNotificationsOff { harness.notifier.allows = .denied }
        if pane == .generalSettingsWaitingForMacOS { harness.loginItem.value = .needsApproval }
        if pane == .connectionSettingsOfSeveral {
            harness.defaults.set(
                [
                    ReflectorEntry(id: "main", name: "Laptop", place: .here(socketPath: "/tmp/git-reflector.sock")),
                    ReflectorEntry(
                        id: "other", name: "Build server",
                        place: .overSSH(RemoteReflector(destination: "me@server.example"))),
                ].map(\.stored), forKey: "reflectors")
        }
        if pane == .connectionSettingsOfMany {
            harness.defaults.set(
                (1...15).map {
                    ReflectorEntry(id: "r\($0)", name: "Server \($0)", place: .here(socketPath: "/tmp/r\($0).sock"))
                }.map(\.stored), forKey: "reflectors")
        }
        if pane == .connectionSettingsOverSSH || pane == .remoteRules {
            harness.defaults.set(true, forKey: "connectsOverSSH")
            harness.defaults.set("me@server.example", forKey: "sshDestination")
        }
        let model = harness.model()
        // All of the reflectors, and the tunnels to them, are the one fake.
        try await eventually { harness.reflector.streams.count == model.reflectors.count }
        harness.reflector.sendToAll(Fixture.snapshot())
        try await eventually { model.reflectors.allSatisfy(\.isConnected) }
        if pane == .promptSettingsWithNotificationsOff {
            // The prompt of the fixture is closed first: it isn't what this picture is of.
            harness.reflector.send(Fixture.promptClosed("p1", revision: 2))
            try await eventually { model.prompts.isEmpty && model.promptsGoUnnoticed }
        }
        let settings = model.state?.settings ?? ReflectorSettings()

        let size =
            switch pane {
            case .connectionSettings: CGSize(width: 480, height: 430)
            case .connectionSettingsOverSSH: CGSize(width: 480, height: 510)
            case .connectionSettingsOfMany: CGSize(width: 480, height: 610)
            case .connectionSettingsOfSeveral: CGSize(width: 480, height: 490)
            case .generalSettings: CGSize(width: 480, height: 130)
            case .unknownKeySettings, .refusalSettings: CGSize(width: 480, height: 380)
            case .generalSettingsWaitingForMacOS: CGSize(width: 480, height: 210)
            case .promptSettings: CGSize(width: 480, height: 590)
            case .promptSettingsWithNotificationsOff: CGSize(width: 480, height: 700)
            case .editorSettings: CGSize(width: 480, height: 150)
            case .metrics: CGSize(width: 680, height: 960)
            default: CGSize(width: 680, height: 460)
            }
        let view = Group {
            switch pane {
            case .activity: ActivityView()
            case .unknownKeys: UnknownKeysView(identities: settings.identities.keys.sorted())
            case .refusals: RefusalsView(credentials: settings.upstreamCredentials.keys.sorted())
            case .metrics: MetricsOverview(counts: ReflectorCounts(Fixture.metrics))
            case .allMetrics: AllMetrics(metrics: Fixture.metrics, search: "")
            case .identities: IdentitiesView(settings: settings)
            case .rules, .remoteRules: RulesView(settings: settings)
            case .rewrites: RewritesView(settings: settings)
            case .upstreams: UpstreamsView(settings: settings)
            case .connectionSettings, .connectionSettingsOverSSH, .connectionSettingsOfSeveral,
                .connectionSettingsOfMany:
                ConnectionSettings()
            case .generalSettings, .generalSettingsWaitingForMacOS: GeneralSettings()
            case .unknownKeySettings: NoticeSettings(kind: .unknownKeys)
            case .refusalSettings: NoticeSettings(kind: .refusals)
            case .promptSettings, .promptSettingsWithNotificationsOff: PromptSettings()
            case .editorSettings: EditorSettings()
            }
        }
        .environment(model)
        .environment(model.selected)
        .frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor))

        let picture = try await render(view, size: size, appearance: look.appearance)
        try compare(picture, to: "\(pane.rawValue)-\(look.rawValue)")
    }

    // MARK: - Making and comparing pictures

    /// The pixels of a view, two to a point whatever the screen, so that the pictures made on
    /// one machine compare with those of another.
    private func render(_ view: some View, size: CGSize, appearance: NSAppearance) async throws -> NSBitmapImageRep {
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.colorSpace = .sRGB
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: size)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // A list makes its rows in turns of the run loop after the one it is laid out in.
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()

        let picture = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32))
        picture.size = size
        host.cacheDisplay(in: host.bounds, to: picture)
        window.contentView = nil
        return picture
    }

    private func compare(
        _ picture: NSBitmapImageRep, to name: String, filePath: String = #filePath,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let png = try #require(picture.representation(using: .png, properties: [:]))
        let kept = URL(fileURLWithPath: filePath).deletingLastPathComponent()
            .appendingPathComponent("Snapshots/\(name).png")
        let environment = ProcessInfo.processInfo.environment

        if environment["SNAPSHOT_RECORD"] != nil {
            try FileManager.default.createDirectory(
                at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: kept)
            try Data((Self.macOS + "\n").utf8).write(to: Self.madeOn())
            return
        }
        guard let data = try? Data(contentsOf: kept), let reference = NSBitmapImageRep(data: data) else {
            try FileManager.default.createDirectory(
                at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: kept)
            Issue.record(
                "There was no picture of \(name): it is made now. Look at it, and run the tests again.",
                sourceLocation: sourceLocation)
            return
        }

        let difference = Self.difference(picture, reference)
        guard difference > Self.tolerance else { return }
        let artifacts = URL(
            fileURLWithPath: environment["SNAPSHOT_ARTIFACTS"] ?? NSTemporaryDirectory() + "GitReflectorSnapshots")
        try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        let actual = artifacts.appendingPathComponent("\(name).png")
        try png.write(to: actual)
        Attachment.record(png, named: "\(name).png", sourceLocation: sourceLocation)
        Issue.record(
            "\(name) differs from its picture in \(String(format: "%.3f", difference * 100))% of its pixels. What it looks like now is at \(actual.path).",
            sourceLocation: sourceLocation)
    }

    /// The share of pixels that may differ: the edge of a letter can fall differently on another
    /// machine, and a line across a pane, which is what a layout gone wrong looks like, is more.
    private static let tolerance = 0.0005

    /// The share of pixels that differ by more than the eye would take for the same colour.
    private static func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Double {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh,
            let one = pixels(a), let other = pixels(b)
        else { return 1 }
        var differing = 0
        for index in stride(from: 0, to: one.count, by: 4) {
            for channel in 0..<3 where abs(Int(one[index + channel]) - Int(other[index + channel])) > 24 {
                differing += 1
                break
            }
        }
        return Double(differing) / Double(one.count / 4)
    }

    /// The picture as RGBA bytes, whatever layout it was kept in.
    private static func pixels(_ picture: NSBitmapImageRep) -> [UInt8]? {
        guard let image = picture.cgImage else { return nil }
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        return drawn ? bytes : nil
    }
}
