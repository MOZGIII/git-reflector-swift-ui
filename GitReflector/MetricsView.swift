import ReflectorKit
import SwiftUI

/// What the reflector counted since it started, as the Metrics pane shows it.
nonisolated struct ReflectorCounts: Equatable {
    /// How many of one kind: the kind is the reflector's word for it.
    struct Count: Identifiable, Equatable {
        var id: String
        var value: Double
    }

    /// A git service: how many requests for it ended, and how long one takes, taken over all
    /// of them.
    struct Service: Identifiable, Equatable {
        var id: String
        var requests: Double
        var seconds: Double?
    }

    var openConnections: Double?
    var version: String?
    var configurationLoaded: Date?
    /// Requests that ended, by what was decided of them, and by who made them.
    var requests: [Count] = []
    var identities: [Count] = []
    var services: [Service] = []
    /// How long a request takes, whatever it is for.
    var requestTime: Double?
    var connections: [Count] = []
    var logins: [Count] = []
    var upstreamConnectTime: Double?
    var upstreamFailures: [Count] = []
    /// Bytes relayed, by where to.
    var relayed: [Count] = []
    var reloads: [Count] = []

    init() {}

    init(_ metrics: Metrics) {
        func counts(_ name: String, by label: String) -> [Count] {
            metrics.sums(name, by: label).map { Count(id: $0.label, value: $0.value) }
        }
        openConnections = metrics.value("git_reflector_connections_open")
        version = metrics.label("version", of: "git_reflector_build_info")
        configurationLoaded = metrics.value("git_reflector_config_last_reload_timestamp_seconds")
            .flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        requests = counts("git_reflector_requests_total", by: "decision")
        // Who asks the most comes first.
        identities = counts("git_reflector_requests_total", by: "identity")
            .sorted { ($0.value, $1.id) > ($1.value, $0.id) }
        let times = Dictionary(
            metrics.timings("git_reflector_request_duration_seconds", by: "service").map { ($0.label, $0.timing) },
            uniquingKeysWith: { first, _ in first })
        services = metrics.sums("git_reflector_requests_total", by: "service")
            .map { Service(id: $0.label, requests: $0.value, seconds: times[$0.label]?.mean) }
        requestTime = metrics.timing("git_reflector_request_duration_seconds")?.mean
        connections = counts("git_reflector_connections_total", by: "result")
        logins = counts("git_reflector_logins_total", by: "result")
        upstreamConnectTime = metrics.timing("git_reflector_upstream_connect_duration_seconds")?.mean
        upstreamFailures = counts("git_reflector_upstream_failures_total", by: "reason")
        relayed = counts("git_reflector_relayed_bytes_total", by: "direction")
        reloads = counts("git_reflector_config_reloads_total", by: "result")
    }

    var requestTotal: Double { requests.reduce(0) { $0 + $1.value } }
    var relayedTotal: Double { relayed.reduce(0) { $0 + $1.value } }

    /// Whether the reflector gave nothing the pane has a place for.
    var isEmpty: Bool { self == ReflectorCounts() }

    /// The reflector's word for a kind, as the app says it. A word the app doesn't know stays
    /// as it is: a newer reflector may count what this app hasn't heard of.
    static func title(of word: String) -> String {
        switch word {
        case "allow": String(localized: "Allowed")
        case "deny": String(localized: "Denied")
        case "error", "failed": String(localized: "Failed")
        case "accepted": String(localized: "Accepted")
        case "refused": String(localized: "Refused, over the limit")
        case "unknown_key": String(localized: "Unknown key")
        case "identity_over_limit": String(localized: "Identity over its limit")
        case "timed_out": String(localized: "Timed out")
        case "unreached": String(localized: "Not reached")
        case "host_key": String(localized: "Host key")
        case "login": String(localized: "Login")
        case "not_started": String(localized: "Not started")
        case "vanished": String(localized: "Vanished")
        case "to_upstream": String(localized: "To upstreams")
        case "to_client": String(localized: "To clients")
        case "applied": String(localized: "Applied")
        default: word
        }
    }

    static func count(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)))
    }

    static func bytes(_ value: Double) -> String {
        (Int64(exactly: value.rounded()) ?? 0).formatted(.byteCount(style: .binary))
    }

    static func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1e9 else { return "–" }
        return Duration.milliseconds(Int64((seconds * 1000).rounded())).formatted(
            .units(allowed: [.hours, .minutes, .seconds, .milliseconds], width: .narrow, maximumUnitCount: 2))
    }
}

struct MetricsView: View {
    /// What the pane shows: what the app makes of the metrics, or all of them as they are.
    enum Mode: Hashable {
        case overview, all
    }

    @Environment(Reflector.self) private var reflector
    @State private var mode: Mode
    @State private var search = ""

    /// How long the numbers on the screen stay before they are asked for again.
    static let interval = Duration.seconds(5)

    init(mode: Mode = .overview) {
        _mode = State(initialValue: mode)
    }

    var body: some View {
        Group {
            if let metrics = reflector.metrics, let counts = reflector.counts {
                if mode == .all, !metrics.samples.isEmpty {
                    // The search is the table's: the overview has nothing to look through.
                    AllMetrics(metrics: metrics, search: search)
                        .searchable(text: $search, prompt: "Metric or label")
                } else if counts.isEmpty {
                    ContentUnavailableView(
                        "Nothing counted", systemImage: "chart.bar",
                        description: Text("The reflector counts when `metrics_listen` is set in its configuration."))
                } else {
                    MetricsOverview(counts: counts)
                }
            } else if let failure = reflector.metricsFailure {
                ContentUnavailableView(
                    "No metrics", systemImage: "chart.bar", description: Text(verbatim: failure))
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Metrics")
        .toolbar {
            // In the middle, where it stays: at the trailing end it was pushed aside each time
            // the search field of all the metrics came and went.
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $mode) {
                    Text("Overview").tag(Mode.overview)
                    Text("All Metrics").tag(Mode.all)
                }
                .pickerStyle(.segmented)
                .help("The overview, or every metric as the reflector gives it")
            }
        }
        // For as long as the pane shows, and anew for each reflector the app comes to.
        .task(id: reflector.isConnected) {
            while !Task.isCancelled {
                await reflector.refreshMetrics()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }
}

// MARK: - The overview

/// What the reflector counted, laid out to be taken in at a glance.
struct MetricsOverview: View {
    var counts: ReflectorCounts

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 12, alignment: .top)], spacing: 12) {
                    if let open = counts.openConnections {
                        StatTile(title: "Open connections", value: ReflectorCounts.count(open), symbol: "network")
                    }
                    if !counts.requests.isEmpty {
                        StatTile(
                            title: "Requests", value: ReflectorCounts.count(counts.requestTotal),
                            symbol: "arrow.left.arrow.right")
                    }
                    if !counts.relayed.isEmpty {
                        StatTile(
                            title: "Relayed", value: ReflectorCounts.bytes(counts.relayedTotal),
                            symbol: "externaldrive.connected.to.line.below")
                    }
                    if let seconds = counts.requestTime {
                        StatTile(title: "Request time", value: ReflectorCounts.time(seconds), symbol: "timer")
                            .help("The mean time of a request")
                    }
                }

                if !counts.requests.isEmpty {
                    MetricCard("Requests") {
                        Shares(counts: counts.requests)
                        if !counts.services.isEmpty {
                            Divider()
                            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                                ForEach(counts.services) { service in
                                    GridRow {
                                        Text(verbatim: service.id)
                                            .font(.callout.monospaced())
                                        Spacer()
                                        Text(verbatim: ReflectorCounts.count(service.requests))
                                            .monospacedDigit()
                                            .gridColumnAlignment(.trailing)
                                        Text(verbatim: service.seconds.map(ReflectorCounts.time) ?? "–")
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                            .gridColumnAlignment(.trailing)
                                            .help("The mean time of a request")
                                    }
                                }
                            }
                        }
                    }
                }

                if !counts.identities.isEmpty {
                    MetricCard("Requests by identity") {
                        Ranking(counts: counts.identities)
                    }
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12, alignment: .top)], spacing: 12) {
                    if !counts.connections.isEmpty {
                        MetricCard("Connections") { Shares(counts: counts.connections) }
                    }
                    if !counts.logins.isEmpty {
                        MetricCard("Logins") { Shares(counts: counts.logins) }
                    }
                    if !counts.relayed.isEmpty {
                        MetricCard("Relayed") { Shares(counts: counts.relayed, text: ReflectorCounts.bytes) }
                    }
                    if counts.upstreamConnectTime != nil || !counts.upstreamFailures.isEmpty {
                        MetricCard("Upstreams") {
                            if let seconds = counts.upstreamConnectTime {
                                MetricRow("Mean time to connect and log in", ReflectorCounts.time(seconds))
                            }
                            if counts.upstreamFailures.isEmpty {
                                MetricRow("Failures", ReflectorCounts.count(0))
                            } else {
                                Shares(counts: counts.upstreamFailures, caption: "Failures")
                            }
                        }
                    }
                    if counts.version != nil || counts.configurationLoaded != nil || !counts.reloads.isEmpty {
                        MetricCard("Reflector") {
                            if let version = counts.version {
                                MetricRow("Version", version)
                            }
                            if let loaded = counts.configurationLoaded {
                                MetricRow(
                                    "Configuration loaded", loaded.formatted(date: .abbreviated, time: .shortened))
                            }
                            if !counts.reloads.isEmpty {
                                Shares(counts: counts.reloads, caption: "Configuration reloads")
                            }
                        }
                    }
                }

                Text("Counted since the reflector started.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
        }
    }
}

/// One number that matters, large.
struct StatTile: View {
    var title: LocalizedStringKey
    var value: String
    var symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(verbatim: value)
                .font(.system(.title, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// A titled box of what belongs together.
struct MetricCard<Content: View>: View {
    var title: LocalizedStringKey
    @ViewBuilder var content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct MetricRow: View {
    var title: LocalizedStringKey
    var value: String

    init(_ title: LocalizedStringKey, _ value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer()
            Text(verbatim: value)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }
}

/// How a whole divides among its kinds: a bar cut in proportion, and each kind with its number.
struct Shares: View {
    var counts: [ReflectorCounts.Count]
    var caption: LocalizedStringKey?
    var text: (Double) -> String = ReflectorCounts.count

    var body: some View {
        let total = counts.reduce(0) { $0 + max($1.value, 0) }
        VStack(alignment: .leading, spacing: 8) {
            if let caption {
                Text(caption)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if total > 0 {
                GeometryReader { space in
                    let shown = counts.enumerated().filter { $0.element.value > 0 }
                    let width = max(space.size.width - CGFloat(shown.count - 1) * 2, 0)
                    HStack(spacing: 2) {
                        ForEach(shown, id: \.element.id) { index, count in
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Self.color(of: count.id, at: index))
                                // A sliver stays of a kind too small to see otherwise.
                                .frame(width: max(width * count.value / total, 3))
                        }
                    }
                }
                .frame(height: 8)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .accessibilityHidden(true)
            }
            VStack(spacing: 4) {
                ForEach(Array(counts.enumerated()), id: \.element.id) { index, count in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Circle()
                            .fill(Self.color(of: count.id, at: index))
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        Text(verbatim: ReflectorCounts.title(of: count.id))
                        Spacer()
                        Text(verbatim: text(count.value))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    /// Good is green and bad is red wherever they show; the rest take turns.
    static func color(of word: String, at index: Int) -> Color {
        switch word {
        case "allow", "accepted", "applied": .green
        case "deny", "refused": .red
        case "error", "failed": .orange
        case "to_client": .blue
        case "to_upstream": .purple
        default: [Color.teal, .indigo, .yellow, .pink, .brown, .mint][index % 6]
        }
    }
}

/// Who has the most, the next most and so on, each with a bar as long as its share of the most.
struct Ranking: View {
    var counts: [ReflectorCounts.Count]

    var body: some View {
        let most = counts.map(\.value).max() ?? 0
        VStack(spacing: 8) {
            ForEach(counts) { count in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: count.id)
                        Spacer()
                        Text(verbatim: ReflectorCounts.count(count.value))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    GeometryReader { space in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(.tint)
                            .frame(width: most > 0 ? max(space.size.width * count.value / most, 3) : 3)
                    }
                    .frame(height: 6)
                    .accessibilityHidden(true)
                }
            }
        }
    }
}

// MARK: - All of them

/// Every metric the reflector gives, as it gives it: for what the overview has no place for.
struct AllMetrics: View {
    var metrics: Metrics
    var search: String

    struct Row: Identifiable {
        var id: Int
        /// The metric with its labels, written as a query for it is.
        var series: String
        /// That, cut where a line of it may end: after the name, and after each label.
        var pieces: [String]
        var value: String
    }

    var body: some View {
        Table(Self.rows(of: metrics, matching: search)) {
            TableColumn("Series") { row in
                // All of it, the labels too: they are what tells one series from the next. It
                // wraps as text does, but between labels only, never inside of one.
                Flow(indent: 14) {
                    ForEach(Array(row.pieces.enumerated()), id: \.offset) { index, piece in
                        Text(verbatim: piece)
                            .lineLimit(1)
                            .foregroundStyle(index == 0 ? .primary : .secondary)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: row.series))
                .font(.callout.monospaced())
                .contextMenu {
                    Button("Copy") { Pasteboard.copy(row.series) }
                }
            }
            TableColumn("Value") { row in
                Text(verbatim: row.value)
                    .monospacedDigit()
                    .textSelection(.enabled)
            }
            .width(100)
        }
    }

    /// The samples as rows, those only that have every word of the search in them.
    nonisolated static func rows(of metrics: Metrics, matching search: String) -> [Row] {
        let words = search.lowercased().split(separator: " ")
        return metrics.samples.enumerated().compactMap { index, sample in
            let series = Self.series(of: sample)
            let text = series.lowercased()
            guard words.allSatisfy({ text.contains($0) }) else { return nil }
            return Row(
                id: index, series: series, pieces: Self.pieces(of: sample), value: Self.number(sample.value))
        }
    }

    /// A sample's name and labels the way PromQL selects them: `name{label="value"}`, the
    /// labels in the order of their names.
    nonisolated static func series(of sample: Metrics.Sample) -> String {
        pieces(of: sample).joined()
    }

    /// That in pieces: the name with the brace that opens the labels, then label after label,
    /// each with the comma or the brace that follows it.
    nonisolated static func pieces(of sample: Metrics.Sample) -> [String] {
        guard !sample.labels.isEmpty else { return [sample.name] }
        let labels = sample.labels.sorted { $0.key < $1.key }.map { label in
            let value = label.value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n")
            return "\(label.key)=\"\(value)\""
        }
        return [sample.name + "{"]
            + labels.enumerated().map { $0.element + ($0.offset == labels.count - 1 ? "}" : ",") }
    }

    /// A number as the page has it, more or less: all of its digits, none grouped.
    nonisolated static func number(_ value: Double) -> String {
        guard value.isFinite else { return value.isNaN ? "NaN" : value > 0 ? "+Inf" : "-Inf" }
        return value.formatted(.number.grouping(.never).precision(.significantDigits(1...12)))
    }
}

/// Lays views out as the words of a paragraph: one after another, and on a new line when the
/// line is full. Lines after the first start further in, to be seen for what they are.
struct Flow: Layout {
    var indent: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, within: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let places = arrange(subviews, within: bounds.width).places
        for (subview, place) in zip(subviews, places) {
            subview.place(
                at: CGPoint(x: bounds.minX + place.x, y: bounds.minY + place.y), anchor: .topLeading,
                proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, within width: CGFloat) -> (size: CGSize, places: [CGPoint]) {
        var places: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            // What doesn't fit goes to the next line, unless it has a line to itself already.
            if x > (y == 0 ? 0 : indent), x + size.width > width {
                y += lineHeight
                x = indent
                lineHeight = 0
            }
            places.append(CGPoint(x: x, y: y))
            x += size.width
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x)
        }
        return (CGSize(width: widest, height: y + lineHeight), places)
    }
}
