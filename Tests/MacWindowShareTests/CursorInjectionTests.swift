import Testing
import CoreGraphics
@testable import MacWindowShare
@testable import Shared

@Suite struct CursorInjectionTests {

    private let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)

    @Test func warpClampsAtScreenEdges() {
        let point = RemoteInputInjector.clamped(CGPoint(x: -10, y: 1200), in: screen)
        #expect(point.x == 0)
        #expect(point.y == 956)
    }

    @Test func deltaMovementAccumulates() {
        let moved = RemoteInputInjector.moved(CGPoint(x: 700, y: 500),
                                              by: 100, dy: -50, in: screen)
        #expect(moved == CGPoint(x: 800, y: 450))
    }

    @Test func deltaMovementPinsAtEdges() {
        let moved = RemoteInputInjector.moved(CGPoint(x: 5, y: 5),
                                              by: -100, dy: -100, in: screen)
        #expect(moved == CGPoint(x: 0, y: 0))
    }

    @Test func setCursorIsUsedAsTheStartingPoint() {
        let injector = RemoteInputInjector()
        injector.setCursor(CGPoint(x: 200, y: 300))
        let moved = injector.nextCursorPosition(by: 10, dy: 10, screen: screen)
        #expect(moved == CGPoint(x: 210, y: 310))
    }
}