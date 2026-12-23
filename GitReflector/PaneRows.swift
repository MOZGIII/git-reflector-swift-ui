import SwiftUI

/// Rows of settings on a rounded ground, with lines between them and an optional title: the
/// look of a grouped form. A form itself measures each of its rows several ways whenever it
/// is laid out, which showed as a pause on the way into a pane or a tab of Settings; this
/// lays its rows out once.
struct PaneSection<Content: View, Footer: View>: View {
    var title: LocalizedStringKey?
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer

    init(
        _ title: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.headline)
                    .padding(.horizontal, PaneRowMetrics.inset)
            }
            VStack(alignment: .leading, spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        row
                        if row.id != rows.last?.id {
                            Divider().padding(.horizontal, PaneRowMetrics.inset)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            footer.padding(.horizontal, PaneRowMetrics.inset)
        }
    }
}

extension PaneSection where Footer == EmptyView {
    init(_ title: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, content: content) { EmptyView() }
    }
}

enum PaneRowMetrics {
    static let inset: CGFloat = 12
}

extension View {
    /// The room a row of a ``PaneSection`` has around it, for a row that isn't a ``PaneRow``.
    func paneRowPadding() -> some View {
        padding(.horizontal, PaneRowMetrics.inset).padding(.vertical, 8)
    }
}

/// A row of a ``PaneSection``: what it is on the left, and what it has on the right.
struct PaneRow<Label: View, Content: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    @ViewBuilder var label: Label
    @ViewBuilder var content: Content

    init(@ViewBuilder label: () -> Label, @ViewBuilder content: () -> Content) {
        self.label = label()
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            // A form greys the name of a setting that can't be changed, and so does this.
            label.opacity(isEnabled ? 1 : 0.4)
            Spacer(minLength: 0)
            content
        }
        .paneRowPadding()
        .frame(minHeight: 36)
    }
}

extension PaneRow where Label == Text {
    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(label: { Text(title) }, content: content)
    }
}

/// A row with a switch.
struct PaneToggle: View {
    var title: LocalizedStringKey
    @Binding var isOn: Bool

    init(_ title: LocalizedStringKey, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        PaneRow(title) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}

/// A row with a menu to pick one of a few from.
struct PanePicker<Value: Hashable, Options: View>: View {
    var title: LocalizedStringKey
    @Binding var selection: Value
    @ViewBuilder var options: Options

    init(_ title: LocalizedStringKey, selection: Binding<Value>, @ViewBuilder options: () -> Options) {
        self.title = title
        _selection = selection
        self.options = options()
    }

    var body: some View {
        PaneRow(title) {
            Picker(title, selection: $selection) { options }
                .labelsHidden()
                .fixedSize()
        }
    }
}

/// The smaller, greyer words under or beside a setting that say what it does.
struct PaneNote: View {
    var text: LocalizedStringKey

    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A tab of Settings: its sections one under another, as tall as they come to, which is what
/// the window takes for its height.
struct SettingsPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 18) { content }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}
