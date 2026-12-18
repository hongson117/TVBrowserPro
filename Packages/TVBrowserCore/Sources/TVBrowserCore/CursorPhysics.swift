import Foundation

public struct CursorPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct CursorViewport: Equatable, Sendable {
    public var width: Double
    public var height: Double
    public var topInset: Double
    public var bottomInset: Double

    public init(width: Double, height: Double, topInset: Double = 0, bottomInset: Double = 0) {
        self.width = max(1, width)
        self.height = max(1, height)
        self.topInset = max(0, topInset)
        self.bottomInset = max(0, bottomInset)
    }
}

public struct CursorStepResult: Equatable, Sendable {
    public let position: CursorPoint
    public let autoScrollDeltaY: Double
    public let autoScrollDeltaX: Double

    public init(position: CursorPoint, autoScrollDeltaX: Double, autoScrollDeltaY: Double) {
        self.position = position
        self.autoScrollDeltaX = autoScrollDeltaX
        self.autoScrollDeltaY = autoScrollDeltaY
    }
}

public enum CursorPhysics {
    /// Applies precision-first pointer acceleration suitable for Siri Remote touchpad and iPhone trackpad.
    /// Slow thumb adjustments are gently damped (< 1x) so small video/player buttons are easy to hit,
    /// while faster swipes use a mild capped acceleration (max 1.85x) to cross 1920px cleanly.
    public static func applyMove(
        current: CursorPoint,
        deltaX: Double,
        deltaY: Double,
        sensitivity: Double,
        viewport: CursorViewport,
        edgeMargin: Double = 110.0,
        maxAutoScrollSpeed: Double = 28.0
    ) -> CursorStepResult {
        guard deltaX.isFinite, deltaY.isFinite, sensitivity.isFinite else {
            return CursorStepResult(position: current, autoScrollDeltaX: 0, autoScrollDeltaY: 0)
        }

        let clampedSensitivity = min(max(sensitivity, 0.3), 2.0)
        let speed = hypot(deltaX, deltaY)
        let accel: Double
        if speed <= 10.0 {
            accel = 0.65 + (speed / 10.0) * 0.35
        } else {
            accel = 1.0 + min((speed - 10.0) / 45.0, 0.85)
        }
        let scaledDX = deltaX * clampedSensitivity * accel
        let scaledDY = deltaY * clampedSensitivity * accel

        return clampAndEdgeScroll(
            current: current,
            scaledDX: scaledDX,
            scaledDY: scaledDY,
            viewport: viewport,
            edgeMargin: edgeMargin,
            maxAutoScrollSpeed: maxAutoScrollSpeed
        )
    }

    /// Applies an exact linear pixel step (without acceleration blowup) for D-Pad arrow clicks and smooth holds.
    public static func applyLinearStep(
        current: CursorPoint,
        deltaX: Double,
        deltaY: Double,
        sensitivity: Double,
        viewport: CursorViewport,
        edgeMargin: Double = 110.0,
        maxAutoScrollSpeed: Double = 28.0
    ) -> CursorStepResult {
        guard deltaX.isFinite, deltaY.isFinite, sensitivity.isFinite else {
            return CursorStepResult(position: current, autoScrollDeltaX: 0, autoScrollDeltaY: 0)
        }

        let clampedSensitivity = min(max(sensitivity, 0.3), 2.0)
        return clampAndEdgeScroll(
            current: current,
            scaledDX: deltaX * clampedSensitivity,
            scaledDY: deltaY * clampedSensitivity,
            viewport: viewport,
            edgeMargin: edgeMargin,
            maxAutoScrollSpeed: maxAutoScrollSpeed
        )
    }

    private static func clampAndEdgeScroll(
        current: CursorPoint,
        scaledDX: Double,
        scaledDY: Double,
        viewport: CursorViewport,
        edgeMargin: Double,
        maxAutoScrollSpeed: Double
    ) -> CursorStepResult {
        let minY = min(viewport.topInset, viewport.height - 1)
        let maxY = max(minY, viewport.height - viewport.bottomInset - 1)
        let maxX = max(0, viewport.width - 1)

        let rawX = current.x + scaledDX
        let rawY = current.y + scaledDY

        let clampedX = min(max(0, rawX), maxX)
        let clampedY = min(max(minY, rawY), maxY)

        var scrollY = 0.0
        if clampedY >= maxY - edgeMargin && scaledDY > 0 {
            let depth = min(1.0, (clampedY - (maxY - edgeMargin)) / max(1, edgeMargin))
            scrollY = maxAutoScrollSpeed * max(0.25, depth)
        } else if clampedY <= minY + edgeMargin && scaledDY < 0 {
            let depth = min(1.0, ((minY + edgeMargin) - clampedY) / max(1, edgeMargin))
            scrollY = -maxAutoScrollSpeed * max(0.25, depth)
        }

        var scrollX = 0.0
        if clampedX >= maxX - edgeMargin && scaledDX > 0 {
            let depth = min(1.0, (clampedX - (maxX - edgeMargin)) / max(1, edgeMargin))
            scrollX = maxAutoScrollSpeed * max(0.25, depth)
        } else if clampedX <= edgeMargin && scaledDX < 0 {
            let depth = min(1.0, (edgeMargin - clampedX) / max(1, edgeMargin))
            scrollX = -maxAutoScrollSpeed * max(0.25, depth)
        }

        return CursorStepResult(
            position: CursorPoint(x: clampedX, y: clampedY),
            autoScrollDeltaX: scrollX,
            autoScrollDeltaY: scrollY
        )
    }

    public static func centered(in viewport: CursorViewport) -> CursorPoint {
        CursorPoint(
            x: viewport.width * 0.5,
            y: viewport.topInset + (viewport.height - viewport.topInset - viewport.bottomInset) * 0.5
        )
    }
}
