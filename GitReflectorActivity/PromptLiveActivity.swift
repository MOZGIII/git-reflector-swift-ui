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
