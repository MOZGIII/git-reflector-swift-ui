import Foundation
import ReflectorKit
import Testing

/// The page of metrics, read.
@Suite struct ReadingMetrics {
    @Test func readsNamesLabelsAndNumbers() {
        let metrics = Metrics(
            text: """
                # HELP requests_total Requests that ended.
                # TYPE requests_total counter
                requests_total{service="git-upload-pack",decision="allow"} 12
                requests_total{ service = "none", decision="deny", } 3 1700000000000
                open 4
                small 1.5e-3

                """)
        #expect(
            metrics.samples == [
                .init(name: "requests_total", labels: ["service": "git-upload-pack", "decision": "allow"], value: 12),
                .init(name: "requests_total", labels: ["service": "none", "decision": "deny"], value: 3),
                .init(name: "open", value: 4),
                .init(name: "small", value: 0.0015),
            ])
        #expect(metrics.value("open") == 4)
        #expect(metrics.value("closed") == nil)
    }

    @Test func readsWhatALabelEscapes() {
        let metrics = Metrics(text: #"logins{identity="a \"quoted\" one, with {braces} and a \\"} 1"#)
        #expect(metrics.samples.first?.labels == ["identity": #"a "quoted" one, with {braces} and a \"#])
    }

    @Test func passesOverWhatIsNoSample() {
        let metrics = Metrics(text: "# only a comment\n\nbroken{label=\"open 1\nno_number\nfine 2\nwords here\n")
        #expect(metrics.samples == [.init(name: "fine", value: 2)])
    }

    @Test(arguments: [#"a{x} 1"#, #"a{x=1} 1"#, #"a{x="1} 1"#, #"a{x="1""#, "{x=\"1\"} 1", "a{"])
    func passesOverLabelsThatAreNone(line: String) {
        #expect(Metrics(text: line + "\nfine 2\n").value("fine") == 2)
        #expect(Metrics(text: line).value("a") == nil)
    }

    @Test func addsUpWhatHasNoSuchLabel() {
        let sums = Metrics(text: "a{x=\"1\"} 1\na 2\na{y=\"1\"} 3\n").sums("a", by: "x")
        #expect(sums.map(\.label) == ["1", ""])
        #expect(sums.map(\.value) == [1, 5])
    }

    @Test func readsNumbersThatAreNoNumbers() {
        let metrics = Metrics(text: "a +Inf\nb -Inf\nc NaN\n")
        #expect(metrics.value("a") == .infinity)
        #expect(metrics.value("b") == -.infinity)
        #expect(metrics.value("c")?.isNaN == true)
    }

    @Test func addsUpByALabel() {
        let metrics = Metrics(
            text: """
                requests_total{decision="allow",identity="alice"} 5
                requests_total{decision="deny",identity="ci"} 2
                requests_total{decision="allow",identity="ci"} 7
                """)
        let decisions = metrics.sums("requests_total", by: "decision")
        #expect(decisions.map(\.label) == ["allow", "deny"])
        #expect(decisions.map(\.value) == [12, 2])
        #expect(metrics.sums("requests_total", by: "identity").map(\.value) == [5, 9])
        #expect(metrics.sums("nothing", by: "decision").isEmpty)
    }

    @Test func takesAHistogramForWhatItComesTo() {
        let metrics = Metrics(
            text: """
                took_seconds_bucket{service="fetch",le="1"} 3
                took_seconds_bucket{service="fetch",le="+Inf"} 4
                took_seconds_sum{service="fetch"} 6
                took_seconds_count{service="fetch"} 4
                took_seconds_sum{service="push"} 0
                took_seconds_count{service="push"} 0
                """)
        let timings = metrics.timings("took_seconds", by: "service")
        #expect(timings.map(\.label) == ["fetch", "push"])
        #expect(timings.first?.timing == Metrics.Timing(count: 4, sum: 6))
        #expect(timings.first?.timing.mean == 1.5)
        // None took any time: there is no saying how long one takes.
        #expect(timings.last?.timing.mean == nil)
        #expect(metrics.timing("took_seconds") == Metrics.Timing(count: 4, sum: 6))
        #expect(metrics.timing("nothing_seconds") == nil)
    }
}
