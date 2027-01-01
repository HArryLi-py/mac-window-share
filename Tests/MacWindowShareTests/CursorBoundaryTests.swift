import Testing
import CoreGraphics
@testable import MacWindowShare
@testable import Shared

@Suite struct CursorBoundaryTests {

    private let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)

    @Test func exitEdgeIsTheEnterEdge() {
        #expect(CursorBoundary.isAtExitEdge(CGPoint(x: 1470, y: 400), screen: screen, edge: .right))
        #expect(!CursorBoundary.isAtExitEdge(CGPoint(x: 1400, y: 400), screen: screen, edge: .right))
        #expect(CursorBoundary.isAtExitEdge(CGPoint(x: 0, y: 400), screen: screen, edge: .left))
    }

    @Test func pointOutsideVerticalRangeIsNotAtEdge() {
        #expect(!CursorBoundary.isAtExitEdge(CGPoint(x: 1470, y: 1200), screen: screen, edge: .right))
        #expect(!CursorBoundary.isAtExitEdge(CGPoint(x: 0, y: -100), screen: screen, edge: .left))
    }

    @Test func thresholdControlsTolerance() {
        #expect(CursorBoundary.isAtExitEdge(CGPoint(x: 1468, y: 400), screen: screen, edge: .right, threshold: 2))
        #expect(!CursorBoundary.isAtExitEdge(CGPoint(x: 1467, y: 400), screen: screen, edge: .right, threshold: 2))
    }
}