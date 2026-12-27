import Foundation

/// Changes to the reflector's configuration file that leave the rest of it as it is: its
/// comments, its order, its spacing. The file is TOML, and only as much of TOML is read here
/// as it takes to tell where the keys of the top level are.
public enum ConfigEdit {
    public enum Outcome: Equatable, Sendable {
        /// The file turns the control socket on already, with `true` or with a path.
        case alreadyOn
        /// The file's text with the control socket turned on.
        case changed(String)
    }

    public enum Failure: Error, Equatable, Sendable {
        /// The file sets `control_socket` to something that is neither on nor off, on the line
        /// with this number, counted from one.
        case notUnderstood(line: Int)
    }

    private static let key = "control_socket"

    /// Turns the control socket on, with `control_socket = true`. A line that sets it to
    /// `false` gets `true` in its place; else a line that has it commented out, as the starter
    /// configuration has, is uncommented; else a line is added after the last key of the top
    /// level, before the first table.
    public static func turningOnControlSocket(in text: String) throws -> Outcome {
        var lines = text.components(separatedBy: "\n")
        let ending = lines.first?.hasSuffix("\r") == true ? "\r" : ""
        var reader = Reader()
        var set: Int?
        var commented: Int?
        var lastOfTopLevel: Int?
        var firstTable: Int?

        for (index, raw) in lines.enumerated() {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if reader.isBetweenValues {
                if trimmed.hasPrefix("[") {
                    firstTable = index
                    break
                }
                if trimmed.hasPrefix("#") {
                    if commented == nil, isCommentedOut(trimmed) { commented = index }
                } else if !trimmed.isEmpty {
                    lastOfTopLevel = index
                    if set == nil, value(of: line) != nil { set = index }
                }
            } else {
                // Inside a value that goes over several lines.
                lastOfTopLevel = index
            }
            reader.read(line)
        }

        if let set {
            let line = lines[set]
            guard let value = value(of: line) else { return .alreadyOn }
            // The end of the line may have a carriage return, which stays.
            let word = line[value].prefix { $0 != "#" }.trimmingCharacters(in: .whitespacesAndNewlines)
            if word == "true" || word.hasPrefix("\"") || word.hasPrefix("'") { return .alreadyOn }
            guard word == "false", let range = line.range(of: "false", range: value) else {
                throw Failure.notUnderstood(line: set + 1)
            }
            lines[set] = line.replacingCharacters(in: range, with: "true")
        } else if let commented {
            let line = lines[commented]
            guard let hash = line.firstIndex(of: "#") else { return .alreadyOn }
            var rest = line[line.index(after: hash)...]
            if rest.hasPrefix(" ") { rest = rest.dropFirst() }
            lines[commented] = String(line[..<hash]) + rest
        } else {
            let at = lastOfTopLevel.map { $0 + 1 } ?? firstTable ?? 0
            var added = ["\(key) = true\(ending)"]
            // Apart from a table that follows, and from a comment that comes before.
            if at < lines.count, !isBlank(lines[at]) { added.append(ending) }
            if lastOfTopLevel == nil, at > 0, !isBlank(lines[at - 1]) {
                added.insert(ending, at: 0)
            }
            lines.insert(contentsOf: added, at: at)
        }
        return .changed(lines.joined(separator: "\n"))
    }

    private static func isBlank(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Where the value is on a line that sets the key, if the line does.
    private static func value(of line: String) -> Range<String.Index>? {
        var rest = line[...].drop { $0 == " " || $0 == "\t" }
        for name in [key, "\"\(key)\"", "'\(key)'"] where rest.hasPrefix(name) {
            rest = rest.dropFirst(name.count).drop { $0 == " " || $0 == "\t" }
            guard rest.hasPrefix("=") else { return nil }
            return rest.index(after: rest.startIndex)..<line.endIndex
        }
        return nil
    }

    /// Whether a comment is the key turned on, and nothing else: `# control_socket = true`.
    private static func isCommentedOut(_ comment: String) -> Bool {
        let inside = String(comment.dropFirst()).trimmingCharacters(in: .whitespaces)
        guard let value = value(of: inside) else { return false }
        return inside[value].prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces) == "true"
    }

    /// Reads lines to know whether the next one starts between two values, or inside one: in
    /// a string of several lines, or in an array or a table that isn't closed yet.
    private struct Reader {
        private var depth = 0
        private var multiline: Character?

        var isBetweenValues: Bool { depth == 0 && multiline == nil }

        mutating func read(_ line: String) {
            var rest = line[...]
            while let character = rest.first {
                if let quote = multiline {
                    if rest.hasPrefix(String(repeating: quote, count: 3)) {
                        multiline = nil
                        rest = rest.dropFirst(3)
                    } else {
                        // A backslash takes the next character with it, in a basic string.
                        rest = rest.dropFirst(quote == "\"" && character == "\\" ? 2 : 1)
                    }
                    continue
                }
                switch character {
                case "#":
                    return
                case "\"", "'":
                    if rest.hasPrefix(String(repeating: character, count: 3)) {
                        multiline = character
                        rest = rest.dropFirst(3)
                    } else {
                        rest = rest.dropFirst()
                        while let inside = rest.first, inside != character {
                            rest = rest.dropFirst(character == "\"" && inside == "\\" ? 2 : 1)
                        }
                        rest = rest.dropFirst()
                    }
                case "[", "{":
                    depth += 1
                    rest = rest.dropFirst()
                case "]", "}":
                    depth = max(0, depth - 1)
                    rest = rest.dropFirst()
                default:
                    rest = rest.dropFirst()
                }
            }
        }
    }
}
