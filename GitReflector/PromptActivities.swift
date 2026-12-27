import ActivityKit
import Foundation
import ReflectorKit

/// Why a prompt can't be shown as a Live Activity on this Mac.
nonisolated enum LiveActivityTrouble: Sendable, Equatable {
    /// macOS has Live Activities from apps of the Mac since 27.3.
    case needsNewerSystem
    /// The user has them turned off for the app, in System Settings.
    case turnedOff
}

/// What shows the prompts that wait as Live Activities, by the menu bar.
nonisolated protocol PromptActivityShowing: Sendable {
    var trouble: LiveActivityTrouble? { get }
    /// Shows a prompt, and says so when it couldn't.
    /// - Parameters:
    ///   - reflector: the name of the reflector it is of, where there is more than one.
    ///   - token: what its buttons' answers carry, for the app to know them as its own.
    func show(
        id: String, prompt: Prompt, of reflector: String?, token: String,
        onFailure: @escaping @Sendable (String) -> Void
    )
    /// Shows an unknown key or a refused request, and says so when it couldn't.
    func show(id: String, notice: Notice, token: String, onFailure: @escaping @Sendable (String) -> Void)
    func end(id: String)
    /// Ends every Live Activity of the app's there is, whoever's run of it they are from.
    /// - Returns: what is done once they are gone.
    @discardableResult func endAll() -> Task<Void, Never>
}

/// The Live Activities of macOS.
nonisolated final class PromptLiveActivities: PromptActivityShowing {
    var trouble: LiveActivityTrouble? {
        guard #available(macOS 27.3, *) else { return .needsNewerSystem }
        return ActivityAuthorizationInfo().areActivitiesEnabled ? nil : .turnedOff
    }

    func show(
        id: String, prompt: Prompt, of reflector: String?, token: String,
        onFailure: @escaping @Sendable (String) -> Void
    ) {
        guard #available(macOS 27.3, *) else { return }
        let attributes = PromptActivityAttributes(
            prompt: id, identity: prompt.identity, verb: prompt.service.verb, repository: prompt.repository,
            peer: prompt.peer, reflector: reflector, token: token)
        let expires = Date(timeIntervalSince1970: TimeInterval(prompt.expiresAt))
        do {
            _ = try Activity.request(
                attributes: attributes,
                // Past its time a prompt is refused, so what is shown of it is stale then.
                content: ActivityContent(state: .init(expiresAt: expires), staleDate: expires),
                pushType: nil)
        } catch {
            onFailure(error.localizedDescription)
        }
    }

    func show(id: String, notice: Notice, token: String, onFailure: @escaping @Sendable (String) -> Void) {
        guard #available(macOS 27.3, *) else { return }
        let attributes = NoticeActivityAttributes(
            name: id, symbol: notice.symbol, title: notice.title, subtitle: notice.subtitle, body: notice.body,
            token: token)
        do {
            _ = try Activity.request(
                attributes: attributes, content: ActivityContent(state: .init(shownAt: .now), staleDate: nil),
                pushType: nil)
        } catch {
            onFailure(error.localizedDescription)
        }
    }

    func end(id: String) {
        guard #available(macOS 27.3, *) else { return }
        Task {
            for activity in Activity<PromptActivityAttributes>.activities where activity.attributes.prompt == id {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            for activity in Activity<NoticeActivityAttributes>.activities where activity.attributes.name == id {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    @discardableResult func endAll() -> Task<Void, Never> {
        guard #available(macOS 27.3, *) else { return Task {} }
        // Those there are now: by the time the task runs a new one may be up, and that one stays.
        let prompts = Set(Activity<PromptActivityAttributes>.activities.map(\.id))
        let notices = Set(Activity<NoticeActivityAttributes>.activities.map(\.id))
        return Task {
            for activity in Activity<PromptActivityAttributes>.activities where prompts.contains(activity.id) {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            for activity in Activity<NoticeActivityAttributes>.activities where notices.contains(activity.id) {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}
