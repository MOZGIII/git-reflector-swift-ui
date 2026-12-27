import AppKit
import SwiftUI
import Testing

/// A view in a window of its own, off the screen, read and used as VoiceOver would: by what it
/// says and by the buttons it has. SwiftUI's elements answer to the names of NSAccessibility
/// without saying that they do, so they are asked by name.
final class Screen {
    private let window: NSWindow
    private let host: NSView
    /// How many there are. While there is one, SwiftUI is told that someone reads the screen:
    /// it makes the elements for nobody else.
    private static var open = 0 {
        didSet {
            guard (open == 0) != (oldValue == 0) else { return }
            NSApp.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: (open > 0) as NSNumber,
                with: "AXEnhancedUserInterface")
        }
    }

    init(_ view: some View, size: CGSize = CGSize(width: 700, height: 900)) {
        Self.open += 1
        window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -5000, y: -5000), size: size), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // In front, which a window off the screen never is: a pane that asks again and again
        // does so only there.
        host = NSHostingView(
            rootView: view.frame(width: size.width, height: size.height).environment(\.scenePhase, .active))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
    }

    func close() {
        window.contentView = nil
        window.close()
        Self.open -= 1
    }

    // MARK: - The elements

    private struct Element {
        var object: NSObject

        func ask(_ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
        }

        func isTrue(_ name: String) -> Bool {
            let selector = NSSelectorFromString(name)
            guard object.responds(to: selector) else { return false }
            typealias Question = @convention(c) (NSObject, Selector) -> Bool
            return unsafeBitCast(object.method(for: selector), to: Question.self)(object, selector)
        }

        var role: String { ask("accessibilityRole") as? String ?? "" }

        var words: [String] {
            ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { name in
                let answer = ask(name)
                return (answer as? NSAttributedString)?.string ?? answer as? String
            }.filter { !$0.isEmpty }
        }

        var children: [NSObject] {
            // A list has elements for its rows only while it is on the screen. Their views are
            // there all the same.
            if let table = object as? NSTableView {
                return (0..<table.numberOfRows).compactMap { table.rowView(atRow: $0, makeIfNecessary: true) }
            }
            let children = ask("accessibilityChildren") as? [NSObject] ?? []
            if children.isEmpty, let view = object as? NSView { return view.subviews }
            return children
        }
    }

    private var elements: [Element] {
        var found: [Element] = []
        func walk(_ object: NSObject, depth: Int) {
            guard depth < 60 else { return }
            let element = Element(object: object)
            found.append(element)
            for child in element.children { walk(child, depth: depth + 1) }
        }
        host.layoutSubtreeIfNeeded()
        walk(host, depth: 0)
        return found
    }

    /// All that the view says.
    var texts: [String] { elements.flatMap(\.words) }

    func says(_ text: String) -> Bool { texts.contains { $0.contains(text) } }

    // MARK: - The buttons

    private func button(_ name: String) -> Element? {
        elements.first {
            ["AXButton", "AXMenuButton", "AXPopUpButton", "AXLink"].contains($0.role) && $0.words.contains(name)
        }
    }

    func has(button name: String) -> Bool { button(name) != nil }
    func isEnabled(_ name: String) -> Bool { button(name)?.isTrue("isAccessibilityEnabled") ?? false }

    func press(_ name: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let button = try #require(button(name), "no button \(name) in \(texts)", sourceLocation: sourceLocation)
        #expect(button.isTrue("accessibilityPerformPress"), "\(name) wasn't pressed", sourceLocation: sourceLocation)
    }

    /// Flips a switch or a checkbox, counted from the top: the element has no name of its own.
    func flip(_ number: Int, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let switches = elements.filter { $0.role == "AXCheckBox" }
        try #require(number < switches.count, "\(switches.count) switches", sourceLocation: sourceLocation)
        #expect(switches[number].isTrue("accessibilityPerformPress"), sourceLocation: sourceLocation)
    }

    /// Waits for the view to say something: it is drawn anew in a later turn of the run loop.
    func waits(for text: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<200 {
            if says(text) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("\"\(text)\" isn't in \(texts)", sourceLocation: sourceLocation)
        throw NeverHappened()
    }
}
