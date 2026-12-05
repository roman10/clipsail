import XCTest

/// Pure geometry cases compiled with the complete shared native helper.
/// Geometry classification grants no action absent live ownership predicates.
final class NativeUiAdaptiveRevealGeometryTests: XCTestCase {
    private let viewport = CGRect(x: 0, y: 0, width: 390, height: 844)
    private let owner = CGRect(x: 0, y: 123.51999918619794, width: 390, height: 582.47998046875)
    private let minimum = CGSize(width: 48, height: 48)
    func testActualBottomClippedFlipRequiresUp() {
        let target = CGRect(x: 130.821899, y: 695.5200195, width: 151.0898844, height: 10.47998)
        XCTAssertEqual(NativeUiGeometry.clippedVerticalEdge(target, owner: owner,
            viewport: viewport, minimumSize: minimum), .bottom)
    }
    func testTopClippedFragmentRequiresDown() {
        let target = CGRect(x: 24, y: owner.minY, width: 151, height: 12)
        XCTAssertEqual(NativeUiGeometry.clippedVerticalEdge(target, owner: owner,
            viewport: viewport, minimumSize: minimum), .top)
    }
    func testFullSizedOrInteriorUndersizedTargetsDoNotAuthorizeGesture() {
        for target in [CGRect(x: 24, y: 389, width: 342, height: 71),
                       CGRect(x: 24, y: 400, width: 151, height: 12)] {
            XCTAssertNil(NativeUiGeometry.clippedVerticalEdge(target, owner: owner,
                viewport: viewport, minimumSize: minimum))
        }
    }
    func testHorizontalClippingAndNoIntersectionAreNotVerticalAuthority() {
        for target in [CGRect(x: 24, y: owner.maxY - 10, width: 12, height: 10),
                       CGRect(x: 24, y: 20, width: 151, height: 10),
                       CGRect(x: 24, y: 750, width: 151, height: 10)] {
            XCTAssertNil(NativeUiGeometry.clippedVerticalEdge(target, owner: owner,
                viewport: viewport, minimumSize: minimum))
        }
    }
    func testMalformedOrTooSmallOwnersRefuse() {
        let target = CGRect(x: 24, y: 695, width: 151, height: 11)
        for invalid in [CGRect.zero, CGRect(x: 0, y: 695, width: 390, height: 11),
                        CGRect(x: 0, y: CGFloat.nan, width: 390, height: 500),
                        CGRect(x: 0, y: 123, width: CGFloat.infinity, height: 582)] {
            XCTAssertNil(NativeUiGeometry.clippedVerticalEdge(target, owner: invalid,
                viewport: viewport, minimumSize: minimum))
        }
        XCTAssertNil(NativeUiGeometry.clippedVerticalEdge(target, owner: owner,
            viewport: .zero, minimumSize: minimum))
    }
    func testMissingAndNonfiniteOrInvalidMinimumNeverBecomeEdgeEvidence() {
        for invalid in [CGRect.zero, CGRect(x: 24, y: CGFloat.nan, width: 151, height: 11),
                        CGRect(x: 24, y: 695, width: 151, height: CGFloat.infinity)] {
            XCTAssertNil(NativeUiGeometry.clippedVerticalEdge(invalid, owner: owner,
                viewport: viewport, minimumSize: minimum))
        }
        for invalid in [CGSize.zero, CGSize(width: 48, height: -1), CGSize(width: CGFloat.nan, height: 48)] {
            XCTAssertNil(NativeUiGeometry.clippedVerticalEdge(CGRect(x: 24, y: 695, width: 151, height: 11),
                owner: owner, viewport: viewport, minimumSize: invalid))
        }
    }
}
