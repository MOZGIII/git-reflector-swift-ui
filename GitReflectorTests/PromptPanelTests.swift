import AppKit
import Foundation
import Testing

@testable import GitReflector

/// The panel of the app's own that shows the prompts that wait over other windows.
@MainActor
@Suite struct ThePromptPanel {
    private static let screen = CGRect(x: 0, y: 40, width: 1440, height: 830)

    private func harness(shows: Bool = true) -> Harness {
        let harness = Harness()
        harness.defaults.set(shows, forKey: "showsPromptPanel")
        return harness
    }

    // MARK: - Where it goes

    @Test func goesWhereItIsPut() {
        let size = CGSize(width: 400, height: 90)
        #expect(
            PromptPanelPlace.topRight.frame(of: size, on: Self.screen)
                == CGRect(x: 1028, y: 768, width: 400, height: 90))
        #expect(
            PromptPanelPlace.topCenter.frame(of: size, on: Self.screen)
                == CGRect(x: 520, y: 768, width: 400, height: 90))
        #expect(
            PromptPanelPlace.bottomRight.frame(of: size, on: Self.screen)
                == CGRect(x: 1028, y: 52, width: 400, height: 90))
    }

    @Test(arguments: PromptPanelPlace.allCases)
    func staysOnTheScreen(place: PromptPanelPlace) {
        let frame = place.frame(of: CGSize(width: 400, height: 300), on: Self.screen)
        #expect(Self.screen.contains(frame))
    }

    // MARK: - Whether it is wanted

    @Test func isOffUnlessTurnedOn() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        #expect(!model.showsPromptPanel)
        #expect(!model.prompts.isEmpty)
        #expect(!model.promptPanelIsWanted)
    }

    @Test func isWantedWhileAPromptWaits() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        #expect(model.promptPanelIsWanted)

        harness.reflector.send(Fixture.promptClosed("p1", revision: 2))
        try await eventually { !model.promptPanelIsWanted }
    }

    @Test func isNotWantedByAnAppThatDoesntAnswerPrompts() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        model.answersPrompts = false
        #expect(!model.promptPanelIsWanted)
    }

    @Test func keepsItsSettings() {
        let harness = Harness()
        let model = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        #expect(model.promptPanelPlace == .topRight)
        model.showsPromptPanel = true
        model.promptPanelPlace = .bottomRight

        let again = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        #expect(again.showsPromptPanel)
        #expect(again.promptPanelPlace == .bottomRight)
        harness.defaults.set("under the desk", forKey: "promptPanelPlace")
        #expect(
            AppModel(defaults: harness.defaults, environment: harness.environment, connects: false).promptPanelPlace
                == .topRight)
    }

    // MARK: - The panel itself

    @Test func showsWhileAPromptWaitsAndGoesWhenNoneDoes() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        let controller = PromptPanelController(model: model) { Self.screen }
        defer { controller.panel.close() }
        try await eventually { controller.panel.isVisible }

        harness.reflector.send(Fixture.promptClosed("p1", revision: 2))
        try await eventually { !controller.panel.isVisible }
        harness.reflector.send(Fixture.promptOpened("p2", revision: 3))
        try await eventually { controller.panel.isVisible }
    }

    @Test func staysAwayWhenItIsOff() async throws {
        let harness = harness(shows: false)
        let model = try await harness.connectedModel()
        let controller = PromptPanelController(model: model) { Self.screen }
        defer { controller.panel.close() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!controller.panel.isVisible)

        // Turned on with a prompt waiting, it shows it. Turned off, it goes.
        model.showsPromptPanel = true
        try await eventually { controller.panel.isVisible }
        model.showsPromptPanel = false
        try await eventually { !controller.panel.isVisible }
    }

    @Test func goesWithTheReflector() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        let controller = PromptPanelController(model: model) { Self.screen }
        defer { controller.panel.close() }
        try await eventually { controller.panel.isVisible }

        harness.reflector.close()
        try await eventually { !controller.panel.isVisible }
    }

    @Test func isWhereTheUserPutIt() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        let controller = PromptPanelController(model: model) { Self.screen }
        defer { controller.panel.close() }
        try await eventually { controller.panel.isVisible }
        let panel = controller.panel
        #expect(panel.frame.width == PromptPanelView.width)
        #expect(panel.frame.height > 40)
        #expect(panel.frame == PromptPanelPlace.topRight.frame(of: panel.frame.size, on: Self.screen))

        model.promptPanelPlace = .bottomRight
        try await eventually {
            panel.frame == PromptPanelPlace.bottomRight.frame(of: panel.frame.size, on: Self.screen)
        }
    }

    /// Dragged off what it covers, it stays there whatever goes on at the reflector, and only
    /// makes room for what it has to say. The next time it shows it is back in its place.
    @Test func staysWhereItWasDragged() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        let controller = PromptPanelController(model: model) { Self.screen }
        defer { controller.panel.close() }
        try await eventually { controller.panel.isVisible }
        let panel = controller.panel
        let place = panel.frame
        panel.setFrameOrigin(CGPoint(x: place.minX - 100, y: place.minY - 50))
        let dragged = panel.frame

        harness.reflector.send(Fixture.transferEnded("t1", revision: 2))
        try await eventually { model.transfers.count == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(panel.frame == dragged)

        harness.reflector.send(Fixture.promptOpened("p2", revision: 3))
        try await eventually { panel.frame.height > dragged.height }
        #expect(panel.frame.minX == dragged.minX)
        #expect(panel.frame.maxY == dragged.maxY)

        harness.reflector.send(Fixture.promptClosed("p1", revision: 4))
        harness.reflector.send(Fixture.promptClosed("p2", revision: 5))
        try await eventually { !panel.isVisible }
        harness.reflector.send(Fixture.promptOpened("p3", revision: 6))
        try await eventually { panel.isVisible }
        #expect(panel.frame == PromptPanelPlace.topRight.frame(of: panel.frame.size, on: Self.screen))
    }

    @Test func growsWithThePromptsUpToAFew() async throws {
        let harness = harness()
        let model = try await harness.connectedModel()
        let controller = PromptPanelController(model: model) { Self.screen }
        defer { controller.panel.close() }
        try await eventually { controller.panel.isVisible }
        var heights = [controller.panel.frame.height]

        for number in 2...5 {
            harness.reflector.send(Fixture.promptOpened("p\(number)", revision: number))
            try await eventually { model.prompts.count == number }
            let before = heights.last!
            if number <= PromptPanelView.limit + 1 {
                try await eventually { controller.panel.frame.height > before }
            } else {
                try await Task.sleep(for: .milliseconds(50))
            }
            heights.append(controller.panel.frame.height)
        }
        // Three prompts, then a line that counts the rest, which doesn't grow with them.
        #expect(heights[4] == heights[3])
        #expect(Self.screen.contains(controller.panel.frame))
    }

    /// It floats over the windows of other apps, in every Space, and doesn't take the keys.
    @Test func floatsOverEverythingWithoutTakingTheKeys() async throws {
        let harness = harness()
        let controller = PromptPanelController(model: try await harness.connectedModel()) { Self.screen }
        defer { controller.panel.close() }
        let panel = controller.panel
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.level == .statusBar)
        #expect(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
        #expect(!panel.hidesOnDeactivate)
        #expect(!panel.canBecomeMain)
    }
}
