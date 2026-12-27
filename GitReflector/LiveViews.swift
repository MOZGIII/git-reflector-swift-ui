import ReflectorKit
import SwiftUI

// MARK: - Activity

struct ActivityView: View {
    @Environment(Reflector.self) private var reflector

    var body: some View {
        PaneScaffold(
            title: "Activity",
            isEmpty: reflector.transfers.isEmpty && reflector.recent.isEmpty,
            emptyTitle: "Nothing in progress",
            emptySymbol: "arrow.left.arrow.right",
            emptyText: "Fetches and pushes show up here while the reflector relays them."
        ) {
            List {
                if !reflector.transfers.isEmpty {
                    Section("In progress") {
                        ForEach(reflector.transfers) { transfer in
                            TransferRow(transfer: transfer.value) {
                                Button("Terminate", role: .destructive) {
                                    reflector.terminate(transfer: transfer.id)
                                }
                                .help("Cut this transfer off")
                            }
                        }
                    }
                }
                if !reflector.recent.isEmpty {
                    Section("Ended since the app started") {
                        ForEach(reflector.recent) { ended in
                            TransferRow(
                                transfer: ended.transfer, relayed: ended.relayed, ending: ended.ending
                            ) {
                                Text(ended.endedAt, style: .time)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct TransferRow<Trailing: View>: View {
    var transfer: Transfer
    var relayed: RelayedBytes?
    var ending: Ending?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        let relayed = relayed ?? transfer.relayed
        HStack(spacing: 10) {
            Image(systemName: transfer.service.symbol)
                .font(.title2)
                .foregroundStyle(transfer.service.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(transfer.repository)
                    .font(.body.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    Text("\(transfer.identity) · \(transfer.service.verb) · from \(transfer.peer)")
                    if let ending {
                        Text("· \(ending.summary)")
                            .foregroundStyle(ending.isSuccess ? Color.secondary : Color.red)
                    } else {
                        Text("· started \(transfer.startedAt.asDate, style: .relative) ago")
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Label(relayed.toUpstream.asByteCount, systemImage: "arrow.up")
                Label(relayed.toClient.asByteCount, systemImage: "arrow.down")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .help("Sent on to the upstream, and to the client")
            trailing
        }
        .padding(.vertical, 2)
        // The line between rows starts where the first text does, which here is past the symbol.
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }
}

// MARK: - Prompts

struct PromptsView: View {
    @Environment(AppModel.self) private var model
    @Environment(Reflector.self) private var reflector

    var body: some View {
        PaneScaffold(
            title: "Prompts",
            isEmpty: reflector.prompts.isEmpty,
            emptyTitle: "Nothing to confirm",
            emptySymbol: "hand.raised",
            emptyText: model.answersPrompts
                ? "A request that a rule with `confirm = true` allows waits here for an answer."
                : "This app doesn't answer prompts. Turn that on in Settings.",
            note:
                "Requests waiting for you to allow or deny them, because their rule asks for confirmation."
        ) {
            List(reflector.prompts) { prompt in
                PromptRow(id: prompt.id, prompt: prompt.value)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.promptsGoUnnoticed {
                HStack {
                    Label(
                        "macOS has notifications turned off for Git Reflector, so prompts show here only.",
                        systemImage: "bell.slash.fill"
                    )
                    .foregroundStyle(.orange)
                    Spacer()
                    Button("Open Notification Settings…") { model.openNotificationSettings() }
                }
                .controlSize(.small)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(.bar)
            }
        }
        .onAppear { model.checkNotificationPermission() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.checkNotificationPermission()
        }
    }
}

struct PromptRow: View {
    @Environment(Reflector.self) private var reflector
    var id: String
    var prompt: Prompt

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: prompt.service.symbol)
                .font(.title2)
                .foregroundStyle(prompt.service.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(prompt.identity) wants to \(prompt.service.verb)")
                    .font(.headline)
                AskedRepository(repository: prompt.repository)
                    .font(.body.monospaced())
                HStack(spacing: 4) {
                    Text("From \(prompt.peer) · refused in")
                    Text(timerInterval: Date.now...max(Date.now, prompt.expiresAt.asDate))
                        .monospacedDigit()
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Group {
                Button("Deny", role: .destructive) { reflector.click(.deny, onPrompt: id) }
                Button("Allow") { reflector.click(.allow, onPrompt: id) }
                    .buttonStyle(.borderedProminent)
            }
            .disabled(reflector.answered.contains(id))
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Unknown keys

struct UnknownKeysView: View {
    @Environment(Reflector.self) private var reflector
    var identities: [String]

    var body: some View {
        PaneScaffold(
            title: "Unknown Keys",
            isEmpty: reflector.unknownKeys.isEmpty,
            emptyTitle: "No unknown keys",
            emptySymbol: "key",
            emptyText: "Keys that clients offer and that belong to no identity are kept here, the last 32 of them."
        ) {
            SteadyList(items: reflector.unknownKeys) { key, holdStill in
                UnknownKeyRow(id: key.id, key: key.value, identities: identities, holdStill: holdStill)
            }
        }
    }
}

/// A list of things that come and change places by themselves, which holds still while the user
/// has a row's popover open: that goes with its row, and what is typed in it goes too.
struct SteadyList<Value, Row: View>: View {
    var items: [Named<Value>]
    /// Makes a row, given what it calls when its popover opens and closes.
    @ViewBuilder var row: (Named<Value>, _ holdStill: @escaping (Bool) -> Void) -> Row
    /// The rows there were when the popover opened, in their order.
    @State private var held: [String]?

    var body: some View {
        let shown = Self.order(items, as: held)
        List(shown) { item in
            row(item) { held = $0 ? shown.map(\.id) : nil }
        }
        // A row that comes to a list already on screen is drawn a line high, the rest of it cut
        // off. With a new set of rows the list is made again, and measures them.
        .id((held ?? shown.map(\.id)).sorted())
    }

    /// The items with those that are held in the places they had, and the others after them.
    static func order(_ items: [Named<Value>], as held: [String]?) -> [Named<Value>] {
        guard let held else { return items }
        return held.compactMap { id in items.first { $0.id == id } } + items.filter { !held.contains($0.id) }
    }
}

extension View {
    /// Has the list a row is in hold still while the row's popover is open.
    func holdsStill(_ holdStill: @escaping (Bool) -> Void, while isOpen: Bool) -> some View {
        onChange(of: isOpen) { _, isOpen in holdStill(isOpen) }
            .onDisappear { if isOpen { holdStill(false) } }
    }
}

struct UnknownKeyRow: View {
    @Environment(Reflector.self) private var reflector
    var id: String
    var key: UnknownKey
    var identities: [String]
    var holdStill: (Bool) -> Void = { _ in }
    @State private var isAdding = false

    var body: some View {
        let parts = PublicKeyParts(key.key)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(key.fingerprint)
                    .font(.body.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                HStack(spacing: 6) {
                    Tag(verbatim: parts.type)
                    if !parts.comment.isEmpty { Text(parts.comment) }
                }
                .font(.callout)
                Text(
                    "Offered \(key.attempts) times, last as \(key.lastUser) from \(key.lastPeer), \(key.lastSeen.asDate, style: .relative) ago"
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer()
            Button("Add to Identity…") { isAdding = true }
                .popover(isPresented: $isAdding, arrowEdge: .bottom) {
                    AddKeyPopover(key: key.key, identities: identities)
                }
            Menu {
                Button("Copy Public Key") { Pasteboard.copy(key.key) }
                Button("Copy Fingerprint") { Pasteboard.copy(key.fingerprint) }
                Divider()
                Button("Forget", role: .destructive) { reflector.forget(unknownKey: id) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.vertical, 4)
        .holdsStill(holdStill, while: isAdding)
    }
}

/// The reflector runs from its configuration file and the API changes none of it, so a key
/// gets its identity through `git-reflector identities add`. This writes that command.
struct AddKeyPopover: View {
    var key: String
    var identities: [String]
    @State private var identity = ""
    @State private var copied = false

    var body: some View {
        let command = Shell.addKeyCommand(identity: identity.isEmpty ? "NAME" : identity, key: key)
        VStack(alignment: .leading, spacing: 10) {
            Text("Add this key to an identity")
                .font(.headline)
            HStack {
                TextField("Identity", text: $identity)
                    .textFieldStyle(.roundedBorder)
                if !identities.isEmpty {
                    Menu("Existing") {
                        ForEach(identities, id: \.self) { name in
                            Button(name) { identity = name }
                        }
                    }
                    .fixedSize()
                }
            }
            Text(
                "Run this where the reflector's configuration is. The reflector picks the change up without a restart."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            Text(command)
                .font(.caption.monospaced())
                .lineLimit(4)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Spacer()
                Button(copied ? "Copied" : "Copy Command") {
                    Pasteboard.copy(command)
                    copied = true
                }
                .buttonStyle(.borderedProminent)
                .disabled(identity.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding()
        .frame(width: 420)
        .onChange(of: identity) { copied = false }
    }
}
