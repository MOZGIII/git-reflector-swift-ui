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
        // The service is this Mac's. Beside a reflector on another machine it would look like that
        // one's, which is out of the app's reach.
        let showsService = model.serviceReflector != nil && reflector.remote == nil
        NavigationSplitView {
            List(selection: $pane) {
                // With one there is nothing to choose from.
                if model.reflectors.count > 1 {
                    SidebarReflectors(select: show)
                        .selectionDisabled()
                }
                Section("Live") {
                    SidebarLabel(title: "Activity", symbol: "arrow.left.arrow.right")
                        .badge(reflector.transfers.count)
                        .tag(Pane.activity)
                    SidebarLabel(title: "Prompts", symbol: "hand.raised")
                        .badge(reflector.prompts.count)
                        .tag(Pane.prompts)
                    SidebarLabel(title: "Unknown Keys", symbol: "key")
                        .badge(reflector.unknownKeys.count)
                        .tag(Pane.unknownKeys)
                    SidebarLabel(title: "Access Refusals", symbol: "nosign")
                        .badge(reflector.accessRefusals.count)
                        .tag(Pane.refusals)
                    SidebarLabel(title: "Metrics", symbol: "chart.bar").tag(Pane.metrics)
                }
                Section("Configuration") {
                    SidebarLabel(title: "Identities", symbol: "person.2").tag(Pane.identities)
                    SidebarLabel(title: "Access Rules", symbol: "checklist").tag(Pane.rules)
                    SidebarLabel(title: "Rewrites", symbol: "arrow.triangle.swap").tag(Pane.rewrites)
                    SidebarLabel(title: "Upstreams", symbol: "server.rack").tag(Pane.upstreams)
                }
                if showsService {
                    Section("This Mac") {
                        SidebarLabel(title: "Service", symbol: "gearshape.2").tag(Pane.service)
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
        .onChange(of: showsService) { _, shows in
            if !shows, pane == .service { pane = .activity }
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

    /// Has the window show a reflector. The Service pane shows this Mac's, whichever is picked, so
    /// it makes room.
    private func show(_ reflector: Reflector) {
        model.selectedID = reflector.id
        if pane == .service { pane = .activity }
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

/// A pane in the sidebar.
private struct SidebarLabel: View {
    var title: LocalizedStringKey
    var symbol: String

    var body: some View {
        Label {
            Text(title)
        } icon: {
            SidebarSymbol(name: symbol)
        }
    }
}

/// The symbol of a pane in the sidebar. It says its color itself: macOS gives the symbols of a
/// sidebar theirs only a moment after the window is there, and until then they can't be seen.
/// It is a view of its own because only inside the icon does macOS say what is behind it.
private struct SidebarSymbol: View {
    var name: String
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.backgroundProminence) private var backgroundProminence

    var body: some View {
        Image(systemName: name).foregroundStyle(color)
    }

    /// On a selection in the app's color, that color can't be seen: there it is the name's.
    private var color: AnyShapeStyle {
        if backgroundProminence == .increased { return AnyShapeStyle(.primary) }
        return appearsActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary)
    }
}

/// How the sidebar shows the reflectors: all of them, or the one that is shown and a way to the
/// others. Automatically it is all of them while they are few.
enum ReflectorsInSidebar: String, CaseIterable {
    case automatic, list, switcher
}

/// The reflectors at the top of the sidebar. What is picked here is what all the panes under it
/// are of, so it is in a box of its own, and doesn't look like one more of them.
struct SidebarReflectors: View {
    @Environment(AppModel.self) private var model
    var select: (Reflector) -> Void

    var body: some View {
        VStack(spacing: 2) {
            if model.sidebarHasSwitcher {
                ReflectorSwitcher(select: select)
            } else {
                ForEach(model.reflectors) { reflector in
                    PickerRow(reflector: reflector, isSelected: reflector.id == model.selected.id) {
                        select(reflector)
                    }
                }
            }
        }
        .padding(4)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reflectors")
        .accessibilityIdentifier("sidebar-reflectors")
    }
}

/// The reflector the window shows, in one row of the sidebar however many there are, with a word
/// on the others when they want one. A click opens the list to pick another from.
struct ReflectorSwitcher: View {
    @Environment(AppModel.self) private var model
    var select: (Reflector) -> Void
    @State private var isPicking = false
    @State private var isHovered = false

    var body: some View {
        Button {
            isPicking = true
        } label: {
            HStack(spacing: 8) {
                ConnectionDot(connection: model.selected.connection)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.selected.title)
                        .fontWeight(.semibold)
                    others.font(.caption)
                }
                .lineLimit(1)
                .truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .frame(height: 40)
            .pickable(isHovered: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityIdentifier("reflector-switcher")
        .popover(isPresented: $isPicking, arrowEdge: .trailing) {
            ReflectorPicker { picked in
                isPicking = false
                if let picked { select(picked) }
            }
        }
    }

    private var others: some View {
        switch model.elsewhere {
        case .prompts(let count): Text("Prompts at \(count) others").foregroundStyle(.orange)
        case .notConnected(let count): Text("\(count) others not connected").foregroundStyle(.secondary)
        case .nothing: Text("One of \(model.reflectors.count)").foregroundStyle(.secondary)
        }
    }
}

/// The reflectors to pick from, those that match what is typed.
struct ReflectorPicker: View {
    @Environment(AppModel.self) private var model
    /// What to do with the one that was picked, or with none when the user leaves it as it is.
    var done: (Reflector?) -> Void
    @State private var search = ""
    @FocusState private var isSearching: Bool

    private var matching: [Reflector] { Self.matching(search, among: model.reflectors) }

    /// Those with the words in their name, and after them those with the words only in where they
    /// are: a path or a host may have them by chance.
    static func matching(_ search: String, among reflectors: [Reflector]) -> [Reflector] {
        let search = search.trimmingCharacters(in: .whitespaces)
        guard !search.isEmpty else { return reflectors }
        let named = reflectors.filter { $0.title.localizedCaseInsensitiveContains(search) }
        return named
            + reflectors.filter { reflector in
                reflector.location.localizedCaseInsensitiveContains(search)
                    && !named.contains { $0.id == reflector.id }
            }
    }

    /// The one Return picks: none before anything is typed.
    static func picked(by search: String, among reflectors: [Reflector]) -> Reflector? {
        search.trimmingCharacters(in: .whitespaces).isEmpty ? nil : matching(search, among: reflectors).first
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Find a reflector", text: $search)
                .textFieldStyle(.roundedBorder)
                .focused($isSearching)
                // Those that match by now: Return can come before the list is drawn again.
                .onSubmit {
                    // What is typed and matches nothing is there to be changed.
                    if let picked = Self.picked(by: search, among: model.reflectors) {
                        done(picked)
                    } else if matching.count == model.reflectors.count {
                        done(nil)
                    }
                }
                .padding(10)
            Divider()
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(matching) { reflector in
                            PickerRow(reflector: reflector, isSelected: reflector.id == model.selected.id) {
                                done(reflector)
                            }
                        }
                    }
                    .padding(5)
                }
                .onAppear { scroll.scrollTo(model.selected.id, anchor: .center) }
            }
            // As tall as the list, up to ten rows. It keeps its height while the search narrows it.
            .frame(height: min(CGFloat(model.reflectors.count), 10) * PickerRow.height + 10)
            .overlay {
                if matching.isEmpty { Text("None by that name").foregroundStyle(.secondary) }
            }
        }
        .frame(width: 280)
        .onAppear { isSearching = true }
    }

}

extension View {
    /// The look of something to pick a reflector with: all of it is there to click, and it says so
    /// under the pointer.
    fileprivate func pickable(isSelected: Bool = false, isHovered: Bool) -> some View {
        background(
            Color.primary.opacity(isSelected ? 0.12 : isHovered ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
    }
}

private struct PickerRow: View {
    static let height: CGFloat = 30
    var reflector: Reflector
    var isSelected: Bool
    var pick: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 8) {
                ConnectionDot(connection: reflector.connection)
                Text(reflector.title)
                    .fontWeight(isSelected ? .semibold : nil)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if !reflector.prompts.isEmpty {
                    // Each part has the color by itself: a sidebar gives a label's symbol its own.
                    HStack(spacing: 3) {
                        Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                        Text("\(reflector.prompts.count)").foregroundStyle(.orange)
                    }
                    .font(.caption)
                    .accessibilityElement()
                    .accessibilityLabel("\(reflector.prompts.count) prompts")
                }
            }
            .padding(.horizontal, 8)
            .frame(height: Self.height)
            .pickable(isSelected: isSelected, isHovered: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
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
                    // It goes before the content, and so has room for all its lines. With a fixed
                    // size it would have the window be as tall as it is in the narrowest pane.
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .layoutPriority(1)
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
