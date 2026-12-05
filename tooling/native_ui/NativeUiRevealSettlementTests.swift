import XCTest
import Foundation

/// Pure tests of exact helper geometry/settler; no AX/native success inferred.
final class NativeUiRevealSettlementTests: XCTestCase {
    let owner = CGRect(x: 0, y: 123.51999918619794, width: 390, height: 582.4799804687498)
    func testActualMovingClippedTargetNeverSettlesWithStationaryOwner() {
        var state = NativeUiGeometry.RevealFrameSettlement()
        let frames = [CGRect.zero,
            CGRect(x: 24, y: 675.70703125, width: 342, height: 30.29296875),
            CGRect(x: 24, y: 674.9938151041666, width: 342, height: 31.00618489583337),
            CGRect(x: 24, y: 662.5, width: 342, height: 43.5)]
        for (index, target) in frames.enumerated() {
            XCTAssertFalse(state.observe(owner: owner, target: target, uptime: Double(index)))
        }
        XCTAssertFalse(state.observe(owner: owner, target: frames.last, uptime: 3.31))
        XCTAssertTrue(state.observe(owner: owner, target: frames.last, uptime: 3.33))
        // Settling a fragment is not permission to tap; minimum is independent.
        XCTAssertFalse(NativeUiGeometry.contains(frames.last!, in: CGRect(x: 0, y: 0, width: 390, height: 844), minimumSize: CGSize(width: 48, height: 48)))
    }
    func testFixedAnchorsRefuseCumulativeTargetAndOwnerDrift() {
        let base: CGFloat = 100
        let target = CGRect(x: 24, y: base, width: 342, height: 48)
        for moveOwner in [false, true] {
            var state = NativeUiGeometry.RevealFrameSettlement()
            let anchorOwner = CGRect(x: 0, y: base, width: 390, height: 580)
            XCTAssertFalse(state.observe(owner: anchorOwner, target: target, uptime: 0))
            let eight = base + base.ulp * 8
            let sixteen = base + base.ulp * 16
            XCTAssertFalse(state.observe(owner: moveOwner ? CGRect(x: 0, y: eight, width: 390, height: 580) : anchorOwner,
                target: moveOwner ? target : CGRect(x: 24, y: eight, width: 342, height: 48), uptime: 0.2))
            XCTAssertFalse(state.observe(owner: moveOwner ? CGRect(x: 0, y: sixteen, width: 390, height: 580) : anchorOwner,
                target: moveOwner ? target : CGRect(x: 24, y: sixteen, width: 342, height: 48), uptime: 0.4))
        }
    }
    func testEightULPSettlesButNineResetsAndOriginalAnchorIsReturned() {
        let target = CGRect(x: 24, y: 100, width: 342, height: 48)
        var state = NativeUiGeometry.RevealFrameSettlement()
        XCTAssertFalse(state.observe(owner: owner, target: target, uptime: 0))
        let eight = CGRect(x: 24, y: 100 + CGFloat(100).ulp * 8, width: 342, height: 48)
        XCTAssertTrue(state.observe(owner: owner, target: eight, uptime: 0.33))
        XCTAssertEqual(state.targetFrame, target)
        let nine = CGRect(x: 24, y: 100 + CGFloat(100).ulp * 9, width: 342, height: 48)
        XCTAssertFalse(state.observe(owner: owner, target: nine, uptime: 0.34))
        XCTAssertEqual(state.targetFrame, nine)
    }
    func testLazyTransitionsResetAndNeverQualifyPositiveOwnerGeometry() {
        var state = NativeUiGeometry.RevealFrameSettlement()
        XCTAssertFalse(state.observe(owner: owner, target: nil, uptime: 0))
        XCTAssertTrue(state.observe(owner: owner, target: nil, uptime: 0.33))
        XCTAssertFalse(state.observe(owner: owner, target: .zero, uptime: 0.34))
        XCTAssertTrue(state.observe(owner: owner, target: .zero, uptime: 0.67))
        XCTAssertFalse(state.observe(owner: .zero, target: .zero, uptime: 1))
        XCTAssertNil(state.ownerFrame)
    }
    func testInvalidFramesClocksAndInterruptedObservationResetWholePair() {
        let target = CGRect(x: 24, y: 100, width: 342, height: 48)
        for invalid in [CGRect.null, .infinite, CGRect(x: CGFloat.nan, y: 100, width: 342, height: 48)] {
            var state = NativeUiGeometry.RevealFrameSettlement()
            XCTAssertFalse(state.observe(owner: owner, target: target, uptime: 0))
            XCTAssertFalse(state.observe(owner: owner, target: invalid, uptime: 0.33))
            XCTAssertFalse(state.observe(owner: owner, target: target, uptime: 0.4))
        }
        var state = NativeUiGeometry.RevealFrameSettlement()
        XCTAssertFalse(state.observe(owner: owner, target: target, uptime: 1))
        XCTAssertFalse(state.observe(owner: owner, target: target, uptime: 0.9))
        XCTAssertFalse(state.observe(owner: owner, target: target, uptime: .nan))
        XCTAssertFalse(state.observe(owner: owner, target: target, uptime: 2))
        state.reset()
        XCTAssertFalse(state.observe(owner: owner, target: target, uptime: 3))
        XCTAssertTrue(state.observe(owner: owner, target: target, uptime: 3.33))
    }
}
