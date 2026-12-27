import ReflectorKit
import SwiftUI

/// What the access rules refused of late, for someone to decide whether a rule should allow
/// it. The reflector keeps these from 0.2 on.
struct RefusalsView: View {
    @Environment(Reflector.self) private var reflector
    /// The names of the lists of upstream credentials, for a rule to log in with one.
    var credentials: [String]

    var body: some View {
        PaneScaffold(
            title: "Access Refusals",
            isEmpty: reflector.accessRefusals.isEmpty,
            emptyTitle: "No access refusals",
            emptySymbol: "nosign",
            emptyText:
                "Requests that are rejected because no access rule allows them show up here.",
            note:
                "Requests that were rejected because no access rule allows them. To let one through, add or change a rule."
        ) {
            List(reflector.accessRefusals) { refusal in
                RefusalRow(id: refusal.id, refusal: refusal.value, credentials: credentials)
            }
            // A row that comes to a list already on screen is drawn a line high, the rest of
            // it cut off. With a new set of rows the list is made again, and measures them.
            .id(reflector.accessRefusals.map(\.id))
        }
    }
}

struct RefusalRow: View {
    @Environment(Reflector.self) private var reflector
    var id: String
    var refusal: AccessRefusal
    var credentials: [String]
    @State private var isAllowing = false

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(refusal.repository)
                    .font(.body.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                HStack(spacing: 6) {
                    Tag(verbatim: refusal.identity)
                    Text("\(Text(Self.what(refusal)).foregroundStyle(.red)): \(Self.why(refusal))")
                        .lineLimit(1)
                }
                .font(.callout)
                Text(
                    "Refused \(refusal.attempts) times, last from \(refusal.lastPeer), \(refusal.lastSeen.asDate, style: .relative) ago"
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer()
            Button("Allow…") { isAllowing = true }
                .popover(isPresented: $isAllowing, arrowEdge: .bottom) {
                    AllowPopover(refusal: refusal, credentials: credentials)
                }
            Menu {
                Button("Copy Repository") { Pasteboard.copy(refusal.repository) }
                Divider()
                Button("Forget", role: .destructive) { reflector.forget(accessRefusal: id) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.vertical, 4)
    }

    /// What was refused, to begin the line with.
    static func what(_ refusal: AccessRefusal) -> String {
        switch (refusal.read, refusal.write) {
        case (true, true): String(localized: "Fetch and push refused")
        case (false, true): String(localized: "Push refused")
        case (true, false): String(localized: "Fetch refused")
        case (false, false): String(localized: "Refused")
        }
    }

    /// Why, to end the line with. A rule that doesn't allow a push is one that allows a
    /// fetch, and the other way round. A reason this app doesn't know shows as the
    /// reflector wrote it.
    static func why(_ refusal: AccessRefusal) -> String {
        switch refusal.reason {
        case .unknownRepository: String(localized: "no rule for this repository")
        case .notAllowed:
            switch (refusal.read, refusal.write) {
            case (false, true): String(localized: "its rule allows fetching only")
            case (true, false): String(localized: "its rule allows pushing only")
            default: String(localized: "its rule doesn't allow this")
            }
        default: refusal.reason.rawValue
        }
    }
}

/// The reflector runs from its configuration and the API changes none of it, so what was
/// refused gets allowed through `git-reflector repositories`. This writes the command: a new
/// rule where no rule names the identity for the repository, and the way to the rule that
/// decides where one does and doesn't allow what was asked.
struct AllowPopover: View {
    var refusal: AccessRefusal
    var credentials: [String]
    @State private var credential = ""
    @State private var push: Bool
    @State private var copied = false

    init(refusal: AccessRefusal, credentials: [String]) {
        self.refusal = refusal
        self.credentials = credentials
        _push = State(initialValue: refusal.write)
        _credential = State(initialValue: credentials.count == 1 ? credentials[0] : "")
    }

    private var addsRule: Bool { refusal.reason != .notAllowed }

    private var command: String {
        if addsRule {
            Shell.allowCommand(
                identity: refusal.identity, repository: refusal.repository,
                credential: credential.isEmpty ? "NAME" : credential, push: push)
        } else {
            Shell.decidingRuleCommand(identity: refusal.identity, repository: refusal.repository)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(addsRule ? "Add a rule that allows this" : "Change its rule")
                .font(.headline)
            if addsRule {
                HStack {
                    TextField("Upstream credential", text: $credential)
                        .textFieldStyle(.roundedBorder)
                    if !credentials.isEmpty {
                        Menu("Existing") {
                            ForEach(credentials, id: \.self) { name in
                                Button(name) { credential = name }
                            }
                        }
                        .fixedSize()
                    }
                }
                Toggle("Let it push too", isOn: $push)
                Text(
                    "Run this where the reflector's configuration is. The rule goes after the others, and the reflector picks the change up without a restart."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(
                    "A rule names this identity for the repository and doesn't allow what was asked. This shows that rule, where the reflector's configuration is; `git-reflector repositories replace` then changes it."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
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
                .disabled(addsRule && credential.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding()
        .frame(width: 440)
        .onChange(of: credential) { copied = false }
        .onChange(of: push) { copied = false }
    }
}
