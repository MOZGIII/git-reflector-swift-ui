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
        let reflector = model.selected
        NavigationSplitView {
            List(selection: $pane) {
                // With one there is nothing to choose from.
                if model.reflectors.count > 1 {
                    Section("Reflectors") {
                        ForEach(model.reflectors) { one in
                            SidebarReflector(reflector: one, isSelected: one.id == reflector.id) {
                                model.selectedID = one.id
                            }
                        }
                    }
                }
                Section("Live") {
                    Label("Activity", systemImage: "arrow.left.arrow.right")
                        .badge(reflector.transfers.count)
                        .tag(Pane.activity)
                    Label("Prompts", systemImage: "hand.raised")
                        .badge(reflector.prompts.count)
                        .tag(Pane.prompts)
                    Label("Unknown Keys", systemImage: "key")
                        .badge(reflector.unknownKeys.count)
                        .tag(Pane.unknownKeys)
                    Label("Access Refusals", systemImage: "nosign")
                        .badge(reflector.accessRefusals.count)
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
                if model.serviceReflector != nil {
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
            } else {
                Group {
                    if let state = reflector.state {
                        detail(state)
                    } else {
                        DisconnectedView(pane: $pane)
                    }
                }
                // What was typed or scrolled to in a pane was of the reflector it showed.
                .id(reflector.id)
                .navigationSubtitle(model.label(of: reflector) ?? "")
            }
        }
        .environment(reflector)
        .onChange(of: model.serviceReflector == nil) { _, isNone in
            if isNone, pane == .service { pane = .activity }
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

/// One of several reflectors in the sidebar: whether it is connected, how many prompts wait
/// there, and a click that has the window show it.
struct SidebarReflector: View {
    var reflector: Reflector
    var isSelected: Bool
    var select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 8) {
                ConnectionDot(connection: reflector.connection)
                Text(reflector.title)
                    .fontWeight(isSelected ? .semibold : nil)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .badge(reflector.prompts.count)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(reflector.location)
    }
}

/// Whether the app is connected to a reflector, as a colour.
struct ConnectionDot: View {
    var connection: Reflector.Connection

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityLabel(connection.name)
    }

    private var color: Color {
        switch connection {
        case .connected: .green
        case .connecting: .yellow
        case .disconnected: .red
        }
    }
}

extension Reflector.Connection {
    var name: Text {
        switch self {
        case .connected: Text("Connected")
        case .connecting: Text("Connecting…")
        case .disconnected: Text("Not connected")
        }
    }
}

extension Reflector {
    /// Whether the app is connected, and to which reflector where that isn't plain.
    func status(in model: AppModel) -> Text {
        guard isConnected, let name = remote != nil ? title : model.label(of: self) else { return connection.name }
        return Text("Connected to \(name)")
    }
}

/// Whether the app has the state of the reflector it shows, at the foot of the sidebar.
struct ConnectionFooter: View {
    @Environment(AppModel.self) private var model
    @Environment(Reflector.self) private var reflector

    var body: some View {
        HStack(spacing: 6) {
            ConnectionDot(connection: reflector.connection).accessibilityHidden(true)
            reflector.status(in: model)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
        .help(reflector.location)
    }
}

struct DisconnectedView: View {
    @Environment(Reflector.self) private var reflector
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
                        if reflector.remote == nil {
                            Text(
                                "The app talks to a running git-reflector through its control socket. Set `control_socket = true` in the reflector's configuration and restart it, by hand or under Service."
                            )
                        }
                    }
                } actions: {
                    Button("Try Again") { reflector.start() }
                    if reflector.remote == nil { Button("Service…") { pane = .service } }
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
                    Text("Waiting for the reflector at \(reflector.location).")
                }
            }
        }
        .task(id: reflector.connection == .connecting) {
            isTakingLong = false
            guard reflector.connection == .connecting else { return }
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { isTakingLong = true }
        }
    }

    /// What to say went wrong. A try that follows a failed one is over in no time when there
    /// is still no reflector, so the failure stays on the screen through it, and gives way
    /// only to a try that takes long: that one has found a socket and waits for an answer.
    private var failure: String? {
        switch reflector.connection {
        case .disconnected(let reason): reason
        case .connecting: isTakingLong ? nil : reflector.lastFailure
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
