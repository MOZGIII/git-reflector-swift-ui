import Foundation

/// What the reflector counted, read from the Prometheus text format that `GET /metrics` gives.
public struct Metrics: Sendable, Equatable {
    /// One line of the page: a name, the labels that tell it from the others of that name, and
    /// the number.
    public struct Sample: Sendable, Equatable {
        public var name: String
        public var labels: [String: String]
        public var value: Double

        public init(name: String, labels: [String: String] = [:], value: Double) {
            self.name = name
            self.labels = labels
            self.value = value
        }
    }

    /// How many times something took how long in all: what a histogram comes to.
    public struct Timing: Sendable, Equatable {
        public var count: Double
        public var sum: Double

        /// How long one took, taken over all of them, and nothing when there were none.
        public var mean: Double? { count > 0 ? sum / count : nil }

        public init(count: Double, sum: Double) {
            self.count = count
            self.sum = sum
        }
    }

    public var samples: [Sample]

    public init(samples: [Sample] = []) {
        self.samples = samples
    }

    /// Reads a page. A line that isn't a sample is passed over, as are the comments: what a
    /// metric is and is for is the reader's to know.
    public init(text: String) {
        samples = text.split(whereSeparator: \.isNewline).compactMap { Self.sample(of: $0) }
    }

    /// The number of the one sample of a name that has no labels to tell it from others.
    public func value(_ name: String) -> Double? {
        samples.first { $0.name == name }?.value
    }

    /// The samples of a name added up for each value of a label, in the order the page has them.
    public func sums(_ name: String, by label: String) -> [(label: String, value: Double)] {
        var order: [String] = []
        var sums: [String: Double] = [:]
        for sample in samples where sample.name == name {
            let key = sample.labels[label] ?? ""
            if sums[key] == nil { order.append(key) }
            sums[key, default: 0] += sample.value
        }
        return order.map { ($0, sums[$0] ?? 0) }
    }

    /// The first value of a label among the samples of a name.
    public func label(_ label: String, of name: String) -> String? {
        samples.first { $0.name == name && $0.labels[label] != nil }?.labels[label]
    }

    /// What the histogram of a name comes to, all of it.
    public func timing(_ name: String) -> Timing? {
        let all = timings(name, by: "")
        guard !all.isEmpty else { return nil }
        return Timing(count: all.reduce(0) { $0 + $1.timing.count }, sum: all.reduce(0) { $0 + $1.timing.sum })
    }

    /// What the histogram of a name comes to for each value of a label.
    public func timings(_ name: String, by label: String) -> [(label: String, timing: Timing)] {
        let counts = sums(name + "_count", by: label)
        let sums = Dictionary(self.sums(name + "_sum", by: label), uniquingKeysWith: +)
        return counts.map { ($0.label, Timing(count: $0.value, sum: sums[$0.label] ?? 0)) }
    }

    public static func == (a: Metrics, b: Metrics) -> Bool { a.samples == b.samples }

    // MARK: - Reading a line

    private static func sample(of line: Substring) -> Sample? {
        let line = line.drop(while: \.isWhitespace)
        guard let first = line.first, first != "#" else { return nil }
        guard let nameEnd = line.firstIndex(where: { $0 == "{" || $0.isWhitespace }) else { return nil }
        let name = String(line[..<nameEnd])
        var rest = line[nameEnd...]
        var labels: [String: String] = [:]
        if rest.first == "{" {
            rest = rest.dropFirst()
            while true {
                rest = rest.drop { $0.isWhitespace || $0 == "," }
                if rest.first == "}" {
                    rest = rest.dropFirst()
                    break
                }
                guard let equals = rest.firstIndex(of: "=") else { return nil }
                let key = rest[..<equals].trimmingCharacters(in: .whitespaces)
                rest = rest[rest.index(after: equals)...].drop(while: \.isWhitespace)
                guard rest.first == "\"" else { return nil }
                rest = rest.dropFirst()
                var value = ""
                var closed = false
                while let character = rest.first {
                    rest = rest.dropFirst()
                    if character == "\"" {
                        closed = true
                        break
                    }
                    guard character == "\\", let escaped = rest.first else {
                        value.append(character)
                        continue
                    }
                    rest = rest.dropFirst()
                    value.append(escaped == "n" ? "\n" : escaped)
                }
                guard closed else { return nil }
                labels[key] = value
            }
        }
        // The number, and after it there may be a time, which is of no use here.
        guard let number = rest.split(whereSeparator: \.isWhitespace).first, let value = Self.number(number) else {
            return nil
        }
        return Sample(name: name, labels: labels, value: value)
    }

    private static func number(_ text: Substring) -> Double? {
        switch text {
        case "+Inf", "Inf": .infinity
        case "-Inf": -.infinity
        case "NaN": .nan
        default: Double(text)
        }
    }
}
