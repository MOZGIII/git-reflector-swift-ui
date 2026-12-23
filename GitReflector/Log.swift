import Foundation
import os

/// What the app writes to the log of macOS, for whoever looks into why it did what it did:
///
///     log stream --predicate 'subsystem == "com.github.mozgiii.git-reflector-swift-ui"' --level debug
///
/// What names a repository, an identity or a peer is left private, as macOS has it by default:
/// it shows in a log read on the Mac it was written on, and not in one that is sent on.
nonisolated enum Log {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "git-reflector-swift-ui"

    /// The connection to the reflector: when it is made, when it ends and why.
    static let connection = Logger(subsystem: subsystem, category: "connection")
    /// The prompts: which came, which were answered and how, from where.
    static let prompts = Logger(subsystem: subsystem, category: "prompts")
    /// What tells the user of a prompt: notifications and Live Activities, and macOS's say.
    static let telling = Logger(subsystem: subsystem, category: "telling")
    /// What the user has the app do to the reflector, and to the Mac.
    static let actions = Logger(subsystem: subsystem, category: "actions")
}
