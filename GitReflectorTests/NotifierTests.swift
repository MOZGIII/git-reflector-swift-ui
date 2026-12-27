import AppKit
import Foundation
import ReflectorKit
import Testing
import UserNotifications

@testable import GitReflector

/// The system's notifications, as far as the notifier uses them.
nonisolated final class FakeNotificationCenter: NotificationDelivering, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var kept:
        (
            delegate: (any UNUserNotificationCenterDelegate)?, categories: Set<UNNotificationCategory>,
            requests: [UNNotificationRequest]
        ) =
            (nil, [], [])

    var events: [String] { lock.withLock { log } }
    var delegate: (any UNUserNotificationCenterDelegate)? { lock.withLock { kept.delegate } }
    var categories: Set<UNNotificationCategory> { lock.withLock { kept.categories } }
    var requests: [UNNotificationRequest] { lock.withLock { kept.requests } }

    func handOver(to delegate: any UNUserNotificationCenterDelegate) { lock.withLock { kept.delegate = delegate } }
    func offer(_ categories: Set<UNNotificationCategory>) { lock.withLock { kept.categories = categories } }
    /// What macOS is to say it allows, and why it can't show a notification, if it can't.
    var allows: NotificationPermission {
        get { lock.withLock { permitted } }
        set { lock.withLock { permitted = newValue } }
    }
    var refusal: String? {
        get { lock.withLock { refused } }
        set { lock.withLock { refused = newValue } }
    }
    private var permitted = NotificationPermission.allowed
    private var refused: String?

    func askToNotify(then done: @escaping @Sendable () -> Void) {
        lock.withLock { log.append("ask") }
        done()
    }

    func permission() async -> NotificationPermission { allows }

    func deliver(_ request: UNNotificationRequest, onFailure: @escaping @Sendable (String) -> Void) {
        let refusal = lock.withLock {
            kept.requests.append(request)
            log.append("deliver \(request.identifier)")
            return refused
        }
        if let refusal { onFailure(refusal) }
    }

    func takeBack(_ identifiers: [String]) {
        lock.withLock { log.append("take back \(identifiers.joined(separator: ","))") }
    }

    func takeBackAll() { lock.withLock { log.append("take back all") } }
}

/// The answers a notifier gave, from whatever thread it gave them on.
nonisolated final class Answers: @unchecked Sendable {
    private let lock = NSLock()
    private var given: [String] = []

    var value: [String] { lock.withLock { given } }
    func add(_ answer: String) { lock.withLock { given.append(answer) } }
}

@Suite struct Notifications {
    private func prompt(service: String = "git-upload-pack") throws -> Prompt {
        try JSONDecoder().decode(
            Prompt.self,
            from: Data(
                """
                {"identity": "ci-runner", "peer": "192.0.2.78:50124", "service": "\(service)",
                 "repository": "git@github.com:someone/their-lib", "asked_at": 1800000000, "expires_at": 1800000060}
                """.utf8))
    }

    private func notifier(_ center: FakeNotificationCenter, answers: Answers = Answers()) -> PromptNotifier {
        PromptNotifier(center: center) { id, answer in answers.add("\(answer.rawValue) \(id)") }
    }

    @Test func offersToAllowAndToDeny() throws {
        let center = FakeNotificationCenter()
        let notifier = notifier(center)

        #expect(center.delegate === notifier)
        let category = try #require(center.categories.first { $0.identifier == "prompt" })
        #expect(category.actions.map(\.title) == ["Allow", "Deny"])
        #expect(category.actions.map(\.identifier) == ["allow", "deny"])
        // Deny is the one drawn as the answer to think about twice.
        #expect(category.actions.map { $0.options.contains(.destructive) } == [false, true])
        // Neither brings the app to the front: the answer is all there is to do.
        #expect(category.actions.allSatisfy { !$0.options.contains(.foreground) })
    }

    @Test func asksToNotifyOnlyWhenTold() {
        let center = FakeNotificationCenter()
        let notifier = notifier(center)
        #expect(center.events == [])
        let answered = Answers()
        notifier.requestAuthorization { answered.add("answered") }
        #expect(center.events == ["ask"])
        #expect(answered.value == ["answered"])
    }

    @Test func saysWhoWantsWhatFromWhere() throws {
        let center = FakeNotificationCenter()
        notifier(center).post(id: "p1", prompt: try prompt(), of: nil, offering: .allowAndDeny)

        #expect(center.requests.count == 1)
        let request = try #require(center.requests.first)
        #expect(request.identifier == "p1")
        // No trigger: it is shown at once.
        #expect(request.trigger == nil)
        #expect(request.content.title == "ci-runner wants to fetch")
        #expect(request.content.subtitle == "git@github.com:someone/their-lib")
        #expect(request.content.body == "From 192.0.2.78:50124")
        // The category is what gives it the two buttons.
        #expect(request.content.categoryIdentifier == "prompt")
        // A prompt lasts a minute, so it is shown through a Focus too.
        #expect(request.content.interruptionLevel == .timeSensitive)
        #expect(request.content.sound != nil)
    }

    @Test func saysAPushIsAPush() throws {
        #expect(PromptNotifier.content(for: try prompt(service: "git-receive-pack")).title == "ci-runner wants to push")
    }

    @Test func takesBackTheNotificationOfAPromptThatClosed() throws {
        let center = FakeNotificationCenter()
        let notifier = notifier(center)
        notifier.post(id: "p1", prompt: try prompt(), of: nil, offering: .allowAndDeny)
        notifier.withdraw(id: "p1")
        #expect(center.events == ["deliver p1", "take back p1"])
    }

    @Test func answersWithTheButtonThatWasPressed() {
        let answers = Answers()
        let notifier = notifier(FakeNotificationCenter(), answers: answers)

        notifier.received(action: "allow", onNotification: "p1")
        notifier.received(action: "deny", onNotification: "p2")
        #expect(answers.value == ["allow p1", "deny p2"])
    }

    /// A click on the notification itself, or dismissing it, is no answer: the prompt stays
    /// open for the user to answer in the app.
    @Test(arguments: [
        UNNotificationDefaultActionIdentifier, UNNotificationDismissActionIdentifier, "", "Allow", "something-else",
    ])
    func answersNothingForAnythingElse(action: String) {
        let answers = Answers()
        notifier(FakeNotificationCenter(), answers: answers).received(action: action, onNotification: "p1")
        #expect(answers.value == [])
    }

    @Test func showsAPromptWhileTheAppIsInFront() {
        #expect(PromptNotifier.presentation == [.banner, .sound])
    }

    /// The notifier and the model together: a press of Deny in a notification reaches the
    /// reflector as the answer to that prompt.
    @Test func aPressInANotificationAnswersThePrompt() async throws {
        let harness = Harness()
        let center = FakeNotificationCenter()
        let made = Box<PromptNotifier?>(nil)
        var environment = harness.environment
        environment.notifier = { onAnswer, onFailure, _ in
            let notifier = PromptNotifier(center: center, onAnswer: onAnswer, onFailure: onFailure)
            made.value = notifier
            return notifier
        }
        let model = AppModel(defaults: harness.defaults, environment: environment)
        try await eventually { harness.reflector.streams.count == 1 }
        harness.reflector.send(Fixture.snapshot())
        try await eventually { model.isConnected }
        try await eventually { center.events.contains("deliver main/one/p1") }
        #expect(center.events.first == "ask")

        made.value?.received(action: "deny", onNotification: "main/one/p1")
        try await eventually { harness.reflector.requests.contains("deny p1") }
    }

    // MARK: - What a notification offers

    /// macOS gives one action a button and puts two in a menu, so there is a category for each.
    @Test func hasACategoryForEachOffer() throws {
        let center = FakeNotificationCenter()
        _ = notifier(center)
        let actions = Dictionary(
            uniqueKeysWithValues: center.categories.map { ($0.identifier, $0.actions.map(\.identifier)) })
        #expect(actions == ["prompt": ["allow", "deny"], "prompt.allow": ["allow"], "notice": []])
    }

    @Test func offersWhatItIsToldTo() throws {
        let center = FakeNotificationCenter()
        let notifier = notifier(center)
        notifier.post(id: "p1", prompt: try prompt(), of: nil, offering: .allowAndDeny)
        notifier.post(id: "p2", prompt: try prompt(), of: nil, offering: .allowOnly)
        #expect(center.requests.map(\.content.categoryIdentifier) == ["prompt", "prompt.allow"])
        // Nothing else about it differs.
        #expect(center.requests[0].content.title == center.requests[1].content.title)
    }

    @Test func takesEveryNotificationBack() {
        let center = FakeNotificationCenter()
        notifier(center).withdrawAll()
        #expect(center.events == ["take back all"])
    }

    // MARK: - When macOS won't show them

    @Test func saysWhatMacOSAllows() async {
        let center = FakeNotificationCenter()
        let notifier = notifier(center)
        for permission in [NotificationPermission.undecided, .denied, .allowed] {
            center.allows = permission
            #expect(await notifier.permission() == permission)
        }
    }

    @Test func saysWhenANotificationCouldntBeShown() throws {
        let center = FakeNotificationCenter()
        let failures = Answers()
        let notifier = PromptNotifier(center: center, onAnswer: { _, _ in }, onFailure: { failures.add($0) })

        notifier.post(id: "p1", prompt: try prompt(), of: nil, offering: .allowAndDeny)
        #expect(failures.value == [])
        center.refusal = "Notifications are not allowed for this application"
        notifier.post(id: "p2", prompt: try prompt(), of: nil, offering: .allowAndDeny)
        #expect(failures.value == ["Notifications are not allowed for this application"])
    }
}

/// What the app makes of notifications that macOS won't show. It can't make macOS show them:
/// what it can do is not leave the user counting on them.
@Suite struct NotificationsThatAreOff {
    @Test func knowsFromTheStartThatTheyAreOff() async throws {
        let harness = Harness()
        harness.notifier.allows = .denied
        let model = harness.model()

        try await eventually { model.notificationPermission == .denied }
        #expect(model.promptsGoUnnoticed)
        // It asked all the same: asking is what makes macOS list the app in its settings.
        #expect(harness.notifier.events == ["authorize"])
    }

    @Test func hasNothingToSayWhileTheyAreAllowed() async throws {
        let harness = Harness()
        let model = harness.model()
        try await eventually { model.notificationPermission == .allowed }
        #expect(!model.promptsGoUnnoticed)
        #expect(model.notificationFailure == nil)
    }

    /// Before the user has answered macOS there is nothing wrong yet.
    @Test func hasNothingToSayWhileMacOSStillAsks() async throws {
        let harness = Harness()
        harness.notifier.allows = .undecided
        let model = harness.model()
        try await eventually { harness.notifier.events == ["authorize"] }
        try await Task.sleep(for: .milliseconds(20))
        #expect(model.notificationPermission == .undecided)
        #expect(!model.promptsGoUnnoticed)
    }

    /// Off in macOS matters only to a user who asked the app for notifications.
    @Test func mattersOnlyWhenNotificationsAreWanted() async throws {
        let harness = Harness()
        harness.notifier.allows = .denied
        let model = harness.model()
        try await eventually { model.promptsGoUnnoticed }

        model.notifiesOfPrompts = false
        #expect(!model.promptsGoUnnoticed)
        model.notifiesOfPrompts = true
        #expect(model.promptsGoUnnoticed)
        model.answersPrompts = false
        #expect(!model.promptsGoUnnoticed)
    }

    @Test func readsWhatMacOSAllowsWithoutAskingWhenNoneAreWanted() async throws {
        let harness = Harness()
        harness.defaults.set(false, forKey: "notifiesOfPrompts")
        harness.defaults.set(false, forKey: "notifiesOfUnknownKeys")
        harness.defaults.set(false, forKey: "notifiesOfRefusals")
        harness.notifier.allows = .denied
        let model = harness.model()

        try await eventually { model.notificationPermission == .denied }
        #expect(harness.notifier.events.isEmpty)
        #expect(!model.promptsGoUnnoticed)
    }

    /// The user turns them on in System Settings, outside the app, and comes back.
    @Test func seesThemTurnedOnInSystemSettings() async throws {
        let harness = Harness()
        harness.notifier.allows = .denied
        let model = harness.model()
        try await eventually { model.promptsGoUnnoticed }

        harness.notifier.allows = .allowed
        #expect(model.promptsGoUnnoticed)
        model.checkNotificationPermission()
        try await eventually { !model.promptsGoUnnoticed }
    }

    @Test func seesThemTurnedOffInSystemSettings() async throws {
        let harness = Harness()
        let model = harness.model()
        try await eventually { model.notificationPermission == .allowed }

        harness.notifier.allows = .denied
        model.checkNotificationPermission()
        try await eventually { model.promptsGoUnnoticed }
    }

    /// Turning notifications on in the app asks macOS, and reads its answer.
    @Test func asksAndReadsTheAnswerWhenTheyAreTurnedOnInTheApp() async throws {
        let harness = Harness()
        harness.defaults.set(false, forKey: "notifiesOfPrompts")
        harness.defaults.set(false, forKey: "notifiesOfUnknownKeys")
        harness.defaults.set(false, forKey: "notifiesOfRefusals")
        harness.notifier.allows = .undecided
        let model = harness.model()
        try await eventually { harness.reflector.streams.count == 1 }
        #expect(harness.notifier.events.isEmpty)

        harness.notifier.allows = .denied
        model.notifiesOfPrompts = true
        try await eventually { model.promptsGoUnnoticed }
        #expect(harness.notifier.events == ["authorize"])
    }

    @Test func leadsToTheAppsPageInSystemSettings() {
        let harness = Harness()
        let model = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        model.openNotificationSettings()

        #expect(harness.opened.value.count == 1)
        let url = harness.opened.value.first ?? ""
        #expect(url.hasPrefix("settings: x-apple.systempreferences:com.apple.Notifications-Settings.extension?id="))
        #expect(url.hasSuffix("?id=\(Bundle.main.bundleIdentifier ?? "none")"))
        #expect(Bundle.main.bundleIdentifier == "com.github.mozgiii.git-reflector-swift-ui")
    }

    /// A notification that macOS takes and then can't show: the reason is kept for Settings
    /// to show, and what macOS allows is read again, since that is the likely reason.
    @Test func keepsWhyANotificationCouldntBeShown() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        try await eventually { harness.notifier.events.contains("post p1") }
        #expect(model.notificationFailure == nil)

        harness.notifier.allows = .undecided
        harness.notifier.fail(with: "Notifications are not allowed for this application")
        try await eventually { model.notificationFailure == "Notifications are not allowed for this application" }
        try await eventually { model.notificationPermission == .undecided }
    }

    /// The next prompt gets its chance: the old reason goes when a new notification is sent.
    @Test func forgetsTheReasonWhenTheNextOneIsSent() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        try await eventually { harness.notifier.events.contains("post p1") }
        harness.notifier.fail(with: "no")
        try await eventually { model.notificationFailure == "no" }

        harness.reflector.send(Fixture.promptOpened("p2", revision: 2))
        try await eventually { harness.notifier.events.contains("post p2") }
        #expect(model.notificationFailure == nil)
    }
}

/// What the user chose a notification to offer, and the notifications of a run that is over.
@Suite struct NotificationChoices {
    @Test func offersAllowAndDenyUnlessToldOtherwise() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        try await eventually { harness.notifier.events.contains("post p1") }
        #expect(model.notificationActions == .allowAndDeny)
        #expect(harness.notifier.offered == [.allowAndDeny])
    }

    @Test func offersWhatTheUserChoseFromTheNextNotificationOn() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        try await eventually { harness.notifier.events.contains("post p1") }

        model.notificationActions = .allowOnly
        harness.reflector.send(Fixture.promptOpened("p2", revision: 2))
        try await eventually { harness.notifier.events.contains("post p2") }
        #expect(harness.notifier.offered == [.allowAndDeny, .allowOnly])
    }

    @Test func keepsTheChoice() {
        let harness = Harness()
        let model = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        model.notificationActions = .allowOnly
        #expect(harness.defaults.string(forKey: "notificationActions") == "allowOnly")

        let again = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        #expect(again.notificationActions == .allowOnly)
        // What it can't read is the choice it starts with.
        harness.defaults.set("three buttons", forKey: "notificationActions")
        #expect(
            AppModel(defaults: harness.defaults, environment: harness.environment, connects: false).notificationActions
                == .allowAndDeny)
    }

    /// A notification of an earlier run, of a crash say, names a prompt of a reflector that
    /// may have one of the same name by now. None is left to be answered by mistake.
    // MARK: - Unknown keys and refused requests

    /// A notice has no buttons, and a click on it says which one was clicked.
    @Test func showsANoticeAndSaysWhenItIsClicked() throws {
        let center = FakeNotificationCenter()
        let opened = Answers()
        let notifier = PromptNotifier(center: center, onAnswer: { _, _ in }, onOpen: { opened.add($0) })

        notifier.post(
            id: "refusal/r1", notice: Notice(title: "Push refused for dev-box", subtitle: "repo", body: "why"))
        let request = try #require(center.requests.first)
        #expect(request.identifier == "refusal/r1")
        #expect(request.content.title == "Push refused for dev-box")
        #expect(request.content.subtitle == "repo" && request.content.body == "why")
        #expect(request.content.categoryIdentifier == "notice")
        #expect(center.categories.first { $0.identifier == "notice" }?.actions.isEmpty == true)
        // Nothing waits on it: it keeps to a Focus.
        #expect(request.content.interruptionLevel == .active)

        notifier.received(action: UNNotificationDefaultActionIdentifier, onNotification: "refusal/r1")
        notifier.received(action: UNNotificationDismissActionIdentifier, onNotification: "refusal/r1")
        #expect(opened.value == ["refusal/r1"])
    }

    /// Once for each: what is there when the app connects is old news, and the same one
    /// coming again is the one the user was told of.
    @Test func tellsOfANewKeyAndANewRefusalOnce() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        try await eventually { harness.notifier.events.contains("post p1") }
        #expect(!harness.notifier.events.contains { $0.hasPrefix("notice") })

        harness.reflector.send(Fixture.unknownKeySeen("k2", revision: 2))
        harness.reflector.send(Fixture.accessRefusalSeen("r3", revision: 3))
        harness.reflector.send(Fixture.unknownKeySeen("k2", revision: 4, attempts: 2))
        harness.reflector.send(Fixture.accessRefusalSeen("r3", revision: 5, attempts: 2))
        // The ones it started with, again.
        harness.reflector.send(Fixture.unknownKeySeen("k1", revision: 6, attempts: 9))
        harness.reflector.send(Fixture.accessRefusalSeen("r1", revision: 7, attempts: 9))
        try await eventually { model.accessRefusals.first { $0.id == "r1" }?.value.attempts == 9 }
        #expect(harness.notifier.events.filter { $0.hasPrefix("notice") } == ["notice key/k2", "notice refusal/r3"])
        #expect(
            harness.notifier.notices == [
                Notice(
                    title: "An unknown key was offered", subtitle: "SHA256:another",
                    body: "As git, from 192.0.2.201:41000", symbol: "key"),
                Notice(
                    title: "Push refused for dev-box", subtitle: "git@github.com:myorg/frontend",
                    body: "Its rule allows fetching only, from 192.0.2.10:50002", symbol: "nosign"),
            ])

        // Forgotten, its notification goes too.
        harness.reflector.send(Fixture.forgotten("unknown_key", "k2", revision: 8))
        harness.reflector.send(Fixture.forgotten("access_refusal", "r3", revision: 9))
        try await eventually { harness.notifier.events.contains("withdraw refusal/r3") }
        #expect(harness.notifier.events.contains("withdraw key/k2"))
    }

    @Test func tellsOfNeitherWhenToldNotTo() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        model.notifiesOfUnknownKeys = false
        model.notifiesOfRefusals = false

        harness.reflector.send(Fixture.unknownKeySeen("k2", revision: 2))
        harness.reflector.send(Fixture.accessRefusalSeen("r3", revision: 3))
        try await eventually { model.accessRefusals.contains { $0.id == "r3" } }
        #expect(!harness.notifier.events.contains { $0.hasPrefix("notice") })

        // And keeps that.
        let again = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        #expect(!again.notifiesOfUnknownKeys && !again.notifiesOfRefusals)
    }

    /// A click on a notification leads to the pane it is about; a prompt's too, and
    /// it goes on waiting.
    @Test func aClickedNoticeAsksForItsPane() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()

        harness.notifier.click("p1")
        try await eventually { model.requestedPane == .prompts }
        #expect(!harness.notifier.events.contains("withdraw p1"))
        harness.notifier.click("key/k2")
        try await eventually { model.requestedPane == .unknownKeys }
        harness.notifier.click("refusal/r3")
        try await eventually { model.requestedPane == .refusals }
    }

    /// macOS has them off, and the user asked for these: Settings says so.
    @Test func saysWhenNoticesWouldGoUnnoticed() async throws {
        let harness = Harness()
        harness.notifier.allows = .denied
        let model = harness.model()
        try await eventually { model.notificationPermission == .denied }
        #expect(model.noticesGoUnnoticed)

        model.notifiesOfUnknownKeys = false
        #expect(model.noticesGoUnnoticed)
        model.notifiesOfRefusals = false
        #expect(!model.noticesGoUnnoticed)
    }

    @Test func startsWithNoNotificationsLeftFromBefore() async throws {
        let harness = Harness()
        _ = harness.model()
        try await eventually { harness.reflector.streams.count == 1 }
        #expect(harness.notifier.clearings == 1)
    }

    @Test func takesThemBackWhenTheyAreSwitchedOff() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        try await eventually { harness.notifier.events.contains("post p1") }
        harness.reflector.send(Fixture.unknownKeySeen("k2", revision: 2))
        try await eventually { harness.notifier.events.contains("notice key/k2") }
        let before = harness.notifier.clearings

        model.notifiesOfPrompts = false
        #expect(harness.notifier.events.last == "withdraw p1")
        // Unknown keys and refusals have switches of their own.
        #expect(harness.notifier.clearings == before)
        #expect(!harness.notifier.events.contains("withdraw key/k2"))
    }

    /// Another socket is another reflector, and no longer answering prompts ends them all.
    @Test func takesThemBackWhenItConnectsAnew() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        try await eventually { harness.notifier.events.contains("post p1") }

        model.move(to: .here(socketPath: "/tmp/second.sock"))
        #expect(harness.notifier.events.last == "withdraw p1")
        try await eventually { harness.reflector.streams.count == 2 }
        harness.reflector.send(Fixture.snapshot())
        try await eventually { harness.notifier.events.last == "post p1" }
        model.answersPrompts = false
        #expect(harness.notifier.events.last == "withdraw p1")
    }

    @Test func takesThemBackWhenTheAppQuits() async throws {
        let harness = Harness()
        _ = try await harness.connectedModel()
        let before = harness.notifier.clearings
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        try await eventually { harness.notifier.clearings > before }
    }
}

/// Unknown keys and refused requests in the panel and as Live Activities: there until the
/// user looks at one or puts it away.
@MainActor
@Suite struct NoticesThatWait {
    private func told(_ harness: Harness) async throws -> AppModel {
        let model = try await harness.connectedModel()
        harness.reflector.send(Fixture.unknownKeySeen("k2", revision: 2))
        harness.reflector.send(Fixture.accessRefusalSeen("r3", revision: 3))
        try await eventually { model.notices.count == 2 }
        return model
    }

    /// The latest first, and none for what was there when the app connected.
    @Test func keepsWhatIsNewUntilItIsDealtWith() async throws {
        let harness = Harness()
        let model = try await told(harness)
        #expect(model.notices.map { FirstReflector.short($0.id) } == ["refusal/r3", "key/k2"])
        #expect(model.notices.map(\.pane) == [.refusals, .unknownKeys])
        #expect(model.notices.map(\.notice.symbol) == ["nosign", "key"])

        model.dismiss(notice: "main/one/key/k2")
        #expect(model.notices.map { FirstReflector.short($0.id) } == ["refusal/r3"])
        #expect(harness.notifier.events.contains("withdraw key/k2"))
        #expect(model.requestedPane == nil)

        model.show(notice: "main/one/refusal/r3")
        #expect(model.notices.isEmpty)
        #expect(model.requestedPane == .refusals)
        #expect(harness.notifier.events.contains("withdraw refusal/r3"))
    }

    @Test func goesWhenTheReflectorForgetsIt() async throws {
        let harness = Harness()
        let model = try await told(harness)
        harness.reflector.send(Fixture.forgotten("access_refusal", "r3", revision: 4))
        try await eventually { model.notices.map { FirstReflector.short($0.id) } == ["key/k2"] }
    }

    @Test func showsInThePanelOnlyWhenAskedTo() async throws {
        let harness = Harness()
        let model = try await told(harness)
        // The prompt it started with is no reason either: that switch is off too.
        #expect(!model.promptPanelIsWanted)

        // Each kind has a switch of its own.
        model.refusalNotices.inPanel = true
        #expect(model.promptPanelIsWanted && model.noticesShowInPanel && !model.promptsShowInPanel)
        #expect(model.panelNotices.map { FirstReflector.short($0.id) } == ["refusal/r3"])
        model.unknownKeyNotices.inPanel = true
        #expect(model.panelNotices.map { FirstReflector.short($0.id) } == ["refusal/r3", "key/k2"])
        model.dismiss(notice: "main/one/key/k2")
        model.dismiss(notice: "main/one/refusal/r3")
        #expect(!model.promptPanelIsWanted)

        model.refusalNotices.liveActivitySeconds = 300
        let again = AppModel(defaults: harness.defaults, environment: harness.environment, connects: false)
        #expect(again.refusalNotices == NoticeChoices(inPanel: true, liveActivitySeconds: 300))
        #expect(again.unknownKeyNotices == NoticeChoices(inPanel: true))
    }

    @Test func thePanelShowsAndGoesWithThem() async throws {
        let harness = Harness()
        harness.defaults.set(true, forKey: "showsRefusalsInPanel")
        let model = try await harness.connectedModel()
        let controller = PromptPanelController(model: model) { CGRect(x: 0, y: 40, width: 1440, height: 830) }
        defer { controller.panel.close() }
        #expect(!controller.panel.isVisible)

        harness.reflector.send(Fixture.accessRefusalSeen("r3", revision: 2))
        try await eventually { controller.panel.isVisible }
        model.dismiss(notice: "main/one/refusal/r3")
        try await eventually { !controller.panel.isVisible }
    }

    @Test func showAsLiveActivitiesWhenAskedTo() async throws {
        let harness = Harness()
        let model = try await told(harness)
        #expect(!harness.activities.events.contains { $0.hasPrefix("show") })

        // Turned on, those that wait show, the oldest first, and those to come.
        model.unknownKeyNotices.asLiveActivity = true
        #expect(harness.activities.events == ["show key/k2"])
        model.refusalNotices.asLiveActivity = true
        #expect(harness.activities.events == ["show key/k2", "show refusal/r3"])
        #expect(harness.activities.tokens == [model.activityToken, model.activityToken])
        harness.reflector.send(Fixture.unknownKeySeen("k4", revision: 4))
        try await eventually { harness.activities.events.contains("show key/k4") }

        model.dismiss(notice: "main/one/key/k4")
        #expect(harness.activities.events.last == "end key/k4")
        // Turned off, each of them ends, and no prompt's with them.
        model.refusalNotices.asLiveActivity = false
        #expect(harness.activities.events.last == "end refusal/r3")
        model.unknownKeyNotices.asLiveActivity = false
        #expect(harness.activities.events.last == "end key/k2")
    }

    /// Like a notification, a Live Activity goes after a while: as long as the user chose
    /// for its kind. What it was about stays for the panel and the app.
    @Test func aLiveActivityGoesByItselfAfterItsTime() async throws {
        let harness = Harness()
        harness.timersRunOut.value = true
        let model = try await harness.connectedModel()
        model.unknownKeyNotices.asLiveActivity = true
        model.refusalNotices.asLiveActivity = true
        model.refusalNotices.liveActivitySeconds = 300

        harness.reflector.send(Fixture.unknownKeySeen("k2", revision: 2))
        harness.reflector.send(Fixture.accessRefusalSeen("r3", revision: 3))
        try await eventually {
            harness.activities.events.contains("end key/k2") && harness.activities.events.contains("end refusal/r3")
        }
        #expect(harness.timers.value == [.seconds(30), .seconds(300)])
        #expect(model.notices.count == 2)
    }

    @Test func keepsWhyALiveActivityCouldntBeStarted() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        model.unknownKeyNotices.asLiveActivity = true
        harness.activities.fail(with: "Too many")
        harness.reflector.send(Fixture.unknownKeySeen("k2", revision: 2))
        try await eventually { model.liveActivityFailure == "Too many" }
        harness.activities.fail(with: nil)
        harness.reflector.send(Fixture.unknownKeySeen("k3", revision: 3))
        try await eventually { harness.activities.events.contains("show key/k3") }
        #expect(model.liveActivityFailure == nil)
    }

    @Test func aLiveActivityStaysWhenToldTo() async throws {
        let harness = Harness()
        harness.timersRunOut.value = true
        let model = try await harness.connectedModel()
        model.refusalNotices.asLiveActivity = true
        model.refusalNotices.liveActivitySeconds = 0

        harness.reflector.send(Fixture.accessRefusalSeen("r3", revision: 2))
        try await eventually { harness.activities.events.contains("show refusal/r3") }
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.timers.value.isEmpty)
        #expect(!harness.activities.events.contains("end refusal/r3"))
    }

    @Test func theButtonsOfALiveActivityShowAndDismiss() async throws {
        let harness = Harness()
        let model = try await told(harness)

        let dismiss = PromptActivityLink.url(notice: "main/one/key/k2", shows: false, token: model.activityToken)
        #expect(
            dismiss.absoluteString.hasPrefix("git-reflector-swift-ui://notice?name=main/one/key/k2&do=dismiss&token="))
        // Put away from where the user is: the app stays behind.
        #expect(model.open(dismiss))
        #expect(model.notices.map { FirstReflector.short($0.id) } == ["refusal/r3"])

        // Without this run's token it is nobody's.
        #expect(!model.open(PromptActivityLink.url(notice: "main/one/refusal/r3", shows: true, token: "guess")))
        #expect(model.notices.count == 1 && model.requestedPane == nil)

        // Shown, the app comes to the front.
        #expect(
            !model.open(PromptActivityLink.url(notice: "main/one/refusal/r3", shows: true, token: model.activityToken)))
        #expect(model.notices.isEmpty && model.requestedPane == .refusals)
    }

    @Test(arguments: [
        "git-reflector-swift-ui://notice?name=&do=show&token=t", "git-reflector-swift-ui://notice?name=key/k&token=t",
        "git-reflector-swift-ui://notice?name=key/k&do=open&token=t", "https://notice?name=key/k&do=show&token=t",
    ])
    func aLinkThatSaysNothingOfANoticeIsNone(link: String) throws {
        #expect(PromptActivityLink.notice(in: try #require(URL(string: link))) == nil)
    }

    @Test func keepsNoMoreThanAFew() async throws {
        let harness = Harness()
        let model = try await harness.connectedModel()
        for number in 1...(AppModel.noticeLimit + 3) {
            harness.reflector.send(Fixture.unknownKeySeen("n\(number)", revision: number + 1))
        }
        try await eventually { model.notices.first?.id == "main/one/key/n\(AppModel.noticeLimit + 3)" }
        #expect(model.notices.count == AppModel.noticeLimit)
        #expect(model.notices.last?.id == "main/one/key/n4")
    }
}
