@testable import AppBundle
import AppKit
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct FrameAlreadyAppliedTest {
    @Test func testMatchingFrameIsAlreadyApplied() {
        assertTrue(isFrameAlreadyApplied(
            Point(x: 10, y: 20),
            CGSize(width: 300, height: 200),
            currentTopLeft: { Point(x: 10, y: 20) },
            currentSize: { CGSize(width: 300, height: 200) },
        ))
    }

    // AX frames are integral, layout may produce fractional values
    @Test func testSubPixelDifferenceIsAlreadyApplied() {
        assertTrue(isFrameAlreadyApplied(
            Point(x: 10.4, y: 19.6),
            CGSize(width: 300.5, height: 199.5),
            currentTopLeft: { Point(x: 10, y: 20) },
            currentSize: { CGSize(width: 300, height: 200) },
        ))
    }

    @Test func testDifferentPositionOrSizeIsNotApplied() {
        assertEquals(isFrameAlreadyApplied(
            Point(x: 11, y: 20),
            CGSize(width: 300, height: 200),
            currentTopLeft: { Point(x: 10, y: 20) },
            currentSize: { CGSize(width: 300, height: 200) },
        ), false)
        assertEquals(isFrameAlreadyApplied(
            Point(x: 10, y: 20),
            CGSize(width: 301, height: 200),
            currentTopLeft: { Point(x: 10, y: 20) },
            currentSize: { CGSize(width: 300, height: 200) },
        ), false)
    }

    // A failed AX read must never be mistaken for "already there"
    @Test func testUnreadableFrameIsNotApplied() {
        assertEquals(isFrameAlreadyApplied(
            Point(x: 10, y: 20),
            nil,
            currentTopLeft: { nil },
            currentSize: { CGSize(width: 300, height: 200) },
        ), false)
    }

    // Hiding in a corner moves without resizing: the size is neither compared nor read
    @Test func testNilComponentIsNotRead() {
        assertTrue(isFrameAlreadyApplied(
            Point(x: 10, y: 20),
            nil,
            currentTopLeft: { Point(x: 10, y: 20) },
            currentSize: { Issue.record(Comment(rawValue: "size must not be read")); return nil },
        ))
    }
}
