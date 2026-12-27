import ReflectorKit
import SwiftUI

/// The reflector as a service of this user: whether launchd runs it, and the ways to install
/// it, restart it and remove it, which are git-reflector's own `service` commands. And the
/// control socket, which the app can't do without, turned on in the configuration from here.
struct ServiceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    /// Whether launchd is to keep the sockets, for the next install. `nil` until the user
    /// says: until then it is as the installed service has it.
    @State private var keepsSockets: Bool?
    @State private var asksToUninstall = false

    private var socketPath: String { model.serviceReflector?.socketPath ?? ControlClient.defaultSocketPath }

    var body: some View {
        // The reader is there for what it doesn't do: asked how large it would like to be, it
        // answers without measuring what is in it. A scroll view measures all it holds, and
        // the window asks several times whenever the pane changes.
        GeometryReader { _ in
            ScrollView { sections.padding(20) }
        }
        .navigationTitle("Service")
        .disabled(model.isChangingService)
        .task(id: scenePhase == .active) {
            // launchd and the files are outside the app: asked anew every few seconds while
            // the pane shows.
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await model.refreshService()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .confirmationDialog("Remove the service?", isPresented: $asksToUninstall) {
            Button("Uninstall", role: .destructive) { model.uninstallService() }
        } message: {
            Text(
                "The reflector stops, with the transfers in progress cut, and no longer starts when you log in. Its configuration stays."
            )
        }
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 22) {
            PaneSection("Service") {
                PaneRow("Status") { status }
                PaneRow("Program") {
                    path(model.serviceProgram, or: "git-reflector wasn't found")
                }
                PaneRow("Configuration") {
                    path(model.serviceConfigFile, or: "None found")
                }
                if let log = model.service?.agent?.logFile {
                    PaneRow("Log") {
                        path(log, or: "")
                        Button("Open") { model.openServiceLog() }
                            .controlSize(.small)
                    }
                }
                PaneRow {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Keep the sockets open while the reflector restarts")
                        PaneNote(
                            "launchd listens on the reflector's sockets and hands them to it: a client that comes while it restarts waits, and isn't refused. Applied when the service is installed."
                        )
                    }
                } content: {
                    Toggle("Keep the sockets open while the reflector restarts", isOn: sockets)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("keeps-sockets")
                }
                actions.padding(.horizontal, PaneRowMetrics.inset).padding(.vertical, 8)
            } footer: {
                if model.serviceProgram == nil, model.service != nil {
                    PaneNote(
                        "Install git-reflector first, with `brew install MOZGIII/tap/git-reflector`, then come back here."
                    )
                }
            }

            PaneSection("Control Socket") {
                controlSocket
            }

            if let report = model.serviceReport, !report.said.isEmpty {
                PaneSection(report.failed ? "That Didn't Work" : "Done") {
                    Text(report.said)
                        .font(.callout.monospaced())
                        .foregroundStyle(report.failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, PaneRowMetrics.inset)
                        .padding(.vertical, 8)
                        .accessibilityIdentifier("service-report")
                }
            }
        }
    }

    private var sockets: Binding<Bool> {
        Binding(
            get: { keepsSockets ?? model.service?.agent?.keepsSockets ?? false },
            set: { keepsSockets = $0 })
    }

    @ViewBuilder
    private var status: some View {
        switch model.service {
        case nil:
            Text("Looking…").foregroundStyle(.secondary)
        case .notInstalled:
            Label("Not installed", systemImage: "circle").foregroundStyle(.secondary)
        case .stopped:
            Label("Installed, not running", systemImage: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
        case .running(_, let pid):
            Label {
                if let pid { Text("Running, as process \(String(pid))") } else { Text("Running") }
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack {
            switch model.service {
            case nil:
                EmptyView()
            case .notInstalled:
                Button("Install") { model.installService(keepsSockets: sockets.wrappedValue) }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.serviceProgram == nil)
            case .stopped, .running:
                Button("Restart") { model.restartService() }
                Button("Install Again") { model.installService(keepsSockets: sockets.wrappedValue) }
                    .disabled(model.serviceProgram == nil)
                    .help(
                        "Writes the service anew, with the configuration and the sockets as they are now, and restarts it."
                    )
                Spacer()
                Button("Uninstall…", role: .destructive) { asksToUninstall = true }
                    .disabled(model.serviceProgram == nil)
            }
            if model.isChangingService { ProgressView().controlSize(.small) }
        }
    }

    @ViewBuilder
    private var controlSocket: some View {
        if model.serviceReflector?.isConnected == true {
            PaneRow("Status") {
                Label {
                    Text("On, at \(socketPath)")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
        } else if model.controlSocketWaitsForRestart {
            PaneRow("Status") {
                Label("On in the configuration, from the next start", systemImage: "clock")
                    .foregroundStyle(.secondary)
            }
            PaneNote(
                "The reflector reads this when it starts. Restart it, or install the service, for the app to connect."
            )
            .padding(.horizontal, PaneRowMetrics.inset)
            .padding(.vertical, 8)
        } else {
            PaneRow("Status") {
                Label("No reflector answers at \(socketPath)", systemImage: "xmark.circle")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Button("Turn On in the Configuration") { model.turnOnControlSocket() }
                    .disabled(model.serviceConfigFile == nil)
                PaneNote(
                    "Writes `control_socket = true` into the configuration file, and leaves the rest of the file as it is, comments and all. The reflector takes it at its next start."
                )
            }
            .padding(.horizontal, PaneRowMetrics.inset)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private func path(_ path: String?, or none: LocalizedStringKey) -> some View {
        if let path {
            Text(path)
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(path)
        } else {
            Text(none).foregroundStyle(.secondary)
        }
    }
}
