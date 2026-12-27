import ActivityKit
import Foundation

/// A prompt as a Live Activity shows it. The app and its widget extension both have this: the
/// app starts the activity, the extension draws it.
@available(macOS 27.3, *)
nonisolated struct PromptActivityAttributes: ActivityAttributes {
    /// What changes while the activity is up. Nothing does: a prompt is there until it isn't.
    struct ContentState: Codable, Hashable, Sendable {
        var expiresAt: Date
    }

    /// The app's name for the prompt, which an answer names.
    var prompt: String
    var identity: String
    /// "fetch" or "push".
    var verb: String
    var repository: String
    var peer: String
    /// The name of the reflector it is of, where there is more than one.
    var reflector: String?
    /// What an answer has to carry for the app to take it. See `PromptActivityLink`.
    var token: String
}

/// An unknown key or a refused request as a Live Activity shows it: nothing to answer, a
/// thing to look at in the app or to put away.
@available(macOS 27.3, *)
nonisolated struct NoticeActivityAttributes: ActivityAttributes {
    /// Nothing changes while the activity is up.
    struct ContentState: Codable, Hashable, Sendable {
        var shownAt: Date
    }

    /// The app's name for what this is about, which its buttons name.
    var name: String
    var symbol: String
    var title: String
    var subtitle: String
    var body: String
    /// What a button has to carry for the app to take it. See `PromptActivityLink`.
    var token: String
}

/// The answer a button of the Live Activity gives, as a link the app opens.
///
/// A Live Activity's button can run an App Intent or open a link. macOS runs an app's intents
/// only for an app signed by a team, so the buttons are links: they work however the app is
/// signed. Anything on the Mac can open a link, so an answer counts only with the token the
/// app made up when it started, which only the app and its Live Activities know.
nonisolated enum PromptActivityLink {
    static let scheme = "git-reflector-swift-ui"

    static func url(prompt: String, allows: Bool, token: String) -> URL {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = "answer"
        parts.queryItems = [
            URLQueryItem(name: "prompt", value: prompt),
            URLQueryItem(name: "answer", value: allows ? "allow" : "deny"),
            URLQueryItem(name: "token", value: token),
        ]
        return parts.url!
    }

    /// The link of a button of a notice: one shows it in the app, the other puts it away.
    static func url(notice: String, shows: Bool, token: String) -> URL {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = "notice"
        parts.queryItems = [
            URLQueryItem(name: "name", value: notice),
            URLQueryItem(name: "do", value: shows ? "show" : "dismiss"),
            URLQueryItem(name: "token", value: token),
        ]
        return parts.url!
    }

    /// What a link says to do with a notice, or nothing when it isn't one of those.
    static func notice(in url: URL) -> (name: String, shows: Bool, token: String)? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme == scheme, parts.host == "notice"
        else { return nil }
        func value(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
        guard let name = value("name"), !name.isEmpty, let token = value("token"),
            let what = value("do"), what == "show" || what == "dismiss"
        else { return nil }
        return (name, what == "show", token)
    }

    /// What a link says, or nothing when it isn't an answer.
    static func answer(in url: URL) -> (prompt: String, allows: Bool, token: String)? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme == scheme, parts.host == "answer"
        else { return nil }
        func value(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
        guard let prompt = value("prompt"), !prompt.isEmpty, let token = value("token"),
            let answer = value("answer"), answer == "allow" || answer == "deny"
        else { return nil }
        return (prompt, answer == "allow", token)
    }
}
