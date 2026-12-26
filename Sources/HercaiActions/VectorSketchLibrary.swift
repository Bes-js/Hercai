import Foundation
import CoreGraphics

/// Pure geometric math primitives (aspect-ratio-corrected circles, arcs, polygons, Catmull-Rom curves)
/// executed directly from coordinates planned by the AI model itself.
public enum DrawingGeometry {
    public struct Stroke: Equatable, Sendable {
        public let points: [CGPoint]
        public let closePath: Bool

        public init(points: [CGPoint], closePath: Bool = false) {
            self.points = points
            self.closePath = closePath
        }
    }

    public static func shapeStroke(
        shape: String,
        cx: CGFloat,
        cy: CGFloat,
        rx: CGFloat,
        ry: CGFloat,
        startDeg: CGFloat = 0,
        endDeg: CGFloat = 360
    ) -> Stroke {
        switch shape.lowercased() {
        case "circle":
            let r = min(rx, ry)
            return Stroke(points: ellipsePoints(cx: cx, cy: cy, rx: r, ry: r, steps: 32), closePath: true)
        case "ellipse", "oval":
            return Stroke(points: ellipsePoints(cx: cx, cy: cy, rx: rx, ry: ry, steps: 32), closePath: true)
        case "arc":
            return Stroke(points: arcPoints(cx: cx, cy: cy, rx: rx, ry: ry, startDeg: startDeg, endDeg: endDeg, steps: 24), closePath: false)
        case "rect", "rectangle", "square":
            let pts = [
                CGPoint(x: cx - rx, y: cy - ry),
                CGPoint(x: cx + rx, y: cy - ry),
                CGPoint(x: cx + rx, y: cy + ry),
                CGPoint(x: cx - rx, y: cy + ry)
            ]
            return Stroke(points: pts, closePath: true)
        case "triangle":
            let pts = [
                CGPoint(x: cx, y: cy - ry),
                CGPoint(x: cx + rx, y: cy + ry),
                CGPoint(x: cx - rx, y: cy + ry)
            ]
            return Stroke(points: pts, closePath: true)
        case "star":
            return Stroke(points: starPoints(cx: cx, cy: cy, outerR: min(rx, ry), innerR: min(rx, ry) * 0.42, pointsCount: 5), closePath: true)
        case "heart":
            return Stroke(points: heartPoints(cx: cx, cy: cy, scale: min(rx, ry)), closePath: true)
        default:
            let r = min(rx, ry)
            return Stroke(points: ellipsePoints(cx: cx, cy: cy, rx: r, ry: r, steps: 28), closePath: true)
        }
    }

    public static func ellipsePoints(cx: CGFloat, cy: CGFloat, rx: CGFloat, ry: CGFloat, steps: Int) -> [CGPoint] {
        let count = max(12, steps)
        return (0...count).map { i in
            let theta = (CGFloat(i) / CGFloat(count)) * 2.0 * .pi
            return CGPoint(x: cx + cos(theta) * rx, y: cy + sin(theta) * ry)
        }
    }

    public static func arcPoints(
        cx: CGFloat,
        cy: CGFloat,
        rx: CGFloat,
        ry: CGFloat,
        startDeg: CGFloat,
        endDeg: CGFloat,
        steps: Int
    ) -> [CGPoint] {
        let count = max(8, steps)
        let sRad = startDeg * .pi / 180.0
        let eRad = endDeg * .pi / 180.0
        return (0...count).map { i in
            let t = CGFloat(i) / CGFloat(count)
            let a = sRad + (eRad - sRad) * t
            return CGPoint(x: cx + cos(a) * rx, y: cy + sin(a) * ry)
        }
    }

    public static func starPoints(cx: CGFloat, cy: CGFloat, outerR: CGFloat, innerR: CGFloat, pointsCount: Int) -> [CGPoint] {
        let total = max(6, pointsCount * 2)
        return (0..<total).map { i in
            let r = (i % 2 == 0) ? outerR : innerR
            let a = (CGFloat(i) / CGFloat(total)) * 2.0 * .pi - .pi / 2.0
            return CGPoint(x: cx + cos(a) * r, y: cy + sin(a) * r)
        }
    }

    public static func heartPoints(cx: CGFloat, cy: CGFloat, scale: CGFloat) -> [CGPoint] {
        let steps = 40
        return (0...steps).map { i in
            let t = (CGFloat(i) / CGFloat(steps)) * 2.0 * .pi
            let hx = 16.0 * pow(sin(t), 3) / 17.0
            let hy = -(13.0 * cos(t) - 5.0 * cos(2 * t) - 2.0 * cos(3 * t) - cos(4 * t)) / 17.0
            return CGPoint(x: cx + hx * scale, y: cy + hy * scale)
        }
    }

    /// Angle-aware corner-preserving curve smoother:
    /// - Sharp geometric corners (turn angle >= `sharpCornerDegrees`, e.g. car windshields, roof pillars, boxes)
    ///   stay razor-sharp without Catmull-Rom overshoot/bulging!
    /// - Smooth organic curve spans (< `sharpCornerDegrees`) are split into sub-chains and smoothed with Catmull-Rom.
    public static func smoothPolyline(
        _ pts: [CGPoint],
        closePath: Bool = false,
        samplesPerSegment: Int = 4,
        sharpCornerDegrees: CGFloat = 48.0
    ) -> [CGPoint] {
        guard pts.count >= 4 else { return pts }
        var working = pts
        if closePath, let first = pts.first, let last = pts.last,
           hypot(first.x - last.x, first.y - last.y) > 2.0 {
            working.append(first)
        }
        guard working.count >= 4 else { return working }

        // Split polyline at sharp vertices so Catmull-Rom never balloons across crisp corners
        let thresholdCos = cos(sharpCornerDegrees * .pi / 180.0)
        var chains: [[CGPoint]] = []
        var current: [CGPoint] = [working[0]]

        for i in 1..<(working.count - 1) {
            let a = working[i - 1]
            let b = working[i]
            let c = working[i + 1]
            let v1x = b.x - a.x, v1y = b.y - a.y
            let v2x = c.x - b.x, v2y = c.y - b.y
            let len1 = hypot(v1x, v1y)
            let len2 = hypot(v2x, v2y)
            current.append(b)
            if len1 > 1.0 && len2 > 1.0 {
                let cosTurn = max(-1.0, min(1.0, (v1x * v2x + v1y * v2y) / (len1 * len2)))
                // Smaller cosine = sharper turn angle
                if cosTurn < thresholdCos {
                    chains.append(current)
                    current = [b]
                }
            }
        }
        current.append(working[working.count - 1])
        chains.append(current)

        var result: [CGPoint] = []
        for (idx, chain) in chains.enumerated() {
            let segment = chain.count >= 4 ? catmullRom(chain, samplesPerSegment: samplesPerSegment) : chain
            if idx > 0 && !segment.isEmpty {
                result.append(contentsOf: segment.dropFirst())
            } else {
                result.append(contentsOf: segment)
            }
        }
        return result
    }

    /// Catmull-Rom spline smoothing so AI-generated control points produce fluid organic curves.
    public static func catmullRom(_ pts: [CGPoint], samplesPerSegment: Int = 5) -> [CGPoint] {
        guard pts.count >= 3 else { return pts }
        var out: [CGPoint] = []
        let n = pts.count
        for i in 0..<(n - 1) {
            let p0 = pts[max(0, i - 1)]
            let p1 = pts[i]
            let p2 = pts[i + 1]
            let p3 = pts[min(n - 1, i + 2)]
            for s in 0..<samplesPerSegment {
                let t = CGFloat(s) / CGFloat(samplesPerSegment)
                let t2 = t * t
                let t3 = t2 * t
                let x = 0.5 * ((2 * p1.x) + (-p0.x + p2.x) * t + (2 * p0.x - 5 * p1.x + 4 * p2.x - p3.x) * t2 + (-p0.x + 3 * p1.x - 3 * p2.x + p3.x) * t3)
                let y = 0.5 * ((2 * p1.y) + (-p0.y + p2.y) * t + (2 * p0.y - 5 * p1.y + 4 * p2.y - p3.y) * t2 + (-p0.y + 3 * p1.y - 3 * p2.y + p3.y) * t3)
                out.append(CGPoint(x: x, y: y))
            }
        }
        if let last = pts.last { out.append(last) }
        return out
    }
}
