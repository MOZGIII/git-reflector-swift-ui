import Foundation
import ReflectorKit
import Testing

@testable import GitReflector

/// What the reflector counted, as the Metrics pane has it.
@MainActor
@Suite struct ShowingMetrics {
    typealias Count = ReflectorCounts.Count

    @Test func sortsWhatWasCountedIntoThePane() {
        let counts = ReflectorCounts(Fixture.metrics)
        #expect(counts.openConnections == 3)
        #expect(counts.version == "0.4.2")
        #expect(counts.configurationLoaded == nil)
        #expect(
            counts.requests == [
                Count(id: "allow", value: 4610), Count(id: "deny", value: 7), Count(id: "error", value: 2),
            ])
        // Who asks the most comes first.
        #expect(counts.identities == [Count(id: "ci", value: 3317), Count(id: "alice", value: 1302)])
        #expect(counts.services.map(\.id) == ["git-upload-pack", "git-receive-pack", "none"])
        #expect(counts.services.map(\.requests) == [4514, 103, 2])
        #expect(counts.services.first?.seconds == 0.75)
        // Nothing says how long those for no service took.
        #expect(counts.services.last?.seconds == nil)
        #expect(counts.requestTotal == 4619)
        #expect(counts.relayedTotal == 734_003_200 + 52_143_783_936)
        #expect(counts.requestTime == (3385.5 + 252.35) / 4617)
        #expect(counts.upstreamConnectTime == 0.32)
        #expect(counts.relayed.map(\.id) == ["to_upstream", "to_client"])
        #expect(!counts.isEmpty)
    }

    @Test func hasNothingOfAReflectorThatCountsNothing() {
        #expect(ReflectorCounts(Metrics(text: "")).isEmpty)
        // What another program counts is not the reflector's.
        #expect(ReflectorCounts(Metrics(text: "process_open_fds 12\n")).isEmpty)
    }

    @Test func tellsWhenTheConfigurationWasLoaded() {
        let counts = ReflectorCounts(Metrics(text: "git_reflector_config_last_reload_timestamp_seconds 1780000000\n"))
        #expect(counts.configurationLoaded == Date(timeIntervalSince1970: 1_780_000_000))
        #expect(!counts.isEmpty)
    }

    @Test func saysTheReflectorsWordsItsOwnWay() {
        #expect(ReflectorCounts.title(of: "allow") == "Allowed")
        #expect(ReflectorCounts.title(of: "identity_over_limit") == "Identity over its limit")
        #expect(ReflectorCounts.title(of: "to_client") == "To clients")
        // A newer reflector's word stays as it is.
        #expect(ReflectorCounts.title(of: "from_the_future") == "from_the_future")
    }

    @Test func writesNumbersToBeRead() {
        #expect(ReflectorCounts.count(4610) == 4610.formatted())
        #expect(ReflectorCounts.bytes(734_003_200) == Int64(734_003_200).formatted(.byteCount(style: .binary)))
        #expect(ReflectorCounts.time(0.75).contains("750"))
        #expect(ReflectorCounts.time(2.45).contains("450"))
        #expect(ReflectorCounts.time(.nan) == "–")
        #expect(ReflectorCounts.time(.infinity) == "–")
    }

    @Test func listsEveryMetricAsItIs() {
        let rows = AllMetrics.rows(of: Fixture.metrics, matching: "")
        #expect(rows.count == Fixture.metrics.samples.count)
        // As a query for it is written, so that it can be taken to where queries are made.
        #expect(
            rows.first?.series
                == #"git_reflector_requests_total{decision="allow",identity="alice",service="git-upload-pack"}"#)
        #expect(rows.first { $0.series == "git_reflector_connections_open" }?.value == "3")
        let odd = Metrics.Sample(name: "logins", labels: ["identity": "a \"b\" \\ c\nd"], value: 1)
        #expect(AllMetrics.series(of: odd) == #"logins{identity="a \"b\" \\ c\nd"}"#)
        #expect(rows.first?.value == "1204")
        #expect(AllMetrics.number(52_143_783_936) == "52143783936")
        #expect(AllMetrics.number(3385.5) == "3385.5")
        #expect(AllMetrics.number(.infinity) == "+Inf")

        // Every word of a search has to be there, in the name or in a label.
        #expect(AllMetrics.rows(of: Fixture.metrics, matching: "requests ALICE").count == 3)
        #expect(
            AllMetrics.rows(of: Fixture.metrics, matching: "build").map(\.series)
                == [#"git_reflector_build_info{version="0.4.2"}"#])
        #expect(AllMetrics.rows(of: Fixture.metrics, matching: "nothing like it").isEmpty)
    }

    @Test func asksTheReflectorWhatItCounted() async throws {
        let harness = Harness()
        let model = harness.model()
        #expect(model.counts == nil)

        harness.reflector.metrics = Fixture.metrics
        await model.refreshMetrics()
        #expect(model.counts == ReflectorCounts(Fixture.metrics))
        #expect(model.metrics == Fixture.metrics)
        #expect(model.metricsFailure == nil)
        #expect(harness.reflector.metricsAsked == 1)
        // Asked for over and over, it is no request to show for.
        #expect(harness.reflector.requests.isEmpty)
    }

    @Test func keepsWhatItHasWhenTheReflectorCantSay() async throws {
        let harness = Harness()
        let model = harness.model()
        harness.reflector.metrics = Fixture.metrics
        await model.refreshMetrics()

        harness.reflector.refuse(with: Failure(description: "the reflector is busy"))
        await model.refreshMetrics()
        #expect(model.counts == ReflectorCounts(Fixture.metrics))
        #expect(model.metricsFailure == "the reflector is busy")
    }
}
