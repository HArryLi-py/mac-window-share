import CoreGraphics
import Testing
@testable import MacWindowShare
import Shared

@Suite struct DisplayLinkTests {
    private let main = CGRect(x: 0, y: 0, width: 1200, height: 800)
    private let left = CGRect(x: -800, y: -200, width: 800, height: 600)
    private let above = CGRect(x: 200, y: -900, width: 600, height: 900)

    @Test func automaticSelectionUsesOuterEdges() {
        let screens = [above, main, left]
        #expect(CursorBoundary.linkedFrame(edge: .left, screens: screens, preferred: nil) == left)
        #expect(CursorBoundary.linkedFrame(edge: .right, screens: screens, preferred: nil) == main)
    }

    @Test func manualSelectionAppliesOnlyWhileConnected() {
        let screens = [main, left, above]
        #expect(CursorBoundary.linkedFrame(edge: .left, screens: screens, preferred: above) == above)
        #expect(CursorBoundary.linkedFrame(edge: .right, screens: screens, preferred: above) == above)
        #expect(CursorBoundary.linkedFrame(edge: .left, screens: [main, left], preferred: above) == left)
    }

    @Test func alignedEdgesPreferFirstDisplay() {
        let lower = main.offsetBy(dx: 0, dy: main.height)
        #expect(CursorBoundary.linkedFrame(edge: .right, screens: [main, lower], preferred: nil) == main)
    }

    @Test func travelAcrossSeamsPreservesFractionalMovement() {
        let screens = [main, left, above]
        let start = CGPoint(x: 10, y: 100)
        let west = CursorBoundary.move(start, dx: -30.5, dy: -120, screens: screens)
        #expect(west == CGPoint(x: -20.5, y: -20))
        #expect(CursorBoundary.move(west, dx: 30.5, dy: 120, screens: screens) == start)
        let north = CursorBoundary.move(CGPoint(x: 300, y: 10), dx: 0, dy: -20, screens: screens)
        #expect(north == CGPoint(x: 300, y: -10))
    }

    @Test func gapsProjectToClosestDisplayEvenWhenItIsNotTheStartingScreen() {
        let screens = [main, left]
        let start = CGPoint(x: 10, y: 400)
        let nearLeft = CursorBoundary.move(start, dx: -110, dy: 20, screens: screens)
        #expect(nearLeft == CGPoint(x: -100, y: 400))
        let nearMain = CursorBoundary.move(start, dx: -30, dy: 100, screens: screens)
        #expect(nearMain == CGPoint(x: 0, y: 500))
    }

    @Test func clampToNegativeCornerAndHandleMissingGeometry() {
        let start = CGPoint(x: 40, y: 50)
        let corner = CursorBoundary.move(start, dx: -1000, dy: -500, screens: [main, left])
        #expect(corner == left.origin)
        #expect(CursorBoundary.move(start, dx: 1, dy: 1, screens: []) == start)
        #expect(CursorBoundary.move(start, dx: .nan, dy: 1, screens: [main]) == start)
    }
}
