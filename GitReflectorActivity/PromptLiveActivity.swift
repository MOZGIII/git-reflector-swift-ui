import ActivityKit
import SwiftUI
import WidgetKit

@main
struct GitReflectorActivityBundle: WidgetBundle {
    var body: some Widget {
        PromptLiveActivity()
        NoticeLiveActivity()
    }
}

/// An unknown key or a refused request, by the menu bar: what it is, and a button to see it
/// in the app and one to put it away.
struct NoticeLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NoticeActivityAttributes.self) { context in
            NoticeActivityView(attributes: context.attributes)
                .padding(12)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.attributes.symbol)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    NoticeActivityView(attributes: context.attributes)
                }
            } compactLeading: {
                Image(systemName: context.attributes.symbol)
            } compactTrailing: {
                EmptyView()
            } minimal: {
                Image(systemName: context.attributes.symbol)
            }
        }
    }
}

struct NoticeActivityView: View {
    var attributes: NoticeActivityAttributes

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(attributes.title, systemImage: attributes.symbol)
                .font(.headline)
                .lineLimit(1)
            Text(attributes.subtitle)
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
            Text(attributes.body)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 8) {
                Spacer(minLength: 8)
                button("Dismiss", shows: false)
                    .background(.white.opacity(0.16), in: Capsule())
                button("Show", shows: true)
                    .background(.blue, in: Capsule())
            }
            .padding(.top, 3)
        }
    }

    /// A link drawn as a button: see `PromptActivityLink` for why it isn't one.
    private func button(_ title: LocalizedStringKey, shows: Bool) -> some View {
        Link(destination: PromptActivityLink.url(notice: attributes.name, shows: shows, token: attributes.token)) {
            Text(title)
                .font(.callout.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
    }
}

/// A prompt that waits, as macOS shows it by the menu bar: who wants what, how long there is
/// left, and a button for each answer.
struct PromptLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PromptActivityAttributes.self) { context in
            PromptActivityView(attributes: context.attributes, state: context.state)
                .padding(12)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.attributes.symbol)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    PromptCountdown(until: context.state.expiresAt)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    PromptActivityView(attributes: context.attributes, state: context.state)
                }
            } compactLeading: {
                Image(systemName: context.attributes.symbol)
            } compactTrailing: {
                PromptCountdown(until: context.state.expiresAt)
            } minimal: {
                Image(systemName: context.attributes.symbol)
            }
        }
    }
}

extension PromptActivityAttributes {
    var symbol: String { verb == "push" ? "arrow.up.circle.fill" : "arrow.down.circle.fill" }
}

struct PromptCountdown: View {
    var until: Date

    var body: some View {
        Text(timerInterval: Date.now...max(Date.now, until), countsDown: true)
            .monospacedDigit()
            .frame(maxWidth: 44)
    }
}

struct PromptActivityView: View {
    var attributes: PromptActivityAttributes
    var state: PromptActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(attributes.identity) wants to \(attributes.verb)")
                .font(.headline)
                .lineLimit(1)
            Text(attributes.repository)
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
            // A line of its own: beside the buttons there is no room for an address.
            Group {
                if let reflector = attributes.reflector {
                    Text("\(reflector) · From \(attributes.peer)")
                } else {
                    Text("From \(attributes.peer)")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Text("Refused in")
                        .lineLimit(1)
                        .fixedSize()
                    PromptCountdown(until: state.expiresAt)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                answer("Deny", allows: false)
                    .background(.white.opacity(0.16), in: Capsule())
                answer("Allow", allows: true)
                    .background(.blue, in: Capsule())
            }
            .padding(.top, 3)
        }
    }

    /// A link drawn as a button: see `PromptActivityLink` for why it isn't one.
    private func answer(_ title: LocalizedStringKey, allows: Bool) -> some View {
        Link(destination: PromptActivityLink.url(prompt: attributes.prompt, allows: allows, token: attributes.token)) {
            Text(title)
                .font(.callout.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
    }
}
