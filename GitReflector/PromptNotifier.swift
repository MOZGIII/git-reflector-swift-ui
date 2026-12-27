import Foundation
import ReflectorKit
import UserNotifications

/// Whether macOS lets the app show notifications. The user decides that, once when macOS
/// asks and later in System Settings, and a banner that is left unanswered counts as a no.
nonisolated enum NotificationPermission: Sendable {
    case undecided, allowed, denied
}

/// What a prompt's notification lets the user do where it appears. macOS shows one action as
/// a button of its own and puts two under a menu named Options: an app has no say in that.
nonisolated enum PromptActions: String, Sendable, CaseIterable {
    /// Allow and Deny, both, under Options.
    case allowAndDeny
    /// Allow alone, as a button. Denying is done in the app, or by letting the prompt run out.
    case allowOnly
}

/// The two kinds of thing the app tells of that ask for no answer.
nonisolated enum NoticeKind: String, Sendable, CaseIterable {
    case unknownKeys, refusals
}

/// How the user wants to be told of one kind of them.
nonisolated struct NoticeChoices: Hashable, Sendable {
    /// As a notification of macOS's.
    var notifies = true
    /// In the app's panel, over other windows.
    var inPanel = false
    /// As a Live Activity, by the menu bar.
    var asLiveActivity = false
    /// How long the Live Activity stays, in seconds. Zero is until it is dismissed.
    var liveActivitySeconds = 30

    static let lifetimes = [10, 30, 60, 300, 0]
}

/// What a notification says of something that asks for no answer: a key nobody knows, a
/// request the rules refused.
nonisolated struct Notice: Hashable, Sendable {
    var title: String
    var subtitle: String
    var body: String
    /// The picture that goes with it where there is room for one.
    var symbol = "bell"
    /// The reflector it is of, where there is more than one. The body says it too.
    var reflector: String?

    /// The name of an unknown key's notification, and of a refused request's. The reflector
    /// names its prompts, keys and refusals each in their own way, and a notification has
    /// one name among them all. `Reflector.name(of:)` makes it one among all reflectors.
    static func name(ofUnknownKey id: String) -> String { "key/" + id }
    static func name(ofRefusal id: String) -> String { "refusal/" + id }
}

/// What tells the user of a prompt outside the app's windows.
nonisolated protocol PromptNotifying: Sendable {
    /// Has macOS ask the user, if it hasn't yet, and says when there is an answer to read.
    func requestAuthorization(then done: @escaping @Sendable () -> Void)
    func permission() async -> NotificationPermission
    /// - Parameter reflector: the name of the reflector it is of, where there is more than one.
    func post(id: String, prompt: Prompt, of reflector: String?, offering actions: PromptActions)
    /// Shows a notification with nothing to answer. A click on it opens the app.
    func post(id: String, notice: Notice)
    /// Takes a prompt's notification away once the prompt is closed.
    func withdraw(id: String)
    /// Takes back every notification of the app's there is, whoever's run of it they are from.
    func withdrawAll()
}

/// What the notifier needs of the system's notifications, so that a test can stand in for them.
nonisolated protocol NotificationDelivering {
    func handOver(to delegate: any UNUserNotificationCenterDelegate)
    func offer(_ categories: Set<UNNotificationCategory>)
    func askToNotify(then done: @escaping @Sendable () -> Void)
    func permission() async -> NotificationPermission
    /// Shows the notification, and says so when it couldn't.
    func deliver(_ request: UNNotificationRequest, onFailure: @escaping @Sendable (String) -> Void)
    func takeBack(_ identifiers: [String])
    func takeBackAll()
}

extension UNUserNotificationCenter: NotificationDelivering {
    nonisolated func handOver(to delegate: any UNUserNotificationCenterDelegate) { self.delegate = delegate }
    nonisolated func offer(_ categories: Set<UNNotificationCategory>) { setNotificationCategories(categories) }
    nonisolated func askToNotify(then done: @escaping @Sendable () -> Void) {
        requestAuthorization(options: [.alert, .sound]) { _, _ in done() }
    }

    nonisolated func permission() async -> NotificationPermission {
        switch await notificationSettings().authorizationStatus {
        case .notDetermined: .undecided
        case .denied: .denied
        default: .allowed
        }
    }

    nonisolated func deliver(_ request: UNNotificationRequest, onFailure: @escaping @Sendable (String) -> Void) {
        add(request) { error in
            if let error { onFailure(error.localizedDescription) }
        }
    }

    nonisolated func takeBack(_ identifiers: [String]) {
        removeDeliveredNotifications(withIdentifiers: identifiers)
        removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    nonisolated func takeBackAll() {
        removeAllDeliveredNotifications()
        removeAllPendingNotificationRequests()
    }
}

/// Shows a prompt as a notification that can be answered where it appears.
nonisolated final class PromptNotifier: NSObject, PromptNotifying, UNUserNotificationCenterDelegate, @unchecked Sendable
{
    static let category = "prompt"
    static let categoryToAllowOnly = "prompt.allow"
    static let categoryOfNotices = "notice"
    static let allow = "allow"
    static let deny = "deny"
    /// A prompt is shown also while the app is in front: its window may be on another pane.
    static let presentation: UNNotificationPresentationOptions = [.banner, .sound]

    private let onAnswer: @Sendable (String, PromptAnswer) -> Void
    private let onFailure: @Sendable (String) -> Void
    private let onOpen: @Sendable (String) -> Void
    private let center: any NotificationDelivering

    /// - Parameters:
    ///   - onAnswer: what to do with an answer made in a notification.
    ///   - onFailure: what to do when a notification couldn't be shown, with the reason.
    ///   - onOpen: what to do when a notification itself is clicked, with its name.
    init(
        center: any NotificationDelivering = UNUserNotificationCenter.current(),
        onAnswer: @escaping @Sendable (String, PromptAnswer) -> Void,
        onFailure: @escaping @Sendable (String) -> Void = { _ in },
        onOpen: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.center = center
        self.onAnswer = onAnswer
        self.onFailure = onFailure
        self.onOpen = onOpen
        super.init()
        center.handOver(to: self)
        center.offer([
            UNNotificationCategory(
                identifier: Self.category,
                actions: [
                    UNNotificationAction(identifier: Self.allow, title: String(localized: "Allow")),
                    UNNotificationAction(
                        identifier: Self.deny, title: String(localized: "Deny"), options: .destructive),
                ],
                intentIdentifiers: []),
            UNNotificationCategory(
                identifier: Self.categoryToAllowOnly,
                actions: [UNNotificationAction(identifier: Self.allow, title: String(localized: "Allow"))],
                intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.categoryOfNotices, actions: [], intentIdentifiers: []),
        ])
    }

    func requestAuthorization(then done: @escaping @Sendable () -> Void) {
        center.askToNotify(then: done)
    }

    func permission() async -> NotificationPermission {
        await center.permission()
    }

    func post(id: String, prompt: Prompt, of reflector: String?, offering actions: PromptActions) {
        center.deliver(
            UNNotificationRequest(
                identifier: id, content: Self.content(for: prompt, of: reflector, offering: actions), trigger: nil),
            onFailure: onFailure)
    }

    func post(id: String, notice: Notice) {
        center.deliver(
            UNNotificationRequest(identifier: id, content: Self.content(for: notice), trigger: nil),
            onFailure: onFailure)
    }

    func withdraw(id: String) {
        center.takeBack([id])
    }

    /// What a notice's notification says. Nothing waits on it, so it doesn't break through
    /// a Focus the way a prompt's does.
    static func content(for notice: Notice) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.subtitle = notice.subtitle
        content.body = notice.body
        content.categoryIdentifier = categoryOfNotices
        content.threadIdentifier = notice.reflector ?? ""
        content.sound = .default
        return content
    }

    func withdrawAll() {
        center.takeBackAll()
    }

    /// What a prompt's notification says.
    static func content(
        for prompt: Prompt, of reflector: String? = nil, offering actions: PromptActions = .allowAndDeny
    ) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "\(prompt.identity) wants to \(prompt.service.verb)")
        content.subtitle = prompt.repository
        let from = String(localized: "From \(prompt.peer)")
        content.body = reflector.map { "\($0) · \(from)" } ?? from
        // Notification Center stacks those of one reflector together.
        content.threadIdentifier = reflector ?? ""
        content.categoryIdentifier = actions == .allowOnly ? categoryToAllowOnly : category
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        return content
    }

    /// What the user did with a notification. Anything but a prompt's two buttons answers
    /// nothing; a click on the notification itself opens the app at what it is about.
    func received(action: String, onNotification id: String) {
        switch action {
        case Self.allow: onAnswer(id, .allow)
        case Self.deny: onAnswer(id, .deny)
        case UNNotificationDefaultActionIdentifier: onOpen(id)
        default: break
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        received(action: response.actionIdentifier, onNotification: response.notification.request.identifier)
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        Self.presentation
    }
}
