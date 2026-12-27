import AppKit
import ReflectorKit
import SwiftUI

extension UInt64 {
    /// Seconds of Unix time, as a date.
    var asDate: Date { Date(timeIntervalSince1970: TimeInterval(self)) }

    var asByteCount: String {
        Int64(clamping: self).formatted(.byteCount(style: .binary))
    }
}

extension GitService {
    var symbol: String {
        switch self {
        case .receivePack: "arrow.up.circle.fill"
        case .uploadArchive: "archivebox.circle.fill"
        default: "arrow.down.circle.fill"
        }
    }

    var tint: Color {
        self == .receivePack ? .orange : .blue
    }
}

extension Ending {
    var summary: String {
        switch self {
        case .finished(let status):
            status == 0 ? String(localized: "Finished") : String(localized: "Exited with status \(status)")
        case .denied(let reason): String(localized: "Denied: \(reason)")
        case .failed(let reason): String(localized: "Failed: \(reason)")
        case .terminated: String(localized: "Terminated")
        case .other(let outcome): outcome
        }
    }

    var isSuccess: Bool { self == .finished(exitStatus: 0) }
}

extension Credential {
    var summary: String {
        switch self {
        case .agent("*"): String(localized: "any key in the SSH agent")
        case .agent(let fingerprint): String(localized: "agent key \(fingerprint)")
        case .keyFile(let path, let env):
            env.map { String(localized: "key file \(path) (passphrase in $\($0))") }
                ?? String(localized: "key file \(path)")
        }
    }
}

extension PushRule {
    /// What a push may do to the refs, in words.
    var allowance: String {
        let allowed = [
            (create, String(localized: "create")), (update, String(localized: "move")),
            (delete, String(localized: "delete")),
        ]
        .filter(\.0).map(\.1)
        switch allowed.count {
        case 3: return String(localized: "anything")
        case 0: return String(localized: "nothing")
        default: return String(localized: "\(allowed.formatted(.list(type: .and, width: .narrow))) only")
        }
    }
}

/// An SSH public key in OpenSSH form, taken apart for showing.
struct PublicKeyParts {
    var type: String
    var comment: String

    init(_ key: String) {
        let parts = key.split(separator: " ", maxSplits: 2).map(String.init)
        type = parts.first ?? ""
        comment = parts.count > 2 ? parts[2] : ""
    }
}

enum Pasteboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

enum Shell {
    /// The text as one word of a shell command.
    nonisolated static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The command that gives a public key to an identity, in the reflector's configuration.
    static func addKeyCommand(identity: String, key: String) -> String {
        "printf '%s\\n' \(quote(key)) | git-reflector identities add \(quote(identity)) -"
    }

    /// The command that adds a rule to the reflector's configuration, at the end of the
    /// rules: one that lets an identity use a repository, logging in upstream with a list of
    /// credentials, and push to it too if that is wanted.
    static func allowCommand(identity: String, repository: String, credential: String, push: Bool) -> String {
        func json(_ text: String) -> String {
            let data = try? JSONSerialization.data(
                withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes])
            return data.flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        }
        var rule = "{\"identities\":[\(json(identity))],\"url\":\(json(repository))"
        rule += ",\"upstream_credential\":\(json(credential))"
        if push { rule += ",\"push\":true" }
        rule += "}"
        return "git-reflector repositories insert --json \(quote(rule))"
    }

    /// The command that shows the rule that decides what an identity may do with a repository.
    static func decidingRuleCommand(identity: String, repository: String) -> String {
        "git-reflector repositories show --deciding \(quote(identity)) \(quote(repository))"
    }
}

/// A small rounded label.
struct Tag: View {
    var text: Text
    var color: Color = .secondary

    init(_ text: LocalizedStringKey, color: Color = .secondary) {
        self.text = Text(text)
        self.color = color
    }

    /// For what is the reflector's word, not the app's: a name, a mode, a type of key.
    init(verbatim text: String, color: Color = .secondary) {
        self.text = Text(verbatim: text)
        self.color = color
    }

    var body: some View {
        text
            .font(.caption)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}
