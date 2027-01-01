import Testing
import CoreGraphics
@testable import MacWindowShare

@Suite struct ClientWindowSizerTests {

    @Test func convertsPixelsToPointsOnRetina() {
        let size = ClientWindowSizer.pointSize(
            forPixelSize: CGSize(width: 1600, height: 1200),
            backingScale: 2
        )
        #expect(size == CGSize(width: 800, height: 600))
    }

    @Test func keepsPixelSizeOnNonRetinaDisplay() {
        let size = ClientWindowSizer.pointSize(
            forPixelSize: CGSize(width: 800, height: 600),
            backingScale: 1
        )
        #expect(size == CGSize(width: 800, height: 600))
    }

    @Test func toleratesNonPositiveScale() {
        let size = ClientWindowSizer.pointSize(
            forPixelSize: CGSize(width: 800, height: 600),
            backingScale: 0
        )
        #expect(size == CGSize(width: 800, height: 600))
    }
}