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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Git Reflector").font(.headline)
                Spacer()
                // Of several, each says it for itself, below.
                if model.reflectors.count == 1 { MenuStatus(reflector: model.reflectors[0]) }
            }

            let prompts = model.waitingPrompts
            if !prompts.isEmpty {
                Divider()
                ForEach(prompts) { MenuPrompt(waiting: $0) }
            }

            ForEach(model.reflectors) { MenuReflector(reflector: $0) }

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
            if !reflector.unknownKeys.isEmpty {
                Label("\(reflector.unknownKeys.count) unknown keys offered", systemImage: "key")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if !reflector.accessRefusals.isEmpty {
                Label("\(reflector.accessRefusals.count) access refusals", systemImage: "nosign")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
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
            Text(prompt.repository)
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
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
                Button("Deny", role: .destructive) { waiting.answer(.deny) }
                Button("Allow") { waiting.answer(.allow) }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

private struct MenuTransfer: View {
    var transfer: Transfer

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: transfer.service.symbol)
                .foregroundStyle(transfer.service.tint)
            VStack(alignment: .leading, spacing: 0) {
                Text(transfer.repository)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(transfer.identity) · \(transfer.service.verb)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text((transfer.relayed.toClient + transfer.relayed.toUpstream).asByteCount)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}
