import AppKit
import ReflectorKit
import SwiftUI

/// Where on the screen the panel of prompts shows.
enum PromptPanelPlace: String, CaseIterable {
    case topRight, topCenter, bottomRight

    /// Where a panel of a size goes on a screen, given the part of the screen that is free of
    /// the menu bar and the Dock.
    func frame(of size: CGSize, on screen: CGRect) -> CGRect {
        let margin: CGFloat = 12
        let x =
            switch self {
            case .topRight, .bottomRight: screen.maxX - size.width - margin
            case .topCenter: screen.midX - size.width / 2
            }
        let y =
            switch self {
            case .topRight, .topCenter: screen.maxY - size.height - margin
            case .bottomRight: screen.minY + margin
            }
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }
}

/// The prompts that wait, with a button for each answer. It is what the panel shows.
struct PromptPanelView: View {
    @Environment(AppModel.self) private var model
    /// More prompts than this at once are counted, not shown: the panel is to stay small.
    static let limit = 3
    static let width: CGFloat = 400

    var body: some View {
        let prompts = model.promptsShowInPanel ? model.waitingPrompts : []
        let notices = model.panelNotices
        VStack(alignment: .leading, spacing: 10) {
            ForEach(prompts.prefix(Self.limit)) { prompt in
                PromptPanelRow(waiting: prompt)
            }
            if prompts.count > Self.limit {
                Text("and \(prompts.count - Self.limit) more, in the app")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if !prompts.isEmpty, !notices.isEmpty { Divider() }
            ForEach(notices.prefix(Self.limit)) { pending in
                NoticePanelRow(pending: pending)
            }
            if notices.count > Self.limit {
                Text("and \(notices.count - Self.limit) more of these, in the app")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if model.showsFailureInPanel, let failure = model.actionError {
                if !prompts.isEmpty || !notices.isEmpty { Divider() }
                FailureRow(failure: failure)
            }
        }
        .padding(14)
        .frame(width: Self.width, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.separator))
    }
}

/// What went wrong with an answer, for where the main window's alert may not be seen.
struct FailureRow: View {
    @Environment(AppModel.self) private var model
    var failure: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("The reflector didn't do that").font(.callout.weight(.semibold))
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Dismiss") { model.actionError = nil }
        }
    }
}

/// The repository a prompt is about, all of it: two that differ in a part that is cut out would
/// look the same beside a button that allows one of them.
struct AskedRepository: View {
    var repository: String

    var body: some View {
        Text(repository)
            .lineLimit(6)
            .truncationMode(.middle)
            .fixedSize(horizontal: false, vertical: true)
            .help(repository)
    }
}

struct PromptPanelRow: View {
    @Environment(AppModel.self) private var model
    var waiting: AppModel.WaitingPrompt

    var body: some View {
        let prompt = waiting.prompt.value
        HStack(spacing: 10) {
            Image(systemName: prompt.service.symbol)
                .font(.title2)
                .foregroundStyle(prompt.service.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(prompt.identity) wants to \(prompt.service.verb)")
                    .font(.headline)
                AskedRepository(repository: prompt.repository)
                    .font(.callout.monospaced())
                if let label = model.label(of: waiting.reflector) {
                    Text(label)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                HStack(spacing: 4) {
                    Text("From \(prompt.peer) · refused in")
                    Text(timerInterval: Date.now...max(Date.now, prompt.expiresAt.asDate))
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            VStack(spacing: 6) {
                Button {
                    waiting.click(.allow)
                } label: {
                    Text("Allow").frame(width: 48)
                }
                .buttonStyle(.borderedProminent)
                Button(role: .destructive) {
                    waiting.click(.deny)
                } label: {
                    Text("Deny").frame(width: 48)
                }
            }
            .disabled(waiting.isAnswered)
        }
    }
}

/// An unknown key or a refused request in the panel: what it is, a button that shows it in
/// the app and one that puts it away.
struct NoticePanelRow: View {
    @Environment(AppModel.self) private var model
    var pending: AppModel.PendingNotice

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: pending.notice.symbol)
                .font(.title2)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(pending.notice.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(pending.notice.subtitle)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(pending.notice.body)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(spacing: 6) {
                Button {
                    model.show(notice: pending.id)
                } label: {
                    Text("Show").frame(width: 56)
                }
                Button {
                    model.dismiss(notice: pending.id)
                } label: {
                    Text("Dismiss").frame(width: 56)
                }
            }
        }
    }
}

/// A panel without a title bar can take the keys only if it says so, and its buttons want that.
private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The user is in another app when the panel shows, and the click on a button is the first
/// the app gets. It counts: without this the first click only wakes the panel.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Shows the prompts that wait in a small panel over whatever else is on the screen, in
/// every Space and over full-screen apps, and takes it away when none waits. The panel is the
/// app's own, so it is there whatever macOS does with the app's notifications, and answering
/// in it doesn't take the user from the app they are in.
@MainActor
final class PromptPanelController {
    private let model: AppModel
    /// The part of the screen the panel is placed in.
    private let screen: () -> CGRect
    let panel: NSPanel
    private let hosting: NSHostingView<AnyView>
    /// The panel as it was last put on the screen, while it shows.
    private var shown: (place: PromptPanelPlace, screen: CGRect, frame: CGRect)?

    init(model: AppModel, screen: @escaping () -> CGRect = { NSScreen.main?.visibleFrame ?? .zero }) {
        self.model = model
        self.screen = screen
        panel = FloatingPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.title = "Prompts"
        panel.identifier = NSUserInterfaceItemIdentifier("prompts-panel")
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        hosting = FirstClickHostingView(rootView: AnyView(PromptPanelView().environment(model)))
        panel.contentView = hosting
        follow()
    }

    /// Does what the model's state asks for now, and again whenever that changes.
    private func follow() {
        withObservationTracking {
            update(
                wanted: model.promptPanelIsWanted,
                // What it says is all of these: its size may change with any.
                saying: (model.waitingPrompts.map(\.id), model.panelNotices, model.actionError),
                place: model.promptPanelPlace)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }

    private func update(
        wanted: Bool, saying _: ([String], [AppModel.PendingNotice], String?), place: PromptPanelPlace
    ) {
        guard wanted else {
            shown = nil
            panel.orderOut(nil)
            return
        }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        if let shown, shown.place == place {
            // Where the user has dragged it, if they have. It moves only to make room for what it
            // has to say, on the screen it came up on.
            if shown.frame.size != size {
                // By its top, which stays when the window grows with what is in it by itself.
                let dragged = CGVector(
                    dx: panel.frame.minX - shown.frame.minX, dy: panel.frame.maxY - shown.frame.maxY)
                put(place, size, on: shown.screen, dragged: dragged)
            }
        } else {
            put(place, size, on: screen())
        }
        // In front of all, and without taking the keys from the app the user is in.
        panel.orderFrontRegardless()
    }

    private func put(_ place: PromptPanelPlace, _ size: CGSize, on screen: CGRect, dragged: CGVector = .zero) {
        let frame = place.frame(of: size, on: screen)
        shown = (place, screen, frame)
        panel.setFrame(frame.offsetBy(dx: dragged.dx, dy: dragged.dy), display: true)
    }
}
