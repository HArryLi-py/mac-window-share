import Testing
@testable import MacWindowShare

@Suite struct AdaptiveQualityTests {

    @Test func congestionLowersBitrate() {
        var controller = AdaptiveQualityController(initialBitrate: 10_000_000)
        for _ in 0..<10 {
            controller.record(queueDepth: 20)
        }
        #expect(controller.recommendedBitrate < 10_000_000)
        #expect(controller.recommendedFPS == 30)
    }

    @Test func sustainedCongestionLowersFPSAtTheBitrateFloor() {
        var controller = AdaptiveQualityController(initialBitrate: 4_000_000)
        for _ in 0..<40 {
            controller.record(queueDepth: 20)
        }
        #expect(controller.recommendedBitrate == 4_000_000)
        #expect(controller.recommendedFPS < 30)
    }

    @Test func headroomRestoresBitrate() {
        var controller = AdaptiveQualityController(initialBitrate: 4_000_000)
        for _ in 0..<30 {
            controller.record(queueDepth: 0)
        }
        #expect(controller.recommendedBitrate > 4_000_000)
    }

    @Test func decodeFailureRequestsKeyframe() {
        var controller = AdaptiveQualityController(initialBitrate: 10_000_000)
        controller.recordDecodeFailure()
        #expect(controller.shouldRequestKeyframe)
        controller.clearKeyframeRequest()
        #expect(!controller.shouldRequestKeyframe)
    }
}
@Suite struct AdaptiveRecoveryTests {
    @Test func recoveryReturnsToTheConfiguredMaximum() {
        var controller = AdaptiveQualityController(initialBitrate: 10_000_000, maxFPS: 60)
        for _ in 0..<60 { controller.record(queueDepth: 20) }
        #expect(controller.recommendedFPS < 60)
        for _ in 0..<60 { controller.record(queueDepth: 0) }
        #expect(controller.recommendedFPS == 60)
    }
}
