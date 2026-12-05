import XCTest
import CryptoKit
import Darwin

/// Pure geometry checks shared by passive waits and one-shot actions.
/// Minimum dimensions are source-bound per control, never inferred from AX's
/// clipped frame. Half-point rounding applies only to viewport containment.
enum NativeUiGeometry {
    static func validMinimumSize(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width >= 0 && size.height >= 0
    }
    /// AX arithmetic can lose a few IEEE representable steps at an exact size.
    /// This is eight ULPs, not a point/pixel or touch-target size allowance.
    static func meetsMinimumDimension(_ actual: CGFloat, _ minimum: CGFloat) -> Bool {
        guard actual.isFinite, minimum.isFinite, actual >= 0, minimum >= 0,
              minimum == 0 || actual > 0 else { return false }
        return actual >= minimum || minimum - actual <= max(actual.ulp, minimum.ulp) * 8
    }
    /// Arithmetic equivalence only: eight representable steps per component.
    /// No pixel/point allowance, empty/invalid frame or cumulative recentering.
    static func framesEquivalent(_ frame: CGRect, to anchor: CGRect) -> Bool {
        func valid(_ value: CGRect) -> Bool {
            value.origin.x.isFinite && value.origin.y.isFinite &&
                value.size.width.isFinite && value.size.height.isFinite &&
                value.size.width > 0 && value.size.height > 0 &&
                !value.isEmpty && !value.isNull && !value.isInfinite
        }
        guard valid(frame), valid(anchor) else { return false }
        let observed = [frame.origin.x, frame.origin.y, frame.size.width, frame.size.height]
        let reference = [anchor.origin.x, anchor.origin.y, anchor.size.width, anchor.size.height]
        return zip(observed, reference).allSatisfy { value, base in
            abs(value - base) <= max(value.ulp, base.ulp) * 8
        }
    }
    /// Only reveal's missing/lazy search may retain identical nil/zero states.
    /// This predicate never substitutes for positive owner/action geometry.
    static func revealTargetFramesEquivalent(_ frame: CGRect?, to anchor: CGRect?) -> Bool {
        switch (anchor, frame) {
        case (nil, nil): return true
        case let (.some(before), .some(after)):
            return (before == .zero && after == .zero) || framesEquivalent(after, to: before)
        default: return false
        }
    }
    /// Pure reveal-only settling state. Owner and target retain their ORIGINAL
    /// anchors for the whole 320ms interval; owner stability alone is insufficient.
    /// Nil/zero target states retain the existing lazy-search meaning only.
    struct RevealFrameSettlement {
        private var ownerAnchor: CGRect?
        private var targetAnchor: CGRect?
        private var stableSince: TimeInterval?
        private var lastUptime: TimeInterval?

        mutating func observe(owner: CGRect, target: CGRect?, uptime: TimeInterval) -> Bool {
            guard uptime.isFinite, uptime >= 0,
                  lastUptime.map({ uptime >= $0 }) ?? true,
                  NativeUiGeometry.framesEquivalent(owner, to: owner),
                  NativeUiGeometry.revealTargetFramesEquivalent(target, to: target) else {
                self = Self()
                return false
            }
            lastUptime = uptime
            if let anchor = ownerAnchor, let since = stableSince,
               NativeUiGeometry.framesEquivalent(owner, to: anchor),
               NativeUiGeometry.revealTargetFramesEquivalent(target, to: targetAnchor) {
                return uptime - since >= 0.32
            }
            ownerAnchor = owner
            targetAnchor = target
            stableSince = uptime
            return false
        }

        var ownerFrame: CGRect? { ownerAnchor }
        var targetFrame: CGRect? { targetAnchor }
        mutating func reset() { self = Self() }
    }

    static func contains(_ frame: CGRect, in viewport: CGRect, minimumSize: CGSize = .zero) -> Bool {
        validMinimumSize(minimumSize) &&
            viewport.origin.x.isFinite && viewport.origin.y.isFinite &&
            viewport.size.width.isFinite && viewport.size.height.isFinite &&
            viewport.size.width > 0 && viewport.size.height > 0 &&
            !viewport.isEmpty && !viewport.isNull && !viewport.isInfinite &&
            frame.origin.x.isFinite && frame.origin.y.isFinite &&
            frame.size.width.isFinite && frame.size.height.isFinite &&
            !frame.isEmpty && !frame.isInfinite && !frame.isNull &&
            meetsMinimumDimension(frame.size.width, minimumSize.width) &&
            meetsMinimumDimension(frame.size.height, minimumSize.height) &&
            viewport.insetBy(dx: -0.5, dy: -0.5).contains(frame)
    }

    enum ClippedVerticalEdge { case top, bottom }

    /// Direction derives only from a genuinely undersized visible fragment at
    /// ONE observed scroll-owner edge, never from its screen position alone.
    static func clippedVerticalEdge(_ target: CGRect, owner: CGRect, viewport: CGRect,
                                    minimumSize: CGSize) -> ClippedVerticalEdge? {
        guard validMinimumSize(minimumSize), minimumSize.height > 0,
              contains(owner, in: viewport), meetsMinimumDimension(owner.width, minimumSize.width),
              meetsMinimumDimension(owner.height, minimumSize.height),
              target.origin.x.isFinite, target.origin.y.isFinite,
              target.width.isFinite, target.height.isFinite,
              !target.isEmpty, !target.isNull, !target.isInfinite else { return nil }
        let visible = target.intersection(owner)
        guard contains(visible, in: viewport), meetsMinimumDimension(visible.width, minimumSize.width),
              !meetsMinimumDimension(visible.height, minimumSize.height) else { return nil }
        let atTop = abs(visible.minY - owner.minY) <= 0.5
        let atBottom = abs(visible.maxY - owner.maxY) <= 0.5
        guard atTop != atBottom else { return nil }
        return atBottom ? .bottom : .top
    }
}

/// Reusable ordinary-accessibility queries. This does not launch, import, or
/// bypass app ownership. Callers must bind the device/product and current state.
final class NativeUi {
    let app: XCUIApplication
    let test: XCTestCase
    init(app: XCUIApplication, test: XCTestCase) { self.app = app; self.test = test }

    // Last twenty sequential predicate attempts only; skipped predicates are
    // absent, not guessed. Observability adds no AX queries to admission.
    private var predicateTrace: [[String: Any]] = []
    private func trace(_ row: [String: Any]) {
        predicateTrace.append(row)
        if predicateTrace.count > 20 { predicateTrace.removeFirst(predicateTrace.count - 20) }
    }
    private func numericFrame(_ frame: CGRect) -> [String: Any] {
        func number(_ value: CGFloat) -> Any {
            value.isFinite ? Double(value) as Any : String(describing: value) as Any
        }
        return ["x": number(frame.origin.x), "y": number(frame.origin.y),
                "width": number(frame.size.width), "height": number(frame.size.height)]
    }
    private func capturePredicateTrace(_ name: String) {
        let report: [String: Any] = ["schemaVersion": 1,
            "scope": "Last 20 sequential predicate attempts; absent fields were not queried; not an atomic AX snapshot",
            "capturedUptime": ProcessInfo.processInfo.systemUptime, "attempts": predicateTrace]
        do {
            let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
            guard data.count <= 128 * 1024 else { return }
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
            attachment.name = name + "-predicate-trace"; attachment.lifetime = .keepAlways; test.add(attachment)
        } catch {
            let attachment = XCTAttachment(string: "Predicate trace encoding refused: \(error)")
            attachment.name = name + "-predicate-trace-error"; attachment.lifetime = .keepAlways; test.add(attachment)
        }
    }

    private func unique(_ id: String) -> XCUIElement? {
        let all = app.descendants(matching: .any).matching(identifier: id).allElementsBoundByIndex.filter { $0.exists }
        return all.count == 1 ? all[0] : nil
    }

    /// Route identifiers are positive evidence, not inferred from absent text.
    /// All element roles are queried, including Flutter's StaticText/Other.
    /// enabled=false observes disabled controls; nil accepts either state.
    /// Caller also supplies a bounded outer test-process deadline: native AX
    /// queries can themselves wait for the OS beyond this polling deadline.
    func wait(_ id: String, route: String, actionable: Bool = false,
              timeout: TimeInterval = 20, enabled: Bool? = true,
              minimumSize: CGSize = .zero) throws -> XCUIElement {
        guard NativeUiGeometry.validMinimumSize(minimumSize),
              timeout > 0 && timeout <= 60, !actionable || enabled == true else { throw Failure.invalidContract }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var previous: CGRect?
        var stableSince = ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime < deadline {
            var row: [String: Any] = ["operation": "wait", "id": id, "route": route,
                "startedUptime": ProcessInfo.processInfo.systemUptime, "deadlineUptime": deadline,
                "actionable": actionable, "expectedEnabled": enabled.map { $0 as Any } ?? NSNull(),
                "minimumWidth": Double(minimumSize.width), "minimumHeight": Double(minimumSize.height)]
            func observedUnique(_ identifier: String, _ key: String) -> XCUIElement? {
                let all = app.descendants(matching: .any).matching(identifier: identifier)
                    .allElementsBoundByIndex.filter { $0.exists }
                row[key + "Count"] = all.count
                return all.count == 1 ? all[0] : nil
            }
            func observedEnabled(_ element: XCUIElement, _ key: String) -> Bool {
                let value = element.isEnabled; row[key + "Enabled"] = value; return value
            }
            func observedContained(_ element: XCUIElement, _ key: String, _ minimum: CGSize = .zero) -> Bool {
                let frame = element.frame
                let viewport = app.frame
                row[key + "Frame"] = numericFrame(frame); row[key + "Viewport"] = numericFrame(viewport)
                row[key + "DefaultContained"] = NativeUiGeometry.contains(frame, in: viewport)
                let value = NativeUiGeometry.contains(frame, in: viewport, minimumSize: minimum)
                row[key + "MinimumContained"] = value; return value
            }
            func observedHittable(_ element: XCUIElement) -> Bool {
                let value = element.isHittable; row["targetHittable"] = value; return value
            }
            let state = app.state; row["appState"] = state.rawValue
            if state == .runningForeground,
               let owner = observedUnique(route, "route"), observedEnabled(owner, "route"), observedContained(owner, "route"),
               let element = observedUnique(id, "target"), enabled == nil || observedEnabled(element, "target") == enabled,
               observedContained(element, "target", minimumSize), !actionable || observedHittable(element) {
                let frame = element.frame
                row["stabilityFrame"] = numericFrame(frame)
                let equivalent = previous.map { NativeUiGeometry.framesEquivalent(frame, to: $0) } ?? false
                row["frameExactlyEqualsAnchor"] = frame == previous
                row["frameEquivalentToAnchor"] = equivalent
                if let anchor = previous { row["stabilityAnchor"] = numericFrame(anchor) }
                if equivalent {
                    let stableFor = ProcessInfo.processInfo.systemUptime - stableSince
                    row["stableForSeconds"] = stableFor
                    if stableFor >= 0.32 {
                        row["finishedUptime"] = ProcessInfo.processInfo.systemUptime
                        row["accepted"] = true; trace(row); return element
                    }
                } else { previous = frame; stableSince = ProcessInfo.processInfo.systemUptime }
            } else { previous = nil; stableSince = ProcessInfo.processInfo.systemUptime }
            row["finishedUptime"] = ProcessInfo.processInfo.systemUptime; row["accepted"] = false; trace(row)
            Thread.sleep(forTimeInterval: 0.05)
        }
        capturePredicateTrace("missing-stable-\(id)")
        capture("missing-stable-\(id)")
        throw Failure.stateNotObserved(id)
    }

    private func contained(_ frame: CGRect, minimumSize: CGSize = .zero) -> Bool {
        NativeUiGeometry.contains(frame, in: app.frame, minimumSize: minimumSize)
    }

    /// Claim is durable BEFORE tap. A thrown tap or missing later proof leaves
    /// it uncertain forever. A new observer UUID must use the SAME episode key.
    func tapOnce(_ id: String, route: String, episode: String,
                 ledger: NativeActionLedger, minimumSize: CGSize = .zero) throws -> NativeActionLedger.Claim {
        let element = try wait(id, route: route, actionable: true, minimumSize: minimumSize)
        let frame = element.frame
        guard app.state == .runningForeground, let owner = unique(route), owner.isEnabled, contained(owner.frame),
              let current = unique(id), current.isEnabled, current.isHittable,
              NativeUiGeometry.framesEquivalent(current.frame, to: frame), contained(current.frame, minimumSize: minimumSize) else {
            capture("changed-before-\(id)"); throw Failure.stateNotObserved(id)
        }
        do {
            let claim = try ledger.claim(episode: episode, action: id)
            // Disk synchronization can outlive a route/job change. The durable
            // claim stays consumed if this final observation refuses the tap.
            guard app.state == .runningForeground,
                  let owner = unique(route), owner.isEnabled, contained(owner.frame),
                  let final = unique(id), final.isEnabled, final.isHittable,
                  NativeUiGeometry.framesEquivalent(final.frame, to: frame), contained(final.frame, minimumSize: minimumSize) else {
                throw Failure.stateNotObserved(id)
            }
            final.tap()
            return claim
        } catch { capture("action-refused-\(id)"); throw error }
    }

    /// One best-effort public slider adjustment, never a tap/drag fallback.
    /// Root must first observe this ID resolving to an actual Slider. The
    /// durable episode belongs to the intended operation, not the observer run.
    /// Returning a claim does NOT verify position or complete the episode:
    /// the caller must prove readback before recordVerifiedOutcome.
    func adjustSliderOnce(_ id: String, route: String, normalizedValue: CGFloat,
                          episode: String, ledger: NativeActionLedger) throws -> NativeActionLedger.Claim {
        guard normalizedValue.isFinite, normalizedValue >= 0, normalizedValue <= 1 else {
            throw Failure.invalidContract
        }
        let element = try wait(id, route: route, actionable: true)
        let frame = element.frame
        guard app.state == .runningForeground, let owner = unique(route), owner.isEnabled, contained(owner.frame),
              let current = unique(id), current.elementType == .slider,
              current.isEnabled, current.isHittable, NativeUiGeometry.framesEquivalent(current.frame, to: frame), contained(frame) else {
            capture("changed-or-not-slider-before-\(id)"); throw Failure.stateNotObserved(id)
        }
        do {
            let claim = try ledger.claim(episode: episode, action: id)
            // fsync may outlive the observed slider/route. Refusal here keeps
            // the durable claim consumed; a new run cannot retry the action.
            guard app.state == .runningForeground,
                  let owner = unique(route), owner.isEnabled, contained(owner.frame),
                  let final = unique(id), final.elementType == .slider,
                  final.isEnabled, final.isHittable, NativeUiGeometry.framesEquivalent(final.frame, to: frame), contained(final.frame) else {
                throw Failure.stateNotObserved(id)
            }
            final.adjust(toNormalizedSliderPosition: normalizedValue)
            return claim
        } catch { capture("slider-action-refused-\(id)"); throw error }
    }

    enum ScrollDirection { case up, down }

    /// Bounded ordinary scrolling only. No tap, seek, activation or producer
    /// action occurs. Root must observe the current native ScrollView mapping
    /// before adoption; zero/multiple usable owners fail instead of guessing.
    /// Native AX calls still require the caller's outer process deadline.
    func reveal(_ id: String, route: String, direction: ScrollDirection,
                actionable: Bool = false, maxSwipes: Int = 4,
                enabled: Bool? = true, minimumSize: CGSize = .zero) throws -> XCUIElement {
        guard NativeUiGeometry.validMinimumSize(minimumSize), (0...8).contains(maxSwipes), !actionable || enabled == true else {
            throw Failure.invalidContract
        }
        func target() throws -> XCUIElement? {
            let elements = app.descendants(matching: .any).matching(identifier: id)
                .allElementsBoundByIndex.filter { $0.exists }
            trace(["operation": "reveal-target", "id": id, "route": route,
                   "observedUptime": ProcessInfo.processInfo.systemUptime, "targetCount": elements.count])
            guard elements.count <= 1 else { throw Failure.stateNotObserved(id) }
            return elements.first
        }
        func visibleTarget() throws -> XCUIElement? {
            var row: [String: Any] = ["operation": "reveal-visible-target", "id": id, "route": route,
                "startedUptime": ProcessInfo.processInfo.systemUptime,
                "expectedEnabled": enabled.map { $0 as Any } ?? NSNull(),
                "minimumWidth": Double(minimumSize.width), "minimumHeight": Double(minimumSize.height)]
            defer { row["finishedUptime"] = ProcessInfo.processInfo.systemUptime; trace(row) }
            guard let element = try target() else { row["targetMissing"] = true; return nil }
            let frame = element.frame; let viewport = app.frame
            row["defaultFrame"] = numericFrame(frame); row["defaultViewport"] = numericFrame(viewport)
            let defaultContained = NativeUiGeometry.contains(frame, in: viewport)
            row["defaultContained"] = defaultContained
            guard defaultContained else { return nil }
            let minimumFrame = element.frame; let minimumViewport = app.frame
            row["minimumFrame"] = numericFrame(minimumFrame); row["minimumViewport"] = numericFrame(minimumViewport)
            let minimumContained = NativeUiGeometry.contains(minimumFrame, in: minimumViewport, minimumSize: minimumSize)
            row["minimumContained"] = minimumContained
            if minimumContained { return element }
            // Preserve existing short-circuit predicate ordering exactly.
            guard enabled == true else { throw Failure.stateNotObserved(id) }
            let actualEnabled = element.isEnabled; row["enabled"] = actualEnabled
            guard actualEnabled else { throw Failure.stateNotObserved(id) }
            let hittable = element.isHittable; row["hittable"] = hittable
            guard hittable else { throw Failure.stateNotObserved(id) }
            return nil
        }
        func scrollOwner() -> XCUIElement? {
            var observation: [String: Any] = ["operation": "reveal-scroll-owner", "id": id, "route": route,
                "startedUptime": ProcessInfo.processInfo.systemUptime]
            defer { observation["finishedUptime"] = ProcessInfo.processInfo.systemUptime; trace(observation) }
            let state = app.state; observation["appState"] = state.rawValue
            guard state == .runningForeground else { return nil }
            let routeElements = app.descendants(matching: .any).matching(identifier: route)
                .allElementsBoundByIndex.filter { $0.exists }
            observation["routeCount"] = routeElements.count
            guard routeElements.count == 1 else { return nil }
            let owner = routeElements[0]
            let routeEnabled = owner.isEnabled; observation["routeEnabled"] = routeEnabled
            guard routeEnabled else { return nil }
            let routeFrame = owner.frame; let viewport = app.frame
            observation["routeFrame"] = numericFrame(routeFrame); observation["routeViewport"] = numericFrame(viewport)
            let routeContained = NativeUiGeometry.contains(routeFrame, in: viewport)
            observation["routeContained"] = routeContained
            guard routeContained else { return nil }
            // A positive route marker may be a title, not a full-page node.
            // The actual app viewport bounds the unique native scroll owner.
            var rows: [[String: Any]] = []
            let candidates = app.descendants(matching: .scrollView).allElementsBoundByIndex
            let elements = candidates.filter { element in
                var row: [String: Any] = [:]
                let exists = element.exists; row["exists"] = exists
                guard exists else { rows.append(row); return false }
                let enabled = element.isEnabled; row["enabled"] = enabled
                guard enabled else { rows.append(row); return false }
                let hittable = element.isHittable; row["hittable"] = hittable
                guard hittable else { rows.append(row); return false }
                let frame = element.frame; let viewport = app.frame
                row["frame"] = numericFrame(frame); row["viewport"] = numericFrame(viewport)
                let contained = NativeUiGeometry.contains(frame, in: viewport)
                row["contained"] = contained; rows.append(row); return contained
            }
            observation["actualScrollViewQueryCount"] = candidates.count
            observation["eligibleScrollOwnerCount"] = elements.count; observation["candidates"] = rows
            return elements.count == 1 ? elements[0] : nil
        }
        do {
            for swipe in 0...maxSwipes {
                var requiresFreshClippedRecovery = false
                // This also waits for the post-swipe route geometry to settle.
                _ = try wait(route, route: route, timeout: 2)
                if try visibleTarget() != nil {
                    // A visible disabled/covered control is not permission to
                    // perform a navigation gesture. Observe it or fail closed.
                    do {
                        return try wait(id, route: route, actionable: actionable,
                                        timeout: 10, enabled: enabled, minimumSize: minimumSize)
                    } catch Failure.stateNotObserved(_) {
                        // A formerly full target may settle into a clipped
                        // fragment. Continue ONLY after fresh positive edge
                        // evidence below, never because the wait merely failed.
                        requiresFreshClippedRecovery = true
                    }
                }
                guard swipe < maxSwipes else { throw Failure.stateNotObserved(id) }
                let deadline = ProcessInfo.processInfo.systemUptime + 2
                var settling = NativeUiGeometry.RevealFrameSettlement()
                var frame: CGRect?
                var settledTargetFrame: CGRect?
                while ProcessInfo.processInfo.systemUptime < deadline {
                    if let owner = scrollOwner() {
                        let observed = owner.frame
                        let observedTarget = try target()?.frame
                        let uptime = ProcessInfo.processInfo.systemUptime
                        let settled = settling.observe(owner: observed, target: observedTarget, uptime: uptime)
                        trace(["operation": "reveal-owner-target-settling", "id": id, "route": route,
                               "observedUptime": uptime, "ownerFrame": numericFrame(observed),
                               "targetFrame": observedTarget.map { numericFrame($0) } ?? [:],
                               "pairSettled": settled])
                        if settled {
                            frame = settling.ownerFrame
                            settledTargetFrame = settling.targetFrame
                            break
                        }
                    } else { settling.reset() }
                    Thread.sleep(forTimeInterval: 0.05)
                }
                guard let frame = frame else { throw Failure.stateNotObserved(id) }
                // Re-query both target and actual owner after the stability
                // interval. A newly visible target needs no further gesture.
                if try visibleTarget() != nil {
                    do {
                        return try wait(id, route: route, actionable: actionable,
                                        timeout: 10, enabled: enabled, minimumSize: minimumSize)
                    } catch Failure.stateNotObserved(_) {
                        // A formerly full target may settle into a clipped
                        // fragment. Continue ONLY after fresh positive edge
                        // evidence below, never because the wait merely failed.
                        requiresFreshClippedRecovery = true
                    }
                }
                guard let owner = scrollOwner(), owner.elementType == .scrollView,
                      NativeUiGeometry.framesEquivalent(owner.frame, to: frame) else { throw Failure.stateNotObserved(id) }
                let currentTarget = try target()
                let observedTargetFrame = currentTarget?.frame
                guard NativeUiGeometry.revealTargetFramesEquivalent(observedTargetFrame,
                    to: settledTargetFrame) else { throw Failure.stateNotObserved(id) }
                let actualDirection: ScrollDirection
                if let element = currentTarget, let observed = observedTargetFrame, observed != .zero {
                    // A present target never follows the caller's search hint.
                    // Before any corrective gesture it must be enabled,
                    // hittable and clipped at exactly one real owner edge.
                    guard enabled == true, element.isEnabled, element.isHittable,
                          let edge = NativeUiGeometry.clippedVerticalEdge(observed, owner: frame,
                              viewport: app.frame, minimumSize: minimumSize) else {
                        throw Failure.stateNotObserved(id)
                    }
                    actualDirection = edge == .bottom ? .up : .down
                } else {
                    // Missing/lazy-zero targets alone may use the explicit
                    // bounded search hint. A failed full-target wait is not
                    // permission to turn into a missing-target search.
                    guard !requiresFreshClippedRecovery else { throw Failure.stateNotObserved(id) }
                    actualDirection = direction
                }
                // Refresh positive route/unique actual owner and target after
                // reading predicates. No gesture on stale geometry/ownership.
                guard let finalOwner = scrollOwner(), NativeUiGeometry.framesEquivalent(finalOwner.frame, to: frame) else { throw Failure.stateNotObserved(id) }
                let finalTarget = try target()
                // Lazy-zero/missing equality is explicit and remains separate
                // from stable positive owner/action-frame equivalence.
                guard NativeUiGeometry.revealTargetFramesEquivalent(finalTarget?.frame,
                    to: observedTargetFrame), NativeUiGeometry.revealTargetFramesEquivalent(finalTarget?.frame,
                    to: settledTargetFrame) else { throw Failure.stateNotObserved(id) }
                if let final = finalTarget, let observed = observedTargetFrame, observed != .zero {
                    guard enabled == true, final.isEnabled, final.isHittable,
                          NativeUiGeometry.clippedVerticalEdge(observed, owner: frame,
                              viewport: app.frame, minimumSize: minimumSize) != nil else { throw Failure.stateNotObserved(id) }
                }
                trace(["operation": "adaptive-reveal-gesture", "id": id, "route": route,
                       "observedUptime": ProcessInfo.processInfo.systemUptime,
                       "ownerFrame": numericFrame(frame), "targetFrame": observedTargetFrame.map { numericFrame($0) } ?? [:],
                       "direction": actualDirection == .up ? "up" : "down",
                       "freshClippedRecovery": requiresFreshClippedRecovery, "gestureVelocity": "slow"])
                switch actualDirection {
                case .up: finalOwner.swipeUp(velocity: .slow)
                case .down: finalOwner.swipeDown(velocity: .slow)
                }
            }
            throw Failure.stateNotObserved(id)
        } catch { capturePredicateTrace("reveal-refused-\(id)"); capture("reveal-refused-\(id)"); throw error }
    }

    func capture(_ name: String) {
        let state = XCTAttachment(string: "state=\(app.state.rawValue)")
        state.name = name + "-state"; state.lifetime = .keepAlways; test.add(state)
        guard app.state == .runningForeground else { return }
        let ax = XCTAttachment(string: app.debugDescription)
        ax.name = name + "-AX"; ax.lifetime = .keepAlways; test.add(ax)
        let png = XCTAttachment(screenshot: app.screenshot())
        png.name = name + "-PNG"; png.lifetime = .keepAlways; test.add(png)
    }
    enum Failure: Error { case invalidContract, stateNotObserved(String) }
}

/// Root supplies a preserved lineage directory OUTSIDE ephemeral run scratch,
/// stable device/product binding, and stable operation episode (e.g. a particular
/// job's Save attempt / inbound delivery / checkout intent). Never use run UUIDs
/// as episodes. No historical action may be adopted by inventing an outcome.
/// Retain/restore this directory across observer successors. Losing it blocks
/// continuation; callers must not silently substitute a new lineage directory.
final class NativeActionLedger {
    private let directory: URL
    private let binding: String
    /// Continuation only. Missing directory/manifest is a refusal, never an
    /// instruction to recreate the ledger. Preserve this directory across runs.
    init(directory: URL, ephemeralRunDirectory: URL, lineage: String,
         deviceProductBinding: String) throws {
        let root = try Self.checkedRoot(directory, ephemeralRunDirectory, lineage, deviceProductBinding)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { throw LedgerError.invalidBinding }
        let manifest = root.appendingPathComponent("lineage.json")
        let data = try Self.manifest(lineage, deviceProductBinding)
        guard manifest.resolvingSymlinksInPath().path == manifest.path,
              try Data(contentsOf: manifest) == data else { throw LedgerError.invalidBinding }
        self.directory = root
        self.binding = lineage + "\n" + deviceProductBinding
    }

    /// Explicit first use only. mkdir is atomic and requires an absent leaf;
    /// partial initialization is retained and cannot silently be retried.
    static func initializeNewLineage(directory: URL, ephemeralRunDirectory: URL,
                                     lineage: String, deviceProductBinding: String) throws -> NativeActionLedger {
        let root = try checkedRoot(directory, ephemeralRunDirectory, lineage, deviceProductBinding)
        guard Darwin.mkdir(root.path, S_IRWXU) == 0 else { throw LedgerError.alreadyClaimedOrIOFailure }
        try syncDirectory(root.deletingLastPathComponent())
        try exclusive(root.appendingPathComponent("lineage.json"), data: manifest(lineage, deviceProductBinding))
        return try NativeActionLedger(directory: root, ephemeralRunDirectory: ephemeralRunDirectory,
                                      lineage: lineage, deviceProductBinding: deviceProductBinding)
    }

    private static func checkedRoot(_ directory: URL, _ ephemeral: URL,
                                    _ lineage: String, _ deviceProductBinding: String) throws -> URL {
        let declared = directory.standardizedFileURL
        let root = declared.resolvingSymlinksInPath()
        let run = ephemeral.resolvingSymlinksInPath().standardizedFileURL
        guard directory.isFileURL, ephemeral.isFileURL, declared.path == root.path,
              !lineage.isEmpty, !deviceProductBinding.isEmpty,
              !lineage.contains("\n"), !deviceProductBinding.contains("\n"),
              root.path != run.path, !root.path.hasPrefix(run.path + "/") else { throw LedgerError.invalidBinding }
        return root
    }

    private static func manifest(_ lineage: String, _ deviceProductBinding: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["lineage": lineage, "deviceProductBinding": deviceProductBinding], options: [.sortedKeys])
    }

    private static func syncDirectory(_ directory: URL) throws {
        let fd = Darwin.open(directory.path, O_RDONLY)
        guard fd >= 0 else { throw LedgerError.alreadyClaimedOrIOFailure }
        defer { Darwin.close(fd) }
        guard fsync(fd) == 0 else { throw LedgerError.alreadyClaimedOrIOFailure }
    }
    struct Claim { fileprivate let path: URL }
    func claim(episode: String, action: String) throws -> Claim {
        guard !episode.isEmpty, !action.isEmpty,
              !episode.contains("\n"), !action.contains("\n") else { throw LedgerError.invalidBinding }
        let key = SHA256.hash(data: Data((binding + "\n" + episode).utf8)).map { String(format: "%02x", $0) }.joined()
        let path = directory.appendingPathComponent(key + ".claim")
        let body = try JSONSerialization.data(withJSONObject: ["episode": episode, "action": action, "state": "claimed-outcome-unverified"], options: [.sortedKeys])
        try Self.exclusive(path, data: body) // EEXIST blocks complete AND uncertain claims.
        return Claim(path: path)
    }
    /// Only call after independent positive outcome evidence; this never unlocks
    /// the claim. Proof references are not a helper-generated success claim.
    func recordVerifiedOutcome(_ claim: Claim, proofReference: String) throws {
        guard !proofReference.isEmpty, claim.path.deletingLastPathComponent() == directory else { throw LedgerError.invalidBinding }
        let handle = try FileHandle(forWritingTo: claim.path)
        defer { try? handle.close() }
        try handle.seekToEnd()
        let body = try JSONSerialization.data(withJSONObject: ["verifiedOutcomeProof": proofReference], options: [.sortedKeys])
        try handle.write(contentsOf: Data("\n".utf8) + body)
        try handle.synchronize()
    }
    private static func exclusive(_ path: URL, data: Data) throws {
        let fd = Darwin.open(path.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw LedgerError.alreadyClaimedOrIOFailure }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        // A partial failure intentionally retains the claim and blocks replay.
        try handle.write(contentsOf: data); try handle.synchronize(); try handle.close()
        try syncDirectory(path.deletingLastPathComponent())
    }
    enum LedgerError: Error { case invalidBinding, alreadyClaimedOrIOFailure }
}
