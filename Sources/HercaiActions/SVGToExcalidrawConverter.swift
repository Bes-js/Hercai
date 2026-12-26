import Foundation
import CoreGraphics

/// Converts AI-generated `<svg>` markup directly into native, grouped, multi-colored,
/// fully editable Excalidraw v2 clipboard JSON (`{"type":"excalidraw/clipboard","elements":[...]}`).
/// Supports `<path>` (M/L/H/V/C/S/Q/T/A/Z), `<circle>`, `<ellipse>`, `<rect>`, `<polygon>`,
/// `<polyline>`, `<line>`, `<text>`, `<g>`, `<linearGradient>`/`<radialGradient>` (`url(#id)`),
/// `style="..."`, named CSS colors, and nested `transform` matrices.
public enum SVGToExcalidrawConverter {
    public struct ConversionResult: Sendable {
        public let clipboardJSON: String
        public let elementCount: Int
    }

    public static func convert(
        svg: String,
        targetWidth: Double? = nil,
        targetHeight: Double? = nil
    ) -> ConversionResult? {
        let cleaned = sanitizeSVG(svg)
        guard let data = cleaned.data(using: .utf8) else { return nil }

        let delegate = SVGParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse(), !delegate.shapes.isEmpty else { return nil }

        // Compute source bounds (prefer explicit viewBox, fallback to geometry bounding box)
        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for shape in delegate.shapes {
            let b = shape.bounds
            if b.minX < minX { minX = b.minX }
            if b.minY < minY { minY = b.minY }
            if b.maxX > maxX { maxX = b.maxX }
            if b.maxY > maxY { maxY = b.maxY }
        }
        guard minX.isFinite, maxX > minX || maxY > minY else { return nil }

        let srcW = max(1.0, maxX - minX)
        let srcH = max(1.0, maxY - minY)

        // Scale nicely to a clean, prominent size on Excalidraw's canvas (default ~680px max dimension)
        let desiredW = CGFloat(targetWidth ?? 680.0)
        let desiredH = CGFloat(targetHeight ?? 480.0)
        let scale: CGFloat
        if targetWidth != nil && targetHeight != nil {
            scale = min(desiredW / srcW, desiredH / srcH)
        } else if targetWidth != nil {
            scale = desiredW / srcW
        } else {
            let maxSide = max(srcW, srcH)
            scale = max(0.35, min(2.5, 680.0 / maxSide))
        }

        let groupId = "hercai-grp-\(UUID().uuidString.prefix(10))"
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        var elements: [[String: Any]] = []

        for (idx, shape) in delegate.shapes.enumerated() {
            let seed = Int(abs((idx + 1) * 7919 + Int(nowMs % 100_000)))
            let nonce = seed &+ 31337
            let elemId = "hercai-el-\(idx)-\(UUID().uuidString.prefix(6))"
            let strokeColor = shape.strokeColor
            let bgColor = shape.fillColor
            let opacityPct = max(5, min(100, Int((shape.opacity * 100.0).rounded())))
            let strokeW = max(0.5, min(8.0, Double(shape.strokeWidth * max(0.65, min(1.5, scale)))))
            let strokeStyle = shape.isDashed ? "dashed" : "solid"

            func mapPoint(_ p: CGPoint) -> CGPoint {
                CGPoint(x: (p.x - minX) * scale, y: (p.y - minY) * scale)
            }

            switch shape.kind {
            case .ellipse(let rect):
                let x = (rect.minX - minX) * scale
                let y = (rect.minY - minY) * scale
                let w = max(2.0, rect.width * scale)
                let h = max(2.0, rect.height * scale)
                elements.append(baseElement(
                    id: elemId,
                    type: "ellipse",
                    x: x,
                    y: y,
                    width: w,
                    height: h,
                    strokeColor: strokeColor,
                    backgroundColor: bgColor,
                    strokeWidth: strokeW,
                    strokeStyle: strokeStyle,
                    opacity: opacityPct,
                    groupId: groupId,
                    roundness: ["type": 2],
                    seed: seed,
                    nonce: nonce,
                    nowMs: nowMs
                ))

            case .rectangle(let rect, let cornerRadius):
                let x = (rect.minX - minX) * scale
                let y = (rect.minY - minY) * scale
                let w = max(2.0, rect.width * scale)
                let h = max(2.0, rect.height * scale)
                let roundness: [String: Any]? = cornerRadius > 0.5 ? ["type": 3] : nil
                elements.append(baseElement(
                    id: elemId,
                    type: "rectangle",
                    x: x,
                    y: y,
                    width: w,
                    height: h,
                    strokeColor: strokeColor,
                    backgroundColor: bgColor,
                    strokeWidth: strokeW,
                    strokeStyle: strokeStyle,
                    opacity: opacityPct,
                    groupId: groupId,
                    roundness: roundness,
                    seed: seed,
                    nonce: nonce,
                    nowMs: nowMs
                ))

            case .polyline(let rawPts, let closed):
                let mapped = rawPts.map(mapPoint)
                guard let first = mapped.first, mapped.count >= 2 else { continue }
                var relPoints: [[Double]] = mapped.map { [round2($0.x - first.x), round2($0.y - first.y)] }
                let shouldClose = closed || bgColor != "transparent"
                if shouldClose, let last = relPoints.last, (abs(last[0]) > 0.2 || abs(last[1]) > 0.2) {
                    relPoints.append([0.0, 0.0])
                }
                let xs = mapped.map(\.x)
                let ys = mapped.map(\.y)
                let w = max(1.0, (xs.max() ?? first.x) - (xs.min() ?? first.x))
                let h = max(1.0, (ys.max() ?? first.y) - (ys.min() ?? first.y))

                var el = baseElement(
                    id: elemId,
                    type: "line",
                    x: first.x,
                    y: first.y,
                    width: w,
                    height: h,
                    strokeColor: strokeColor,
                    backgroundColor: bgColor,
                    strokeWidth: strokeW,
                    strokeStyle: strokeStyle,
                    opacity: opacityPct,
                    groupId: groupId,
                    roundness: nil,
                    seed: seed,
                    nonce: nonce,
                    nowMs: nowMs
                )
                el["points"] = relPoints
                el["polygon"] = shouldClose && relPoints.count >= 4
                el["lastCommittedPoint"] = NSNull()
                el["startBinding"] = NSNull()
                el["endBinding"] = NSNull()
                el["startArrowhead"] = NSNull()
                el["endArrowhead"] = NSNull()
                elements.append(el)

            case .text(let origin, let text, let fontSize):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let pt = mapPoint(origin)
                let scaledFont = max(12.0, min(64.0, fontSize * scale))
                let estW = max(24.0, CGFloat(trimmed.count) * scaledFont * 0.62)
                let estH = scaledFont * 1.3
                var el = baseElement(
                    id: elemId,
                    type: "text",
                    x: pt.x,
                    y: max(0, pt.y - scaledFont),
                    width: estW,
                    height: estH,
                    strokeColor: bgColor != "transparent" ? bgColor : (strokeColor != "transparent" ? strokeColor : "#1e1e1e"),
                    backgroundColor: "transparent",
                    strokeWidth: 1,
                    strokeStyle: "solid",
                    opacity: opacityPct,
                    groupId: groupId,
                    roundness: nil,
                    seed: seed,
                    nonce: nonce,
                    nowMs: nowMs
                )
                el["text"] = trimmed
                el["originalText"] = trimmed
                el["fontSize"] = round2(scaledFont)
                el["fontFamily"] = 2
                el["textAlign"] = "left"
                el["verticalAlign"] = "top"
                el["lineHeight"] = 1.25
                el["autoResize"] = true
                el["containerId"] = NSNull()
                elements.append(el)
            }
        }

        guard !elements.isEmpty else { return nil }
        let payload: [String: Any] = [
            "type": "excalidraw/clipboard",
            "elements": elements,
            "files": [String: Any]()
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let jsonStr = String(data: jsonData, encoding: .utf8) else {
            return nil
        }
        return ConversionResult(clipboardJSON: jsonStr, elementCount: elements.count)
    }

    private static func baseElement(
        id: String,
        type: String,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        strokeColor: String,
        backgroundColor: String,
        strokeWidth: Double,
        strokeStyle: String,
        opacity: Int,
        groupId: String,
        roundness: [String: Any]?,
        seed: Int,
        nonce: Int,
        nowMs: Int64
    ) -> [String: Any] {
        [
            "id": id,
            "type": type,
            "x": round2(x),
            "y": round2(y),
            "width": round2(width),
            "height": round2(height),
            "angle": 0,
            "strokeColor": strokeColor,
            "backgroundColor": backgroundColor,
            "fillStyle": "solid",
            "strokeWidth": round2(CGFloat(strokeWidth)),
            "strokeStyle": strokeStyle,
            "roughness": 0,
            "opacity": opacity,
            "groupIds": [groupId],
            "frameId": NSNull(),
            "roundness": roundness ?? NSNull(),
            "seed": seed,
            "version": 1,
            "versionNonce": nonce,
            "isDeleted": false,
            "boundElements": NSNull(),
            "updated": nowMs,
            "link": NSNull(),
            "locked": false
        ]
    }

    private static func round2(_ v: CGFloat) -> Double {
        (Double(v) * 100.0).rounded() / 100.0
    }

    private static func sanitizeSVG(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = s.range(of: "<svg", options: .caseInsensitive),
           let end = s.range(of: "</svg>", options: [.caseInsensitive, .backwards]) {
            s = String(s[start.lowerBound..<end.upperBound])
        }
        // Escape stray bare ampersands that would otherwise break XMLParser
        s = s.replacingOccurrences(
            of: #"&(?!(?:amp|lt|gt|quot|apos|#\d+|#x[0-9a-fA-F]+);)"#,
            with: "&amp;",
            options: .regularExpression
        )
        return s
    }
}

// MARK: - Internal SVG Parser & Geometry Tessellator

private struct ParsedSVGShape {
    enum Kind {
        case ellipse(CGRect)
        case rectangle(CGRect, cornerRadius: CGFloat)
        case polyline([CGPoint], closed: Bool)
        case text(CGPoint, String, fontSize: CGFloat)
    }

    let kind: Kind
    let fillColor: String
    let strokeColor: String
    let strokeWidth: CGFloat
    let opacity: CGFloat
    let isDashed: Bool

    var bounds: CGRect {
        switch kind {
        case .ellipse(let r), .rectangle(let r, _):
            return r
        case .polyline(let pts, _):
            guard let first = pts.first else { return .zero }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in pts {
                if p.x < minX { minX = p.x }
                if p.x > maxX { maxX = p.x }
                if p.y < minY { minY = p.y }
                if p.y > maxY { maxY = p.y }
            }
            return CGRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY))
        case .text(let pt, let txt, let size):
            return CGRect(x: pt.x, y: max(0, pt.y - size), width: max(10, CGFloat(txt.count) * size * 0.6), height: size * 1.2)
        }
    }
}

private struct SVGStyleState {
    var fill: String = "#1e1e1e"
    var stroke: String = "transparent"
    var strokeWidth: CGFloat = 2.0
    var opacity: CGFloat = 1.0
    var fillOpacity: CGFloat = 1.0
    var isDashed: Bool = false
    var transform: CGAffineTransform = .identity
}

private final class SVGParserDelegate: NSObject, XMLParserDelegate {
    var shapes: [ParsedSVGShape] = []
    private var styleStack: [SVGStyleState] = [SVGStyleState()]
    private var gradients: [String: String] = [:]
    private var activeGradientID: String?
    private var inDefs: Bool = false
    private var activeTextOrigin: CGPoint?
    private var activeTextStyle: SVGStyleState?
    private var activeTextFontSize: CGFloat = 18
    private var activeTextBuffer: String = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let tag = elementName.lowercased()
        let attrs = mergedAttributes(attributeDict)

        if tag == "defs" || tag == "clippath" || tag == "mask" || tag == "filter" {
            inDefs = true
            styleStack.append(styleStack.last ?? SVGStyleState())
            return
        }

        if tag == "lineargradient" || tag == "radialgradient" {
            activeGradientID = attrs["id"]
            styleStack.append(styleStack.last ?? SVGStyleState())
            return
        }

        if tag == "stop", let gid = activeGradientID {
            if gradients[gid] == nil, let stopCol = attrs["stop-color"],
               let resolved = resolveColor(stopCol) {
                gradients[gid] = resolved
            }
            styleStack.append(styleStack.last ?? SVGStyleState())
            return
        }

        var nextStyle = styleStack.last ?? SVGStyleState()
        applyStyle(attrs: attrs, onto: &nextStyle)
        styleStack.append(nextStyle)

        if inDefs { return }

        let fillCol = effectiveColor(nextStyle.fill)
        let strokeCol = effectiveColor(nextStyle.stroke)
        // Ensure a visible color if both fill & stroke became transparent
        let finalStroke = (fillCol == "transparent" && strokeCol == "transparent") ? "#1e1e1e" : strokeCol
        let finalOpacity = max(0.05, min(1.0, nextStyle.opacity * (fillCol != "transparent" ? nextStyle.fillOpacity : 1.0)))

        switch tag {
        case "circle":
            let cx = num(attrs["cx"]) ?? 0
            let cy = num(attrs["cy"]) ?? 0
            let r = num(attrs["r"]) ?? 0
            guard r > 0.1 else { return }
            appendEllipseOrPolygon(cx: cx, cy: cy, rx: r, ry: r, style: nextStyle, fill: fillCol, stroke: finalStroke, opacity: finalOpacity)

        case "ellipse":
            let cx = num(attrs["cx"]) ?? 0
            let cy = num(attrs["cy"]) ?? 0
            let rx = num(attrs["rx"]) ?? 0
            let ry = num(attrs["ry"]) ?? 0
            guard rx > 0.1, ry > 0.1 else { return }
            appendEllipseOrPolygon(cx: cx, cy: cy, rx: rx, ry: ry, style: nextStyle, fill: fillCol, stroke: finalStroke, opacity: finalOpacity)

        case "rect":
            let x = num(attrs["x"]) ?? 0
            let y = num(attrs["y"]) ?? 0
            let w = num(attrs["width"]) ?? 0
            let h = num(attrs["height"]) ?? 0
            let rx = num(attrs["rx"]) ?? num(attrs["ry"]) ?? 0
            guard w > 0.2, h > 0.2 else { return }
            let t = nextStyle.transform
            if abs(t.b) < 0.001 && abs(t.c) < 0.001 {
                let p1 = CGPoint(x: x, y: y).applying(t)
                let p2 = CGPoint(x: x + w, y: y + h).applying(t)
                let rect = CGRect(
                    x: min(p1.x, p2.x),
                    y: min(p1.y, p2.y),
                    width: abs(p2.x - p1.x),
                    height: abs(p2.y - p1.y)
                )
                shapes.append(ParsedSVGShape(
                    kind: .rectangle(rect, cornerRadius: rx * abs(t.a)),
                    fillColor: fillCol,
                    strokeColor: finalStroke,
                    strokeWidth: nextStyle.strokeWidth,
                    opacity: finalOpacity,
                    isDashed: nextStyle.isDashed
                ))
            } else {
                let corners = [
                    CGPoint(x: x, y: y),
                    CGPoint(x: x + w, y: y),
                    CGPoint(x: x + w, y: y + h),
                    CGPoint(x: x, y: y + h)
                ].map { $0.applying(t) }
                shapes.append(ParsedSVGShape(
                    kind: .polyline(corners, closed: true),
                    fillColor: fillCol,
                    strokeColor: finalStroke,
                    strokeWidth: nextStyle.strokeWidth,
                    opacity: finalOpacity,
                    isDashed: nextStyle.isDashed
                ))
            }

        case "line":
            let p1 = CGPoint(x: num(attrs["x1"]) ?? 0, y: num(attrs["y1"]) ?? 0).applying(nextStyle.transform)
            let p2 = CGPoint(x: num(attrs["x2"]) ?? 0, y: num(attrs["y2"]) ?? 0).applying(nextStyle.transform)
            shapes.append(ParsedSVGShape(
                kind: .polyline([p1, p2], closed: false),
                fillColor: "transparent",
                strokeColor: finalStroke == "transparent" ? "#1e1e1e" : finalStroke,
                strokeWidth: nextStyle.strokeWidth,
                opacity: finalOpacity,
                isDashed: nextStyle.isDashed
            ))

        case "polygon", "polyline":
            let pts = parsePointList(attrs["points"] ?? "").map { $0.applying(nextStyle.transform) }
            guard pts.count >= 2 else { return }
            let closed = (tag == "polygon")
            shapes.append(ParsedSVGShape(
                kind: .polyline(pts, closed: closed),
                fillColor: closed ? fillCol : "transparent",
                strokeColor: finalStroke,
                strokeWidth: nextStyle.strokeWidth,
                opacity: finalOpacity,
                isDashed: nextStyle.isDashed
            ))

        case "path":
            guard let d = attrs["d"], !d.isEmpty else { return }
            let subpaths = SVGPathTessellator.tessellate(d: d)
            for sp in subpaths where sp.points.count >= 2 {
                let transformed = sp.points.map { $0.applying(nextStyle.transform) }
                shapes.append(ParsedSVGShape(
                    kind: .polyline(transformed, closed: sp.closed),
                    fillColor: (sp.closed || fillCol != "transparent") ? fillCol : "transparent",
                    strokeColor: finalStroke,
                    strokeWidth: nextStyle.strokeWidth,
                    opacity: finalOpacity,
                    isDashed: nextStyle.isDashed
                ))
            }

        case "text":
            let x = num(attrs["x"]) ?? 0
            let y = num(attrs["y"]) ?? 0
            activeTextOrigin = CGPoint(x: x, y: y).applying(nextStyle.transform)
            activeTextStyle = nextStyle
            activeTextFontSize = num(attrs["font-size"]) ?? 18
            activeTextBuffer = ""

        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if activeTextOrigin != nil {
            activeTextBuffer += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let tag = elementName.lowercased()
        if tag == "text", let origin = activeTextOrigin, let style = activeTextStyle {
            let trimmed = activeTextBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                shapes.append(ParsedSVGShape(
                    kind: .text(origin, trimmed, fontSize: activeTextFontSize),
                    fillColor: effectiveColor(style.fill),
                    strokeColor: effectiveColor(style.stroke),
                    strokeWidth: 1,
                    opacity: style.opacity,
                    isDashed: false
                ))
            }
            activeTextOrigin = nil
            activeTextStyle = nil
            activeTextBuffer = ""
        }
        if tag == "lineargradient" || tag == "radialgradient" {
            activeGradientID = nil
        }
        if tag == "defs" || tag == "clippath" || tag == "mask" || tag == "filter" {
            inDefs = false
        }
        if styleStack.count > 1 {
            styleStack.removeLast()
        }
    }

    private func appendEllipseOrPolygon(
        cx: CGFloat,
        cy: CGFloat,
        rx: CGFloat,
        ry: CGFloat,
        style: SVGStyleState,
        fill: String,
        stroke: String,
        opacity: CGFloat
    ) {
        let t = style.transform
        if abs(t.b) < 0.001 && abs(t.c) < 0.001 {
            let c = CGPoint(x: cx, y: cy).applying(t)
            let srx = rx * abs(t.a)
            let sry = ry * abs(t.d)
            let rect = CGRect(x: c.x - srx, y: c.y - sry, width: srx * 2, height: sry * 2)
            shapes.append(ParsedSVGShape(
                kind: .ellipse(rect),
                fillColor: fill,
                strokeColor: stroke,
                strokeWidth: style.strokeWidth,
                opacity: opacity,
                isDashed: style.isDashed
            ))
        } else {
            let steps = 28
            let pts: [CGPoint] = (0..<steps).map { i in
                let a = (CGFloat(i) / CGFloat(steps)) * 2.0 * .pi
                return CGPoint(x: cx + cos(a) * rx, y: cy + sin(a) * ry).applying(t)
            }
            shapes.append(ParsedSVGShape(
                kind: .polyline(pts, closed: true),
                fillColor: fill,
                strokeColor: stroke,
                strokeWidth: style.strokeWidth,
                opacity: opacity,
                isDashed: style.isDashed
            ))
        }
    }

    private func mergedAttributes(_ raw: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in raw {
            out[k.lowercased()] = v
        }
        if let styleStr = out["style"] {
            for decl in styleStr.split(separator: ";") {
                let parts = decl.split(separator: ":", maxSplits: 1)
                if parts.count == 2 {
                    let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let val = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !key.isEmpty { out[key] = val }
                }
            }
        }
        return out
    }

    private func applyStyle(attrs: [String: String], onto style: inout SVGStyleState) {
        if let f = attrs["fill"] { style.fill = f }
        if let s = attrs["stroke"] { style.stroke = s }
        if let sw = attrs["stroke-width"], let v = num(sw) { style.strokeWidth = v }
        if let op = attrs["opacity"], let v = num(op) { style.opacity *= v }
        if let fop = attrs["fill-opacity"], let v = num(fop) { style.fillOpacity *= v }
        if let dash = attrs["stroke-dasharray"], !dash.isEmpty, dash.lowercased() != "none" {
            style.isDashed = true
        }
        if let tr = attrs["transform"], !tr.isEmpty {
            style.transform = parseTransform(tr).concatenating(style.transform)
        }
    }

    private func effectiveColor(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "transparent" }
        let lower = trimmed.lowercased()
        if lower == "none" || lower == "transparent" { return "transparent" }
        if lower.hasPrefix("url(#") {
            let id = String(trimmed.dropFirst(5).prefix(while: { $0 != ")" && $0 != "'" && $0 != "\"" }))
            return gradients[id] ?? "#d62828"
        }
        return resolveColor(trimmed) ?? "#1e1e1e"
    }

    private func resolveColor(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower == "none" || lower == "transparent" { return "transparent" }
        if lower.hasPrefix("#") {
            if lower.count == 4 {
                let chars = Array(lower.dropFirst())
                return "#\(chars[0])\(chars[0])\(chars[1])\(chars[1])\(chars[2])\(chars[2])"
            }
            return lower
        }
        if lower.hasPrefix("rgb") {
            let nums = parseNumbers(lower)
            if nums.count >= 3 {
                let r = max(0, min(255, Int(nums[0].rounded())))
                let g = max(0, min(255, Int(nums[1].rounded())))
                let b = max(0, min(255, Int(nums[2].rounded())))
                return String(format: "#%02x%02x%02x", r, g, b)
            }
        }
        let named: [String: String] = [
            "black": "#111827", "white": "#ffffff", "red": "#dc2626", "crimson": "#dc143c",
            "darkred": "#7f1d1d", "firebrick": "#b91c1c", "scarlet": "#e11d48", "maroon": "#800000",
            "orange": "#f97316", "darkorange": "#ea580c", "yellow": "#facc15", "gold": "#eab308",
            "amber": "#f59e0b", "green": "#16a34a", "lime": "#65a30d", "darkgreen": "#166534",
            "teal": "#0d9488", "cyan": "#06b6d4", "aqua": "#22d3ee", "blue": "#2563eb",
            "royalblue": "#1d4ed8", "navy": "#1e3a8a", "skyblue": "#38bdf8", "indigo": "#4f46e5",
            "purple": "#9333ea", "violet": "#7c3aed", "pink": "#ec4899", "brown": "#78350f",
            "gray": "#6b7280", "grey": "#6b7280", "darkgray": "#374151", "darkgrey": "#374151",
            "lightgray": "#d1d5db", "lightgrey": "#d1d5db", "silver": "#cbd5e1", "charcoal": "#1f2937"
        ]
        return named[lower]
    }

    private func num(_ raw: String?) -> CGFloat? {
        guard let raw else { return nil }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "px", with: "")
            .replacingOccurrences(of: "pt", with: "")
        return Double(cleaned).map { CGFloat($0) }
    }

    private func parsePointList(_ raw: String) -> [CGPoint] {
        let nums = parseNumbers(raw)
        var pts: [CGPoint] = []
        var i = 0
        while i + 1 < nums.count {
            pts.append(CGPoint(x: nums[i], y: nums[i + 1]))
            i += 2
        }
        return pts
    }

    private func parseNumbers(_ raw: String) -> [CGFloat] {
        guard let regex = try? NSRegularExpression(pattern: "[-+]?(?:\\d+\\.?\\d*|\\.\\d+)(?:[eE][-+]?\\d+)?") else {
            return []
        }
        let ns = raw as NSString
        return regex.matches(in: raw, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            Double(ns.substring(with: m.range)).map { CGFloat($0) }
        }
    }

    private func parseTransform(_ raw: String) -> CGAffineTransform {
        guard let regex = try? NSRegularExpression(pattern: "(translate|scale|rotate|matrix)\\s*\\(([^)]*)\\)") else {
            return .identity
        }
        let ns = raw as NSString
        var result = CGAffineTransform.identity
        for match in regex.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
            let fn = ns.substring(with: match.range(at: 1)).lowercased()
            let vals = parseNumbers(ns.substring(with: match.range(at: 2)))
            var t = CGAffineTransform.identity
            switch fn {
            case "translate" where !vals.isEmpty:
                t = CGAffineTransform(translationX: vals[0], y: vals.count > 1 ? vals[1] : 0)
            case "scale" where !vals.isEmpty:
                t = CGAffineTransform(scaleX: vals[0], y: vals.count > 1 ? vals[1] : vals[0])
            case "rotate" where !vals.isEmpty:
                let rad = vals[0] * .pi / 180.0
                if vals.count >= 3 {
                    let cx = vals[1], cy = vals[2]
                    t = CGAffineTransform(translationX: cx, y: cy)
                        .rotated(by: rad)
                        .translatedBy(x: -cx, y: -cy)
                } else {
                    t = CGAffineTransform(rotationAngle: rad)
                }
            case "matrix" where vals.count >= 6:
                t = CGAffineTransform(a: vals[0], b: vals[1], c: vals[2], d: vals[3], tx: vals[4], ty: vals[5])
            default:
                break
            }
            result = t.concatenating(result)
        }
        return result
    }
}

// MARK: - Full SVG Path Data Tessellator (M/L/H/V/C/S/Q/T/A/Z)

private struct TessellatedSubpath {
    let points: [CGPoint]
    let closed: Bool
}

private enum SVGPathTessellator {
    static func tessellate(d: String) -> [TessellatedSubpath] {
        let tokens = tokenize(d)
        var idx = 0
        var subpaths: [TessellatedSubpath] = []
        var currentPts: [CGPoint] = []
        var cur = CGPoint.zero
        var start = CGPoint.zero
        var lastCubicCtrl: CGPoint?
        var lastQuadCtrl: CGPoint?
        var activeCmd: Character = "M"

        func flush(closed: Bool) {
            if currentPts.count >= 2 {
                subpaths.append(TessellatedSubpath(points: currentPts, closed: closed))
            }
            currentPts.removeAll(keepingCapacity: true)
        }

        func nextNum() -> CGFloat? {
            guard idx < tokens.count, case .number(let v) = tokens[idx] else { return nil }
            idx += 1
            return v
        }

        while idx < tokens.count {
            if case .command(let c) = tokens[idx] {
                activeCmd = c
                idx += 1
                if c == "Z" || c == "z" {
                    if let first = currentPts.first, hypot(cur.x - first.x, cur.y - first.y) > 0.5 {
                        currentPts.append(first)
                    }
                    cur = start
                    flush(closed: true)
                    lastCubicCtrl = nil
                    lastQuadCtrl = nil
                    continue
                }
            }

            switch activeCmd {
            case "M", "m":
                guard let x = nextNum(), let y = nextNum() else { idx += 1; continue }
                flush(closed: false)
                let pt = activeCmd == "m" ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                cur = pt
                start = pt
                currentPts = [pt]
                lastCubicCtrl = nil
                lastQuadCtrl = nil
                activeCmd = (activeCmd == "m") ? "l" : "L"

            case "L", "l":
                guard let x = nextNum(), let y = nextNum() else { idx += 1; continue }
                let pt = activeCmd == "l" ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                if currentPts.isEmpty { currentPts.append(cur) }
                currentPts.append(pt)
                cur = pt
                lastCubicCtrl = nil
                lastQuadCtrl = nil

            case "H", "h":
                guard let x = nextNum() else { idx += 1; continue }
                let pt = CGPoint(x: activeCmd == "h" ? cur.x + x : x, y: cur.y)
                if currentPts.isEmpty { currentPts.append(cur) }
                currentPts.append(pt)
                cur = pt
                lastCubicCtrl = nil
                lastQuadCtrl = nil

            case "V", "v":
                guard let y = nextNum() else { idx += 1; continue }
                let pt = CGPoint(x: cur.x, y: activeCmd == "v" ? cur.y + y : y)
                if currentPts.isEmpty { currentPts.append(cur) }
                currentPts.append(pt)
                cur = pt
                lastCubicCtrl = nil
                lastQuadCtrl = nil

            case "C", "c":
                guard let x1 = nextNum(), let y1 = nextNum(),
                      let x2 = nextNum(), let y2 = nextNum(),
                      let x = nextNum(), let y = nextNum() else { idx += 1; continue }
                let rel = (activeCmd == "c")
                let c1 = rel ? CGPoint(x: cur.x + x1, y: cur.y + y1) : CGPoint(x: x1, y: y1)
                let c2 = rel ? CGPoint(x: cur.x + x2, y: cur.y + y2) : CGPoint(x: x2, y: y2)
                let p2 = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                appendCubic(from: cur, c1: c1, c2: c2, to: p2, into: &currentPts)
                cur = p2
                lastCubicCtrl = c2
                lastQuadCtrl = nil

            case "S", "s":
                guard let x2 = nextNum(), let y2 = nextNum(),
                      let x = nextNum(), let y = nextNum() else { idx += 1; continue }
                let rel = (activeCmd == "s")
                let c1 = lastCubicCtrl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                let c2 = rel ? CGPoint(x: cur.x + x2, y: cur.y + y2) : CGPoint(x: x2, y: y2)
                let p2 = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                appendCubic(from: cur, c1: c1, c2: c2, to: p2, into: &currentPts)
                cur = p2
                lastCubicCtrl = c2
                lastQuadCtrl = nil

            case "Q", "q":
                guard let x1 = nextNum(), let y1 = nextNum(),
                      let x = nextNum(), let y = nextNum() else { idx += 1; continue }
                let rel = (activeCmd == "q")
                let c1 = rel ? CGPoint(x: cur.x + x1, y: cur.y + y1) : CGPoint(x: x1, y: y1)
                let p2 = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                appendQuad(from: cur, c1: c1, to: p2, into: &currentPts)
                cur = p2
                lastQuadCtrl = c1
                lastCubicCtrl = nil

            case "T", "t":
                guard let x = nextNum(), let y = nextNum() else { idx += 1; continue }
                let rel = (activeCmd == "t")
                let c1 = lastQuadCtrl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                let p2 = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                appendQuad(from: cur, c1: c1, to: p2, into: &currentPts)
                cur = p2
                lastQuadCtrl = c1
                lastCubicCtrl = nil

            case "A", "a":
                guard let rx = nextNum(), let ry = nextNum(),
                      let rot = nextNum(), let largeArc = nextNum(), let sweep = nextNum(),
                      let x = nextNum(), let y = nextNum() else { idx += 1; continue }
                let rel = (activeCmd == "a")
                let p2 = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                appendArc(from: cur, to: p2, rx: abs(rx), ry: abs(ry), xAxisRotDeg: rot, largeArc: largeArc != 0, sweep: sweep != 0, into: &currentPts)
                cur = p2
                lastCubicCtrl = nil
                lastQuadCtrl = nil

            default:
                idx += 1
            }
        }

        flush(closed: false)
        return subpaths
    }

    private static func appendCubic(from p0: CGPoint, c1: CGPoint, c2: CGPoint, to p3: CGPoint, into pts: inout [CGPoint]) {
        if pts.isEmpty { pts.append(p0) }
        let dist = hypot(p3.x - p0.x, p3.y - p0.y) + hypot(c1.x - p0.x, c1.y - p0.y) + hypot(p3.x - c2.x, p3.y - c2.y)
        let steps = max(6, min(18, Int(dist / 16.0)))
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let mt = 1 - t
            let x = mt*mt*mt*p0.x + 3*mt*mt*t*c1.x + 3*mt*t*t*c2.x + t*t*t*p3.x
            let y = mt*mt*mt*p0.y + 3*mt*mt*t*c1.y + 3*mt*t*t*c2.y + t*t*t*p3.y
            pts.append(CGPoint(x: x, y: y))
        }
    }

    private static func appendQuad(from p0: CGPoint, c1: CGPoint, to p2: CGPoint, into pts: inout [CGPoint]) {
        if pts.isEmpty { pts.append(p0) }
        let dist = hypot(p2.x - p0.x, p2.y - p0.y) + hypot(c1.x - p0.x, c1.y - p0.y)
        let steps = max(6, min(14, Int(dist / 16.0)))
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let mt = 1 - t
            let x = mt*mt*p0.x + 2*mt*t*c1.x + t*t*p2.x
            let y = mt*mt*p0.y + 2*mt*t*c1.y + t*t*p2.y
            pts.append(CGPoint(x: x, y: y))
        }
    }

    private static func appendArc(
        from p1: CGPoint,
        to p2: CGPoint,
        rx inputRx: CGFloat,
        ry inputRy: CGFloat,
        xAxisRotDeg: CGFloat,
        largeArc: Bool,
        sweep: Bool,
        into pts: inout [CGPoint]
    ) {
        if pts.isEmpty { pts.append(p1) }
        guard inputRx > 0.01, inputRy > 0.01, hypot(p2.x - p1.x, p2.y - p1.y) > 0.01 else {
            pts.append(p2)
            return
        }
        let phi = xAxisRotDeg * .pi / 180.0
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx2 = (p1.x - p2.x) * 0.5
        let dy2 = (p1.y - p2.y) * 0.5
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        var rx = inputRx, ry = inputRy
        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1.0 {
            let s = sqrt(lambda)
            rx *= s
            ry *= s
        }

        let numTerm = max(0, rx*rx*ry*ry - rx*rx*y1p*y1p - ry*ry*x1p*x1p)
        let denTerm = max(0.0001, rx*rx*y1p*y1p + ry*ry*x1p*x1p)
        let factor = (largeArc == sweep ? -1.0 : 1.0) * sqrt(numTerm / denTerm)
        let cxp = factor * (rx * y1p / ry)
        let cyp = factor * -(ry * x1p / rx)

        let cx = cosPhi * cxp - sinPhi * cyp + (p1.x + p2.x) * 0.5
        let cy = sinPhi * cxp + cosPhi * cyp + (p1.y + p2.y) * 0.5

        func vecAngle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let mag = max(0.0001, hypot(ux, uy) * hypot(vx, vy))
            let a = acos(max(-1, min(1, dot / mag)))
            return (ux * vy - uy * vx) < 0 ? -a : a
        }

        let theta1 = vecAngle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var dTheta = vecAngle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        if !sweep && dTheta > 0 { dTheta -= 2 * .pi }
        if sweep && dTheta < 0 { dTheta += 2 * .pi }

        let steps = max(8, min(28, Int(abs(dTheta) / (.pi / 12.0))))
        for i in 1...steps {
            let t = theta1 + dTheta * (CGFloat(i) / CGFloat(steps))
            let px = rx * cos(t)
            let py = ry * sin(t)
            pts.append(CGPoint(
                x: cosPhi * px - sinPhi * py + cx,
                y: sinPhi * px + cosPhi * py + cy
            ))
        }
    }

    private enum Token {
        case command(Character)
        case number(CGFloat)
    }

    private static func tokenize(_ d: String) -> [Token] {
        guard let regex = try? NSRegularExpression(pattern: "([MmLlHhVvCcSsQqTtAaZz])|([-+]?(?:\\d+\\.?\\d*|\\.\\d+)(?:[eE][-+]?\\d+)?)") else {
            return []
        }
        let ns = d as NSString
        var out: [Token] = []
        for match in regex.matches(in: d, range: NSRange(location: 0, length: ns.length)) {
            if match.range(at: 1).location != NSNotFound {
                let s = ns.substring(with: match.range(at: 1))
                if let ch = s.first { out.append(.command(ch)) }
            } else if match.range(at: 2).location != NSNotFound {
                if let val = Double(ns.substring(with: match.range(at: 2))) {
                    out.append(.number(CGFloat(val)))
                }
            }
        }
        return out
    }
}
