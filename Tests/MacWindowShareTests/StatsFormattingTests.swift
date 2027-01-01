import Testing
@testable import MacWindowShare
@testable import Shared

@Suite struct StatsFormattingTests {

    @Test func fpsIsShownWithOneDecimal() {
        #expect(StatsFormat.fps(29.6) == "29.6 fps")
        #expect(StatsFormat.fps(60) == "60.0 fps")
    }

    @Test func bitrateIsShownInMbps() {
        #expect(StatsFormat.bitrate(kbps: 10240) == "10.2 Mbps")
        #expect(StatsFormat.bitrate(kbps: 0) == "0.0 Mbps")
    }

    @Test func latencyIsShownInMilliseconds() {
        #expect(StatsFormat.latency(ms: 42) == "42 ms")
    }
}
