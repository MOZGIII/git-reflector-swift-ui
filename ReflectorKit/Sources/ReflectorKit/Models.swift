import Foundation

// The types of git-reflector's control API, as `api/control.openapi.json` describes them.
// Times are seconds of Unix time. Names (of transfers, prompts, unknown keys) are opaque.

/// A git service, as the program git runs for it. Kept as a string so that a service this
/// client doesn't know still decodes.
public struct GitService: RawRepresentable, Decodable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let uploadPack = GitService(rawValue: "git-upload-pack")
    public static let uploadArchive = GitService(rawValue: "git-upload-archive")
    public static let receivePack = GitService(rawValue: "git-receive-pack")

    /// What a person calls it.
    public var verb: String {
        switch self {
        case .uploadPack: "fetch"
        case .uploadArchive: "archive"
        case .receivePack: "push"
        default: rawValue
        }
    }
}

public struct RelayedBytes: Decodable, Hashable, Sendable {
    public var toUpstream: UInt64
    public var toClient: UInt64

    public init(toUpstream: UInt64 = 0, toClient: UInt64 = 0) {
        self.toUpstream = toUpstream
        self.toClient = toClient
    }

    enum CodingKeys: String, CodingKey {
        case toUpstream = "bytes_to_upstream"
        case toClient = "bytes_to_client"
    }
}

/// A request the policy allowed, while the reflector relays it.
public struct Transfer: Decodable, Hashable, Sendable {
    public var identity: String
    public var peer: String
    public var service: GitService
    public var repository: String
    public var startedAt: UInt64
    public var relayed: RelayedBytes

    enum CodingKeys: String, CodingKey {
        case identity, peer, service, repository, relayed
        case startedAt = "started_at"
    }
}

/// How a transfer ended.
public enum Ending: Decodable, Hashable, Sendable {
    case finished(exitStatus: UInt32)
    case denied(reason: String)
    case failed(reason: String)
    case terminated
    case other(String)

    enum CodingKeys: String, CodingKey {
        case outcome, reason
        case exitStatus = "exit_status"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let outcome = try c.decode(String.self, forKey: .outcome)
        switch outcome {
        case "finished": self = .finished(exitStatus: try c.decode(UInt32.self, forKey: .exitStatus))
        case "denied": self = .denied(reason: try c.decode(String.self, forKey: .reason))
        case "failed": self = .failed(reason: try c.decode(String.self, forKey: .reason))
        case "terminated": self = .terminated
        default: self = .other(outcome)
        }
    }
}

/// A request that a rule allows if someone confirms it, while it waits for the answer.
public struct Prompt: Decodable, Hashable, Sendable {
    public var identity: String
    public var peer: String
    public var service: GitService
    public var repository: String
    public var askedAt: UInt64
    public var expiresAt: UInt64
    public var seen: Bool

    enum CodingKeys: String, CodingKey {
        case identity, peer, service, repository, seen
        case askedAt = "asked_at"
        case expiresAt = "expires_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        identity = try c.decode(String.self, forKey: .identity)
        peer = try c.decode(String.self, forKey: .peer)
        service = try c.decode(GitService.self, forKey: .service)
        repository = try c.decode(String.self, forKey: .repository)
        askedAt = try c.decode(UInt64.self, forKey: .askedAt)
        expiresAt = try c.decode(UInt64.self, forKey: .expiresAt)
        seen = try c.decodeIfPresent(Bool.self, forKey: .seen) ?? false
    }
}

public enum PromptAnswer: String, Sendable {
    case allow, deny
}

/// What became of a prompt: `allowed`, `denied`, `unanswered`, `unseen` or `withdrawn`.
public struct PromptOutcome: RawRepresentable, Decodable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

/// A key a client offered that belongs to no identity.
public struct UnknownKey: Decodable, Hashable, Sendable {
    public var key: String
    public var fingerprint: String
    public var attempts: UInt64
    public var firstSeen: UInt64
    public var lastSeen: UInt64
    public var lastPeer: String
    public var lastUser: String

    enum CodingKeys: String, CodingKey {
        case key, fingerprint, attempts
        case firstSeen = "first_seen"
        case lastSeen = "last_seen"
        case lastPeer = "last_peer"
        case lastUser = "last_user"
    }
}

/// Why the access rules refused a request. A reason this client doesn't know is kept as
/// the reflector wrote it.
public struct AccessRefusalReason: RawRepresentable, Decodable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// No access rule names the identity for the repository.
    public static let unknownRepository = AccessRefusalReason(rawValue: "unknown_repository")
    /// The rule that decides doesn't allow what was asked: a push where it allows fetching
    /// only, or a fetch where it allows pushing only.
    public static let notAllowed = AccessRefusalReason(rawValue: "not_allowed")
}

/// What the access rules refused an identity at a repository, however many times it asked.
public struct AccessRefusal: Decodable, Hashable, Sendable {
    public var identity: String
    /// The upstream repository, as the policy spells it: what a rule that allows it names.
    public var repository: String
    public var reason: AccessRefusalReason
    /// Whether a fetch was among what was refused.
    public var read: Bool
    /// Whether a push was among what was refused.
    public var write: Bool
    public var attempts: UInt64
    public var firstSeen: UInt64
    public var lastSeen: UInt64
    public var lastPeer: String

    enum CodingKeys: String, CodingKey {
        case identity, repository, reason, read, write, attempts
        case firstSeen = "first_seen"
        case lastSeen = "last_seen"
        case lastPeer = "last_peer"
    }
}

// MARK: - Settings

/// Refs, and what a push may do to them.
public struct PushRule: Decodable, Hashable, Sendable {
    public var refs: [String]
    public var create: Bool
    public var update: Bool
    public var delete: Bool
}

/// An access rule: who may use which repositories how.
public struct RepositoryRule: Decodable, Hashable, Sendable {
    public var identities: [String]
    public var urls: [String]
    public var upstreamCredential: String
    public var fetch: Bool
    public var push: [PushRule]
    public var confirm: Bool

    enum CodingKeys: String, CodingKey {
        case identities, urls, fetch, push, confirm
        case upstreamCredential = "upstream_credential"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        identities = try c.decode([String].self, forKey: .identities)
        urls = try c.decode([String].self, forKey: .urls)
        upstreamCredential = try c.decode(String.self, forKey: .upstreamCredential)
        fetch = try c.decode(Bool.self, forKey: .fetch)
        push = try c.decodeIfPresent([PushRule].self, forKey: .push) ?? []
        confirm = try c.decodeIfPresent(Bool.self, forKey: .confirm) ?? false
    }
}

public struct Rewrite: Decodable, Hashable, Sendable {
    public var path: String
    public var url: String
}

public struct UpstreamHost: Decodable, Hashable, Sendable {
    public var keys: [String]

    enum CodingKeys: String, CodingKey { case keys }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keys = try c.decodeIfPresent([String].self, forKey: .keys) ?? []
    }
}

/// One way the reflector logs in to an upstream. It names the key, and holds none.
public enum Credential: Decodable, Hashable, Sendable {
    /// A key the SSH agent holds: `*` for any, or a `SHA256:` fingerprint.
    case agent(String)
    case keyFile(path: String, passphraseEnv: String?)

    enum CodingKeys: String, CodingKey {
        case agent
        case keyFile = "key_file"
        case passphraseEnv = "passphrase_env"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let agent = try c.decodeIfPresent(String.self, forKey: .agent) {
            self = .agent(agent)
        } else {
            self = .keyFile(
                path: try c.decode(String.self, forKey: .keyFile),
                passphraseEnv: try c.decodeIfPresent(String.self, forKey: .passphraseEnv))
        }
    }
}

/// What kind of upstream some repositories are on, and with it how their paths are treated.
public struct UpstreamPaths: Decodable, Hashable, Sendable {
    public var url: String
    /// `forge` or `filesystem`.
    public var mode: String
    /// `sensitive` or `insensitive`; insensitive if absent.
    public var `case`: String?
    /// `significant` or `ignored`; ignored if absent.
    public var gitSuffix: String?

    enum CodingKeys: String, CodingKey {
        case url, mode
        case `case`
        case gitSuffix = "git_suffix"
    }
}

/// The settings the reflector runs from, as it made them of its configuration.
public struct ReflectorSettings: Decodable, Hashable, Sendable {
    public var configFile: String
    public var identities: [String: [String]]
    public var repositories: [RepositoryRule]
    public var rewrites: [Rewrite]
    public var hosts: [String: UpstreamHost]
    public var upstreamCredentials: [String: [Credential]]
    public var upstreamPaths: [UpstreamPaths]

    public init() {
        configFile = ""
        identities = [:]
        repositories = []
        rewrites = []
        hosts = [:]
        upstreamCredentials = [:]
        upstreamPaths = []
    }

    enum CodingKeys: String, CodingKey {
        case identities, repositories, rewrites, hosts
        case configFile = "config_file"
        case upstreamCredentials = "upstream_credentials"
        case upstreamPaths = "upstream_paths"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        configFile = try c.decodeIfPresent(String.self, forKey: .configFile) ?? ""
        identities = try c.decode([String: [String]].self, forKey: .identities)
        repositories = try c.decode([RepositoryRule].self, forKey: .repositories)
        rewrites = try c.decodeIfPresent([Rewrite].self, forKey: .rewrites) ?? []
        hosts = try c.decodeIfPresent([String: UpstreamHost].self, forKey: .hosts) ?? [:]
        upstreamCredentials =
            try c.decodeIfPresent([String: [Credential]].self, forKey: .upstreamCredentials) ?? [:]
        upstreamPaths = try c.decodeIfPresent([UpstreamPaths].self, forKey: .upstreamPaths) ?? []
    }
}

// MARK: - State

/// The reflector's state.
public struct ReflectorState: Decodable, Hashable, Sendable {
    public var transfers: [String: Transfer]
    public var prompts: [String: Prompt]
    public var unknownKeys: [String: UnknownKey]
    /// The requests the access rules refused of late. A reflector before 0.2 has none to say.
    public var accessRefusals: [String: AccessRefusal]
    public var settings: ReflectorSettings

    enum CodingKeys: String, CodingKey {
        case transfers, prompts, settings
        case unknownKeys = "unknown_keys"
        case accessRefusals = "access_refusals"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        transfers = try c.decode([String: Transfer].self, forKey: .transfers)
        prompts = try c.decodeIfPresent([String: Prompt].self, forKey: .prompts) ?? [:]
        unknownKeys = try c.decodeIfPresent([String: UnknownKey].self, forKey: .unknownKeys) ?? [:]
        accessRefusals = try c.decodeIfPresent([String: AccessRefusal].self, forKey: .accessRefusals) ?? [:]
        settings = try c.decodeIfPresent(ReflectorSettings.self, forKey: .settings) ?? ReflectorSettings()
    }
}

/// The whole state at one revision.
public struct Snapshot: Decodable, Hashable, Sendable {
    /// Names one run of the reflector.
    public var instance: String
    public var revision: UInt64
    public var state: ReflectorState
}

/// A change to the state.
public enum Change: Hashable, Sendable {
    case transferStarted(id: String, Transfer)
    case transferProgressed(id: String, RelayedBytes)
    case transferEnded(id: String, RelayedBytes, Ending)
    case settingsChanged(ReflectorSettings)
    case unknownKeySeen(id: String, UnknownKey)
    case unknownKeyForgotten(id: String)
    case accessRefusalSeen(id: String, AccessRefusal)
    case accessRefusalForgotten(id: String)
    case promptOpened(id: String, Prompt)
    case promptSeen(id: String)
    case promptClosed(id: String, PromptOutcome)
    /// A kind of change this client doesn't know. It still counts as a revision.
    case unknown(type: String)
}

/// One message of the stream: a snapshot first, and then the changes after it.
public enum Message: Decodable, Hashable, Sendable {
    case snapshot(Snapshot)
    case change(Change, revision: UInt64)

    enum CodingKeys: String, CodingKey {
        case type, revision, id, transfer, relayed, settings, prompt, outcome, ending
        case unknownKey = "unknown_key"
        case accessRefusal = "access_refusal"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        if type == "snapshot" {
            self = .snapshot(try Snapshot(from: decoder))
            return
        }
        let revision = try c.decode(UInt64.self, forKey: .revision)
        func id() throws -> String { try c.decode(String.self, forKey: .id) }
        let change: Change
        switch type {
        case "transfer_started":
            change = .transferStarted(id: try id(), try c.decode(Transfer.self, forKey: .transfer))
        case "transfer_progressed":
            change = .transferProgressed(
                id: try id(), try c.decode(RelayedBytes.self, forKey: .relayed))
        case "transfer_ended":
            change = .transferEnded(
                id: try id(),
                try c.decode(RelayedBytes.self, forKey: .relayed),
                try c.decode(Ending.self, forKey: .ending))
        case "settings_changed":
            change = .settingsChanged(try c.decode(ReflectorSettings.self, forKey: .settings))
        case "unknown_key_seen":
            change = .unknownKeySeen(
                id: try id(), try c.decode(UnknownKey.self, forKey: .unknownKey))
        case "unknown_key_forgotten":
            change = .unknownKeyForgotten(id: try id())
        case "access_refusal_seen":
            change = .accessRefusalSeen(
                id: try id(), try c.decode(AccessRefusal.self, forKey: .accessRefusal))
        case "access_refusal_forgotten":
            change = .accessRefusalForgotten(id: try id())
        case "prompt_opened":
            change = .promptOpened(id: try id(), try c.decode(Prompt.self, forKey: .prompt))
        case "prompt_seen":
            change = .promptSeen(id: try id())
        case "prompt_closed":
            change = .promptClosed(
                id: try id(), try c.decode(PromptOutcome.self, forKey: .outcome))
        default:
            change = .unknown(type: type)
        }
        self = .change(change, revision: revision)
    }
}

// MARK: - Keeping in step

/// The state a client holds: a snapshot with the changes after it applied in order.
public struct LiveState: Hashable, Sendable {
    public private(set) var instance: String
    public private(set) var revision: UInt64
    public private(set) var state: ReflectorState

    public struct RevisionGap: Error, Equatable {
        public var have: UInt64
        public var got: UInt64
    }

    public init(_ snapshot: Snapshot) {
        instance = snapshot.instance
        revision = snapshot.revision
        state = snapshot.state
    }

    /// Applies the change that takes the state to `newRevision`. A revision that isn't the next
    /// one means changes were missed: the client asks for a new snapshot.
    public mutating func apply(_ change: Change, revision newRevision: UInt64) throws {
        guard newRevision == revision + 1 else {
            throw RevisionGap(have: revision, got: newRevision)
        }
        revision = newRevision
        switch change {
        case .transferStarted(let id, let transfer):
            state.transfers[id] = transfer
        case .transferProgressed(let id, let relayed):
            state.transfers[id]?.relayed = relayed
        case .transferEnded(let id, _, _):
            state.transfers[id] = nil
        case .settingsChanged(let settings):
            state.settings = settings
        case .unknownKeySeen(let id, let key):
            state.unknownKeys[id] = key
        case .unknownKeyForgotten(let id):
            state.unknownKeys[id] = nil
        case .accessRefusalSeen(let id, let refusal):
            state.accessRefusals[id] = refusal
        case .accessRefusalForgotten(let id):
            state.accessRefusals[id] = nil
        case .promptOpened(let id, let prompt):
            state.prompts[id] = prompt
        case .promptSeen(let id):
            state.prompts[id]?.seen = true
        case .promptClosed(let id, _):
            state.prompts[id] = nil
        case .unknown:
            break
        }
    }
}
