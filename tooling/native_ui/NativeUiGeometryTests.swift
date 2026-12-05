import XCTest
import Foundation

/// Pure host geometry tests. No XCUIApplication, AX query, device or gesture.
/// Root extracts the exact NativeUiGeometry fragment for Mac host tests and
/// registers these methods; full NativeUi.swift gets a separate iOS typecheck.
final class NativeUiGeometryTests: XCTestCase {
    private let viewport = CGRect(x: 0, y: 0, width: 390, height: 844)
    private let filledButtonMinimum = CGSize(width: 48, height: 52)

    func testObservedSevenPointContinueFragmentDoesNotMeetFullButtonMinimum() {
        let clipped = CGRect(x: 24, y: 803, width: 342, height: 7)
        XCTAssertTrue(NativeUiGeometry.contains(clipped, in: viewport))
        XCTAssertFalse(NativeUiGeometry.contains(clipped, in: viewport, minimumSize: filledButtonMinimum))
        let full = CGRect(x: 24, y: 700, width: 342, height: 52)
        XCTAssertTrue(NativeUiGeometry.contains(full, in: viewport, minimumSize: filledButtonMinimum))
    }

    func testMinimumBoundaryRefusesRealDimensionDeficits() {
        XCTAssertTrue(NativeUiGeometry.contains(CGRect(x: 10, y: 10, width: 48, height: 52),
                                                in: viewport, minimumSize: filledButtonMinimum))
        XCTAssertFalse(NativeUiGeometry.contains(CGRect(x: 10, y: 10, width: 47.99, height: 52),
                                                 in: viewport, minimumSize: filledButtonMinimum))
        XCTAssertFalse(NativeUiGeometry.contains(CGRect(x: 10, y: 10, width: 48, height: 51.99),
                                                 in: viewport, minimumSize: filledButtonMinimum))
        XCTAssertFalse(NativeUiGeometry.contains(CGRect(x: 10, y: 10, width: 100, height: 7),
                                                 in: viewport, minimumSize: CGSize(width: 0, height: 52)))
    }

    func testNonfiniteAndNegativeMinimumContractsRefuse() {
        let frame = CGRect(x: 10, y: 10, width: 100, height: 100)
        for invalid in [CGSize(width: -1, height: 0), CGSize(width: 0, height: -1),
                        CGSize(width: CGFloat.nan, height: 0), CGSize(width: 0, height: CGFloat.nan),
                        CGSize(width: CGFloat.infinity, height: 0), CGSize(width: 0, height: CGFloat.infinity)] {
            XCTAssertFalse(NativeUiGeometry.validMinimumSize(invalid))
            XCTAssertFalse(NativeUiGeometry.contains(frame, in: viewport, minimumSize: invalid))
        }
        XCTAssertTrue(NativeUiGeometry.validMinimumSize(.zero))
        XCTAssertTrue(NativeUiGeometry.validMinimumSize(filledButtonMinimum))
    }

    func testMeetingSizeNeverWaivesViewportContainmentOrInvalidFrame() {
        let offscreen = CGRect(x: 24, y: 820, width: 342, height: 52)
        XCTAssertFalse(NativeUiGeometry.contains(offscreen, in: viewport, minimumSize: filledButtonMinimum))
        XCTAssertFalse(NativeUiGeometry.contains(.zero, in: viewport))
        XCTAssertFalse(NativeUiGeometry.contains(.null, in: viewport))
        XCTAssertFalse(NativeUiGeometry.contains(.infinite, in: viewport))
        XCTAssertFalse(NativeUiGeometry.contains(CGRect(x: CGFloat.nan, y: 0, width: 52, height: 52),
                                                 in: viewport, minimumSize: filledButtonMinimum))
    }

    func testInvalidViewportNeverBecomesUsableThroughHalfPointExpansion() {
        let tiny = CGRect(x: -0.1, y: -0.1, width: 0.2, height: 0.2)
        XCTAssertTrue(CGRect.zero.insetBy(dx: -0.5, dy: -0.5).contains(tiny))
        for invalid in [CGRect.zero, CGRect.null, CGRect.infinite,
                        CGRect(x: 0, y: 0, width: 0, height: 844),
                        CGRect(x: 0, y: 0, width: 390, height: 0),
                        CGRect(x: 0, y: 0, width: -390, height: 844),
                        CGRect(x: CGFloat.nan, y: 0, width: 390, height: 844),
                        CGRect(x: 0, y: CGFloat.infinity, width: 390, height: 844),
                        CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 844),
                        CGRect(x: 0, y: 0, width: 390, height: CGFloat.nan)] {
            XCTAssertFalse(NativeUiGeometry.contains(tiny, in: invalid))
            XCTAssertFalse(NativeUiGeometry.contains(CGRect(x: 24, y: 100, width: 342, height: 52),
                                                     in: invalid, minimumSize: filledButtonMinimum))
        }
    }

    func testHalfPointToleranceOnlyAppliesToViewportRounding() {
        XCTAssertTrue(NativeUiGeometry.contains(CGRect(x: 0, y: 0, width: 390, height: 844.0000000000001),
                                                in: viewport))
        XCTAssertFalse(NativeUiGeometry.contains(CGRect(x: 0, y: 0, width: 390, height: 844.51),
                                                 in: viewport))
        XCTAssertFalse(NativeUiGeometry.contains(CGRect(x: 24, y: 803, width: 342, height: 7),
                                                 in: viewport, minimumSize: filledButtonMinimum))
    }
    func testObservedIEEEHeightResidueMeetsMinimumWithoutPointAllowance() {
        let observed = CGRect(x: 24, y: 500, width: 342, height: 47.999999999999972)
        XCTAssertLessThan(observed.height, 48)
        XCTAssertTrue(NativeUiGeometry.contains(observed, in: viewport,
                                                minimumSize: CGSize(width: 48, height: 48)))
        for deficit in [CGFloat(0.000000001), 0.000001, 0.01, 1, 41] {
            XCTAssertFalse(NativeUiGeometry.contains(CGRect(x: 24, y: 500, width: 342, height: 48 - deficit),
                                                     in: viewport, minimumSize: CGSize(width: 48, height: 48)))
        }
    }

    func testEightULPBoundaryIsBoundedForBothAxesAndInvalidValuesRefuse() {
        let minimum: CGFloat = 48
        let eight = minimum - minimum.ulp * 8
        let nine = minimum - minimum.ulp * 9
        XCTAssertTrue(NativeUiGeometry.meetsMinimumDimension(eight, minimum))
        XCTAssertFalse(NativeUiGeometry.meetsMinimumDimension(nine, minimum))
        XCTAssertTrue(NativeUiGeometry.contains(CGRect(x: 10, y: 10, width: eight, height: eight),
                                                in: viewport, minimumSize: CGSize(width: 48, height: 48)))
        XCTAssertFalse(NativeUiGeometry.contains(CGRect(x: 10, y: 10, width: nine, height: 48),
                                                 in: viewport, minimumSize: CGSize(width: 48, height: 48)))
        XCTAssertFalse(NativeUiGeometry.contains(CGRect(x: 10, y: 10, width: 48, height: nine),
                                                 in: viewport, minimumSize: CGSize(width: 48, height: 48)))
        for invalid in [CGFloat(-1), .nan, .infinity, -.infinity] {
            XCTAssertFalse(NativeUiGeometry.meetsMinimumDimension(invalid, minimum))
            XCTAssertFalse(NativeUiGeometry.meetsMinimumDimension(minimum, invalid))
        }
        XCTAssertFalse(NativeUiGeometry.meetsMinimumDimension(0, .leastNonzeroMagnitude))
    }

    func testVerticalClippingUsesSameULPSizeBoundaryAsContainment() {
        let minimum = CGSize(width: 48, height: 48)
        let height = CGFloat(48) - CGFloat(48).ulp * 4
        let owner = CGRect(x: 0, y: 100, width: 390, height: 600)
        let almostFull = CGRect(x: 24, y: owner.maxY - height, width: 342, height: height)
        XCTAssertTrue(NativeUiGeometry.contains(almostFull, in: viewport, minimumSize: minimum))
        XCTAssertNil(NativeUiGeometry.clippedVerticalEdge(almostFull, owner: owner,
                                                        viewport: viewport, minimumSize: minimum))
        let clipped = CGRect(x: 24, y: owner.maxY - 7, width: 342, height: 48)
        XCTAssertFalse(NativeUiGeometry.contains(CGRect(x: 24, y: owner.maxY - 7, width: 342, height: 7),
                                                 in: viewport, minimumSize: minimum))
        XCTAssertEqual(NativeUiGeometry.clippedVerticalEdge(clipped, owner: owner,
                                                          viewport: viewport, minimumSize: minimum), .bottom)
    }

}
