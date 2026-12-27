import AppKit
import ReflectorKit
import SwiftUI
import UniformTypeIdentifiers

// The settings the reflector runs by. The API shows them and changes none: what is to change
// goes into the configuration file, which these panes lead to.

/// The configuration file the settings are read from, with a way to get to it.
struct ConfigFileBar: View {
    @Environment(AppModel.self) private var model
    @Environment(Reflector.self) private var reflector
    var settings: ReflectorSettings

    var body: some View {
        if !settings.configFile.isEmpty {
            HStack {
                Image(systemName: "doc.text")
                // On another machine, the file is named as scp names it.
                Text(reflector.remote.map { "\($0.destination):\(settings.configFile)" } ?? settings.configFile)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.head)
                    .textSelection(.enabled)
                Spacer()
                if reflector.remote == nil {
                    Button("Open in Editor") { model.openInEditor(settings.configFile) }
                        .help("Which editor is in Settings")
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: settings.configFile)])
                    }
                }
            }
            .controlSize(.small)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(.bar)
        }
    }
}

extension View {
    func configFileBar(_ settings: ReflectorSettings) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) { ConfigFileBar(settings: settings) }
    }
}

struct KeyLine: View {
    var key: String

    var body: some View {
        let parts = PublicKeyParts(key)
        HStack(spacing: 6) {
            Tag(verbatim: parts.type)
            Text(parts.comment.isEmpty ? key : parts.comment)
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button {
                Pasteboard.copy(key)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy the public key")
            .accessibilityLabel("Copy the public key")
        }
    }
}

struct IdentitiesView: View {
    var settings: ReflectorSettings

    var body: some View {
        PaneScaffold(
            title: "Identities",
            isEmpty: settings.identities.isEmpty,
            emptyTitle: "No identities",
            emptySymbol: "person.2",
            emptyText: "An identity is a name with the public keys of whoever logs in as it."
        ) {
            List {
                ForEach(settings.identities.sorted { $0.key < $1.key }, id: \.key) { name, keys in
                    let rules = settings.repositories.filter { $0.identities.contains(name) }.count
                    Section {
                        ForEach(keys, id: \.self) { KeyLine(key: $0) }
                    } header: {
                        HStack {
                            Text(name).font(.headline).foregroundStyle(.primary)
                            Spacer()
                            Text("\(rules) rules")
                        }
                    }
                }
            }
        }
        .configFileBar(settings)
    }
}

struct RulesView: View {
    var settings: ReflectorSettings

    var body: some View {
        PaneScaffold(
            title: "Access Rules",
            isEmpty: settings.repositories.isEmpty,
            emptyTitle: "No access rules",
            emptySymbol: "checklist",
            emptyText: "Nothing is allowed unless a rule allows it."
        ) {
            List {
                Section {
                    ForEach(Array(settings.repositories.enumerated()), id: \.offset) { index, rule in
                        RuleRow(index: index, rule: rule)
                    }
                } footer: {
                    Text("The first rule that names the identity and the repository decides.")
                }
            }
        }
        .configFileBar(settings)
    }
}

struct RuleRow: View {
    var index: Int
    var rule: RepositoryRule

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(index + 1)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 22, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(rule.urls, id: \.self) { url in
                    Text(url).font(.body.monospaced())
                }
                HStack(spacing: 4) {
                    ForEach(rule.identities, id: \.self) { Tag(verbatim: $0, color: .accentColor) }
                    Tag(rule.fetch ? "fetch" : "no fetch", color: rule.fetch ? .blue : .secondary)
                    if rule.push.isEmpty {
                        Tag("no push")
                    } else {
                        Tag("push", color: .orange)
                    }
                    if rule.confirm { Tag("asks first", color: .purple) }
                }
                if !rule.push.isEmpty {
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
                        ForEach(Array(rule.push.enumerated()), id: \.offset) { _, push in
                            GridRow {
                                Text(push.refs.joined(separator: "  "))
                                    .font(.callout.monospaced())
                                Text(push.allowance)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Text("Logs in upstream with \(rule.upstreamCredential)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

struct RewritesView: View {
    var settings: ReflectorSettings

    var body: some View {
        PaneScaffold(
            title: "Rewrites",
            isEmpty: settings.rewrites.isEmpty,
            emptyTitle: "No rewrites",
            emptySymbol: "arrow.triangle.swap",
            emptyText: "A rewrite leads from the path a client asks for to an upstream repository."
        ) {
            List {
                Section {
                    ForEach(Array(settings.rewrites.enumerated()), id: \.offset) { _, rewrite in
                        HStack {
                            Text(rewrite.path)
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            Text(rewrite.url)
                        }
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                    }
                } footer: {
                    Text("The first rewrite whose path matches decides.")
                }
            }
        }
        .configFileBar(settings)
    }
}

struct UpstreamsView: View {
    var settings: ReflectorSettings

    var body: some View {
        PaneScaffold(
            title: "Upstreams",
            isEmpty: settings.hosts.isEmpty && settings.upstreamCredentials.isEmpty
                && settings.upstreamPaths.isEmpty,
            emptyTitle: "No upstreams",
            emptySymbol: "server.rack",
            emptyText: "The hosts the reflector connects to, and what it logs in to them with."
        ) {
            List {
                ForEach(settings.hosts.sorted { $0.key < $1.key }, id: \.key) { name, host in
                    let keys = host.keys
                    Section {
                        if keys.isEmpty {
                            Text("No pinned keys: checked against known_hosts")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(keys, id: \.self) { KeyLine(key: $0) }
                    } header: {
                        Text("Host \(name)")
                    }
                }
                if !settings.upstreamCredentials.isEmpty {
                    Section("Credentials") {
                        ForEach(settings.upstreamCredentials.sorted { $0.key < $1.key }, id: \.key) {
                            name, credentials in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(name).font(.headline)
                                ForEach(Array(credentials.enumerated()), id: \.offset) { index, credential in
                                    Text("\(index + 1). \(credential.summary)")
                                        .font(.callout.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                        }
                    }
                }
                if !settings.upstreamPaths.isEmpty {
                    Section("How paths are treated") {
                        ForEach(Array(settings.upstreamPaths.enumerated()), id: \.offset) { _, paths in
                            HStack(spacing: 6) {
                                Text(paths.url).font(.body.monospaced())
                                Spacer()
                                Tag(verbatim: paths.mode)
                                if paths.case == "sensitive" { Tag("case-sensitive") }
                                if paths.gitSuffix == "significant" { Tag(".git counts") }
                            }
                        }
                    }
                }
            }
        }
        .configFileBar(settings)
    }
}
