import AppKit
import ReflectorKit
import SwiftUI

struct MenuBarLabel: View {
    var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let waiting = model.waitingPrompts.count
        HStack(spacing: 2) {
            Image(
                systemName: model.reflectors.contains(where: \.isConnected)
                    ? "arrow.triangle.branch" : "bolt.horizontal.circle")
            if waiting > 0 { Text("\(waiting)") }
        }
        .accessibilityLabel("Git Reflector")
        // This is there whether or not the main window is: a notification that was clicked
        // opens that window, which then shows the pane the notification is about.
        .onChange(of: model.requestedPane) { _, pane in
            guard pane != nil else { return }
            openWindow(id: "main")
            NSApp.activate()
        }
    }
}

/// What the menu bar item opens: the prompts to answer, and what is in progress.
struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    /// How tall what is between the title and the buttons is.
    @State private var height: CGFloat = 0
    /// More prompts than this at once are counted, not shown.
    static let limit = 4

    /// The height there is for it on a screen, beside the title and the buttons. What is taller
    /// scrolls, so that the buttons are never past the bottom of the screen.
    static func room(on screen: CGFloat?) -> CGFloat { max(200, (screen ?? 800) - 120) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Git Reflector").font(.headline)
                Spacer()
                // Of a few, each says it for itself, below.
                if model.reflectors.count == 1 { MenuStatus(reflector: model.reflectors[0]) }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(height, Self.room(on: NSScreen.main?.visibleFrame.height)))

            Divider()
            HStack {
                Button("Open Git Reflector") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(12)
        .frame(width: 340)
    }

    @ViewBuilder private var content: some View {
        let prompts = model.waitingPrompts
        if !prompts.isEmpty {
            Divider()
            ForEach(prompts.prefix(Self.limit)) { MenuPrompt(waiting: $0) }
            if prompts.count > Self.limit {
                Text("and \(prompts.count - Self.limit) more, in the app")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }

        if let failure = model.actionError {
            Divider()
            FailureRow(failure: failure)
        }

        if model.hasManyReflectors {
            MenuSummary()
        } else {
            ForEach(model.reflectors) { MenuReflector(reflector: $0) }
        }
    }
}

/// Whether the app is connected to a reflector.
private struct MenuStatus: View {
    @Environment(AppModel.self) private var model
    var reflector: Reflector

    var body: some View {
        Group {
            switch reflector.connection {
            case .connected:
                Label {
                    text
                } icon: {
                    Image(systemName: "circle.fill")
                }.foregroundStyle(.green)
            case .connecting: text.foregroundStyle(.secondary)
            case .disconnected:
                Label {
                    text
                } icon: {
                    Image(systemName: "circle.fill")
                }.foregroundStyle(.red)
            }
        }
        .font(.caption)
        .lineLimit(1)
        .truncationMode(.middle)
    }

    /// Beside its name there is no need to say whose status it is.
    private var text: Text {
        model.reflectors.count > 1 ? reflector.connection.name : reflector.status(in: model)
    }
}

/// What goes on at many reflectors, together: the same height for five as for fifteen.
private struct MenuSummary: View {
    @Environment(AppModel.self) private var model
    private static let limit = 6

    var body: some View {
        let reflectors = model.reflectors
        let away = reflectors.filter { !$0.isConnected }
        Divider()
        VStack(alignment: .leading, spacing: 2) {
            Label {
                Text("\(reflectors.count - away.count) of \(reflectors.count) reflectors connected")
            } icon: {
                Image(systemName: "circle.fill").font(.caption).foregroundStyle(away.isEmpty ? .green : .orange)
            }
            if !away.isEmpty {
                Text("Not connected: \(away.map(\.title).formatted(.list(type: .and, width: .narrow)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .font(.callout)
        // The latest first: with this many, what started just now is what one looks for.
        let transfers = reflectors.flatMap { reflector in
            reflector.transfers.map { (id: reflector.name(of: $0.id), reflector: reflector, transfer: $0.value) }
        }
        .sorted { ($1.transfer.startedAt, $0.id) < ($0.transfer.startedAt, $1.id) }
        if transfers.isEmpty {
            Text("Nothing in progress").foregroundStyle(.secondary)
        } else {
            ForEach(transfers.prefix(Self.limit), id: \.id) {
                MenuTransfer(transfer: $0.transfer, reflector: $0.reflector.title)
            }
            if transfers.count > Self.limit {
                Text("and \(transfers.count - Self.limit) more")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        MenuCounts(
            unknownKeys: reflectors.reduce(0) { $0 + $1.unknownKeys.count },
            accessRefusals: reflectors.reduce(0) { $0 + $1.accessRefusals.count })
    }
}

private struct MenuCounts: View {
    var unknownKeys: Int
    var accessRefusals: Int

    var body: some View {
        Group {
            if unknownKeys > 0 { Label("\(unknownKeys) unknown keys offered", systemImage: "key") }
            if accessRefusals > 0 { Label("\(accessRefusals) access refusals", systemImage: "nosign") }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

/// What goes on at one reflector, under its name where there are several.
private struct MenuReflector: View {
    @Environment(AppModel.self) private var model
    var reflector: Reflector

    /// Several reflectors share the room that one has.
    private var limit: Int { max(2, 6 / model.reflectors.count) }

    var body: some View {
        if model.reflectors.count > 1 {
            Divider()
            HStack {
                Text(reflector.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                MenuStatus(reflector: reflector)
            }
        } else if reflector.isConnected {
            Divider()
        }
        if reflector.isConnected {
            if reflector.transfers.isEmpty {
                Text("Nothing in progress")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(reflector.transfers.prefix(limit)) { transfer in
                    MenuTransfer(transfer: transfer.value)
                }
                if reflector.transfers.count > limit {
                    Text("and \(reflector.transfers.count - limit) more")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            MenuCounts(unknownKeys: reflector.unknownKeys.count, accessRefusals: reflector.accessRefusals.count)
        }
    }
}

private struct MenuPrompt: View {
    @Environment(AppModel.self) private var model
    var waiting: AppModel.WaitingPrompt

    var body: some View {
        let prompt = waiting.prompt.value
        VStack(alignment: .leading, spacing: 4) {
            Text("\(prompt.identity) wants to \(prompt.service.verb)")
                .font(.callout.weight(.semibold))
            AskedRepository(repository: prompt.repository)
                .font(.callout.monospaced())
            Text("From \(prompt.peer)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let label = model.label(of: waiting.reflector) {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack {
                Text(timerInterval: Date.now...max(Date.now, prompt.expiresAt.asDate))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Deny", role: .destructive) { waiting.click(.deny) }
                Button("Allow") { waiting.click(.allow) }
                    .buttonStyle(.borderedProminent)
            }
            .disabled(waiting.isAnswered)
        }
    }
}

private struct MenuTransfer: View {
    var transfer: Transfer
    /// The reflector it goes through, where that isn't said over it.
    var reflector: String?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: transfer.service.symbol)
                .foregroundStyle(transfer.service.tint)
            VStack(alignment: .leading, spacing: 0) {
                Text(transfer.repository)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                Group {
                    if let reflector {
                        Text("\(reflector) · \(transfer.identity) · \(transfer.service.verb)")
                    } else {
                        Text("\(transfer.identity) · \(transfer.service.verb)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            }
            Spacer()
            Text((transfer.relayed.toClient + transfer.relayed.toUpstream).asByteCount)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}
