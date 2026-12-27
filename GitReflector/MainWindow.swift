import ReflectorKit
import SwiftUI

enum Pane: Hashable {
    case activity, prompts, unknownKeys, refusals, metrics
    case identities, rules, rewrites, upstreams
    case service
}

struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @State private var pane: Pane? = .activity

    var body: some View {
        NavigationSplitView {
            List(selection: $pane) {
                Section("Live") {
                    Label("Activity", systemImage: "arrow.left.arrow.right")
                        .badge(model.transfers.count)
                        .tag(Pane.activity)
                    Label("Prompts", systemImage: "hand.raised")
                        .badge(model.prompts.count)
                        .tag(Pane.prompts)
                    Label("Unknown Keys", systemImage: "key")
                        .badge(model.unknownKeys.count)
                        .tag(Pane.unknownKeys)
                    Label("Access Refusals", systemImage: "nosign")
                        .badge(model.accessRefusals.count)
                        .tag(Pane.refusals)
                    Label("Metrics", systemImage: "chart.bar").tag(Pane.metrics)
                }
                Section("Configuration") {
                    Label("Identities", systemImage: "person.2").tag(Pane.identities)
                    Label("Access Rules", systemImage: "checklist").tag(Pane.rules)
                    Label("Rewrites", systemImage: "arrow.triangle.swap").tag(Pane.rewrites)
                    Label("Upstreams", systemImage: "server.rack").tag(Pane.upstreams)
                }
                // The service that runs a remote reflector is out of the app's reach.
                if model.remote == nil {
                    Section("This Mac") {
                        Label("Service", systemImage: "gearshape.2").tag(Pane.service)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .safeAreaInset(edge: .bottom) {
                ConnectionFooter()
            }
        } detail: {
            // The service is this Mac's, and there to look at with no reflector to ask: that
            // is when it is needed most.
            if pane == .service {
                ServiceView()
            } else if let state = model.state {
                detail(state)
            } else {
                DisconnectedView(pane: $pane)
            }
        }
        .onChange(of: model.remote) { _, remote in
            if remote != nil, pane == .service { pane = .activity }
        }
        .onChange(of: model.requestedPane, initial: true) { _, requested in
            guard let requested else { return }
            pane = requested
            model.requestedPane = nil
        }
        .alert(
            "The reflector didn't do that",
            isPresented: Binding(
                get: { model.actionError != nil },
                set: { if !$0 { model.actionError = nil } }),
            actions: {},
            message: { Text(model.actionError ?? "") }
        )
        .alert(
            "The file didn't open",
            isPresented: Binding(
                get: { model.editorError != nil },
                set: { if !$0 { model.editorError = nil } }),
            actions: {
                Button("OK") {}
                SettingsLink { Text("Settings…") }
            },
            message: { Text(model.editorError ?? "") })
    }

    @ViewBuilder
    private func detail(_ state: ReflectorState) -> some View {
        switch pane ?? .activity {
        case .activity: ActivityView()
        case .prompts: PromptsView()
        case .unknownKeys: UnknownKeysView(identities: state.settings.identities.keys.sorted())
        case .refusals: RefusalsView(credentials: state.settings.upstreamCredentials.keys.sorted())
        case .metrics: MetricsView()
        case .identities: IdentitiesView(settings: state.settings)
        case .rules: RulesView(settings: state.settings)
        case .rewrites: RewritesView(settings: state.settings)
        case .upstreams: UpstreamsView(settings: state.settings)
        case .service: ServiceView()
        }
    }
}

/// Whether the app has the reflector's state, at the foot of the sidebar.
struct ConnectionFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
        .help(model.reflectorPlace)
    }

    private var color: Color {
        switch model.connection {
        case .connected: .green
        case .connecting: .yellow
        case .disconnected: .red
        }
    }

    private var text: LocalizedStringKey {
        switch model.connection {
        case .connected: model.remote.map { "Connected to \($0.destination)" } ?? "Connected"
        case .connecting: "Connecting…"
        case .disconnected: "Not connected"
        }
    }
}

struct DisconnectedView: View {
    @Environment(AppModel.self) private var model
    @Binding var pane: Pane?
    /// Whether this try to connect has gone on for long enough to say so.
    @State private var isTakingLong = false

    var body: some View {
        Group {
            if let reason = failure {
                ContentUnavailableView {
                    Label("No reflector", systemImage: "bolt.horizontal.circle")
                } description: {
                    // In a stack of their own, for the gap between them: left to the system,
                    // the two ran together as one paragraph from macOS 27.3.1 on.
                    VStack(spacing: 8) {
                        Text(reason)
                        if model.remote == nil {
                            Text(
                                "The app talks to a running git-reflector through its control socket. Set `control_socket = true` in the reflector's configuration and restart it, by hand or under Service."
                            )
                        }
                    }
                } actions: {
                    Button("Try Again") { model.reconnect() }
                    if model.remote == nil { Button("Service…") { pane = .service } }
                    SettingsLink { Text("Settings…") }
                }
            } else {
                // With socket activation this is where the reflector gets started, and it can
                // take a while: the socket takes the connection before the reflector is there
                // to answer.
                ContentUnavailableView {
                    ProgressView()
                        .controlSize(.large)
                        .padding(.bottom, 8)
                    Text("Connecting…")
                } description: {
                    Text("Waiting for the reflector at \(model.reflectorPlace).")
                }
            }
        }
        .task(id: model.connection == .connecting) {
            isTakingLong = false
            guard model.connection == .connecting else { return }
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { isTakingLong = true }
        }
    }

    /// What to say went wrong. A try that follows a failed one is over in no time when there
    /// is still no reflector, so the failure stays on the screen through it, and gives way
    /// only to a try that takes long: that one has found a socket and waits for an answer.
    private var failure: String? {
        switch model.connection {
        case .disconnected(let reason): reason
        case .connecting: isTakingLong ? nil : model.lastFailure
        case .connected: nil
        }
    }
}

/// The title and the content of a pane, with what to show when there is nothing in it.
struct PaneScaffold<Content: View>: View {
    var title: LocalizedStringKey
    var isEmpty: Bool
    var emptyTitle: LocalizedStringKey
    var emptySymbol: String
    var emptyText: LocalizedStringKey
    /// What the things in the pane are, in a line over them.
    var note: LocalizedStringKey?
    @ViewBuilder var content: Content

    var body: some View {
        Group {
            if isEmpty {
                ContentUnavailableView(emptyTitle, systemImage: emptySymbol, description: Text(emptyText))
            } else if let note {
                VStack(alignment: .leading, spacing: 0) {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                    content
                }
            } else {
                content
            }
        }
        .navigationTitle(title)
    }
}
