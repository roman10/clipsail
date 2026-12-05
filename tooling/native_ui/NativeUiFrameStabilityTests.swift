import XCTest
import Foundation

/// Pure geometry: Root extracts exact proposed NativeUiGeometry for Mac tests.
/// No AX mocks, native gestures or fabricated native acceptance.
final class NativeUiFrameStabilityTests: XCTestCase {
    func testActualTraceOwnerResiduesAreEquivalentButMovingTargetIsNot() {
        let anchor = CGRect(x: 0, y: 123.51999918619794, width: 390, height: 582.47998046874977)
        let observations = [
            CGRect(x: 0, y: 123.51999918619799, width: 390, height: 582.47998046874989),
            CGRect(x: 0, y: 123.51999918619788, width: 390, height: 582.47998046874989),
            CGRect(x: 0, y: 123.51999918619788, width: 390, height: 582.47998046875),
        ]
        for frame in observations {
            XCTAssertNotEqual(frame, anchor)
            XCTAssertTrue(NativeUiGeometry.framesEquivalent(frame, to: anchor))
            XCTAssertTrue(NativeUiGeometry.framesEquivalent(anchor, to: frame))
        }
        let first = CGRect(x: 24, y: 683.331787109375, width: 342, height: 22.668294270833371)
        let later = CGRect(x: 24, y: 682.36873372395837, width: 342, height: 23.631266276041629)
        XCTAssertFalse(NativeUiGeometry.framesEquivalent(first, to: later))
    }

    func testEightULPBoundaryPerComponentRefusesNineULPAndRealMotion() {
        let base: CGFloat = 100
        let anchor = CGRect(x: base, y: base, width: base, height: base)
        for index in 0..<4 {
            for direction in [CGFloat(-1), CGFloat(1)] {
                var eight = [base, base, base, base]
                var nine = eight
                eight[index] += direction * base.ulp * 8
                nine[index] += direction * base.ulp * 9
                XCTAssertTrue(NativeUiGeometry.framesEquivalent(CGRect(x: eight[0], y: eight[1], width: eight[2], height: eight[3]), to: anchor))
                XCTAssertFalse(NativeUiGeometry.framesEquivalent(CGRect(x: nine[0], y: nine[1], width: nine[2], height: nine[3]), to: anchor))
            }
        }
        for delta in [CGFloat(0.000000001), 0.000001, 0.01, 1] {
            XCTAssertFalse(NativeUiGeometry.framesEquivalent(CGRect(x: base, y: base + delta, width: base, height: base), to: anchor))
            XCTAssertFalse(NativeUiGeometry.framesEquivalent(CGRect(x: base, y: base, width: base, height: base - delta), to: anchor))
        }
    }

    func testOriginalAnchorDoesNotWalkWithIndividuallyCloseFrames() {
        let base: CGFloat = 100
        let anchor = CGRect(x: 24, y: base, width: 342, height: 48)
        let within = CGRect(x: 24, y: base + base.ulp * 8, width: 342, height: 48)
        let drifted = CGRect(x: 24, y: base + base.ulp * 16, width: 342, height: 48)
        XCTAssertTrue(NativeUiGeometry.framesEquivalent(within, to: anchor))
        XCTAssertTrue(NativeUiGeometry.framesEquivalent(drifted, to: within))
        // Wait/reveal keep anchor unchanged throughout the 320ms interval.
        XCTAssertFalse(NativeUiGeometry.framesEquivalent(drifted, to: anchor))
    }

    func testPositiveStabilityRejectsInvalidAndEmptyFrames() {
        let anchor = CGRect(x: 24, y: 100, width: 342, height: 48)
        let invalid = [CGRect.zero, CGRect.null, CGRect.infinite,
            CGRect(x: 24, y: 100, width: 0, height: 48),
            CGRect(x: 24, y: 100, width: -1, height: 48),
            CGRect(x: CGFloat.nan, y: 100, width: 342, height: 48),
            CGRect(x: 24, y: CGFloat.infinity, width: 342, height: 48),
            CGRect(x: 24, y: 100, width: CGFloat.infinity, height: 48),
            CGRect(x: 24, y: 100, width: 342, height: CGFloat.nan)]
        for frame in invalid {
            XCTAssertFalse(NativeUiGeometry.framesEquivalent(frame, to: anchor))
            XCTAssertFalse(NativeUiGeometry.framesEquivalent(anchor, to: frame))
            XCTAssertFalse(NativeUiGeometry.framesEquivalent(frame, to: frame))
        }
    }

    func testRevealLazySentinelsStayExplicitAndCannotBecomeActionGeometry() {
        XCTAssertTrue(NativeUiGeometry.revealTargetFramesEquivalent(nil, to: nil))
        XCTAssertTrue(NativeUiGeometry.revealTargetFramesEquivalent(.zero, to: .zero))
        XCTAssertFalse(NativeUiGeometry.revealTargetFramesEquivalent(nil, to: .zero))
        XCTAssertFalse(NativeUiGeometry.revealTargetFramesEquivalent(.zero, to: nil))
        let real = CGRect(x: 24, y: 100, width: 342, height: 48)
        XCTAssertFalse(NativeUiGeometry.revealTargetFramesEquivalent(real, to: .zero))
        XCTAssertFalse(NativeUiGeometry.revealTargetFramesEquivalent(.zero, to: real))
        XCTAssertFalse(NativeUiGeometry.revealTargetFramesEquivalent(.null, to: .null))
        XCTAssertTrue(NativeUiGeometry.revealTargetFramesEquivalent(real, to: real))
        XCTAssertFalse(NativeUiGeometry.framesEquivalent(.zero, to: .zero))
    }
}
