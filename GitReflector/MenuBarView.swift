import AppKit
import ReflectorKit
import SwiftUI

struct MenuBarLabel: View {
    var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let waiting = model.prompts.count
        HStack(spacing: 2) {
            Image(systemName: model.isConnected ? "arrow.triangle.branch" : "bolt.horizontal.circle")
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
                status
            }

            if !model.prompts.isEmpty {
                Divider()
                ForEach(model.prompts) { prompt in
                    MenuPrompt(id: prompt.id, prompt: prompt.value)
                }
            }

            if model.isConnected {
                Divider()
                if model.transfers.isEmpty {
                    Text("Nothing in progress")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.transfers.prefix(6)) { transfer in
                        MenuTransfer(transfer: transfer.value)
                    }
                    if model.transfers.count > 6 {
                        Text("and \(model.transfers.count - 6) more")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                if !model.unknownKeys.isEmpty {
                    Label(
                        "\(model.unknownKeys.count) unknown keys offered",
                        systemImage: "key"
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
                if !model.accessRefusals.isEmpty {
                    Label(
                        "\(model.accessRefusals.count) access refusals",
                        systemImage: "nosign"
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            }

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

    @ViewBuilder
    private var status: some View {
        switch model.connection {
        case .connected:
            Label(
                model.remote.map { "Connected to \($0.destination)" } ?? "Connected", systemImage: "circle.fill"
            )
            .foregroundStyle(.green)
            .font(.caption)
            .lineLimit(1)
            .truncationMode(.middle)
        case .connecting:
            Text("Connecting…").font(.caption).foregroundStyle(.secondary)
        case .disconnected:
            Label("Not connected", systemImage: "circle.fill").foregroundStyle(.red)
                .font(.caption)
        }
    }
}

private struct MenuPrompt: View {
    @Environment(AppModel.self) private var model
    var id: String
    var prompt: Prompt

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(prompt.identity) wants to \(prompt.service.verb)")
                .font(.callout.weight(.semibold))
            Text(prompt.repository)
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
            HStack {
                Text(timerInterval: Date.now...max(Date.now, prompt.expiresAt.asDate))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Deny", role: .destructive) { model.answer(prompt: id, .deny) }
                Button("Allow") { model.answer(prompt: id, .allow) }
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
