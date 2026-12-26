import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import ScreenCaptureKit
import HercaiCore

/// Visual grounding overlay drawn ONLY onto screenshots sent to the AI model (never shown on the user's screen).
public enum VisualGroundingOverlayMode: Sendable, Equatable {
    case none
    /// Draws crisp Set-of-Mark numbered ID badges (`[1]`, `[2]`, ...) + bounding boxes over interactive UI elements
    /// plus subtle 200-unit edge ruler ticks so the model never misclicks buttons/inputs/videos.
    case setOfMark
    /// Draws a full 0..1000 precision coordinate grid (100-unit labeled major lines + 50-unit minor lines)
    /// plus active canvas bounds so the model plans & verifies drawings with millimeter coordinate precision.
    case coordinateGrid
}

/// Fast (~6-10ms on M2) off-main-actor CoreGraphics + CoreText visual grounding annotator.
public enum VisualGroundingAnnotator {
    public static func annotate(
        image: CGImage,
        mode: VisualGroundingOverlayMode,
        elements: [UIElementNode] = [],
        displayFrame: CGRect? = nil,
        windowFrame: CGRect? = nil
    ) -> CGImage {
        guard mode != .none else { return image }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return image }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }

        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.draw(image, in: fullRect)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(true)

        let w = CGFloat(width)
        let h = CGFloat(height)

        switch mode {
        case .none:
            return image

        case .coordinateGrid:
            drawCoordinateGrid(in: ctx, width: w, height: h, displayFrame: displayFrame, windowFrame: windowFrame)

        case .setOfMark:
            drawEdgeRulerTicks(in: ctx, width: w, height: h, step: 200)
            drawSetOfMarkBadges(in: ctx, width: w, height: h, elements: elements, displayFrame: displayFrame)
        }

        return ctx.makeImage() ?? image
    }

    private static func drawCoordinateGrid(
        in ctx: CGContext,
        width: CGFloat,
        height: CGFloat,
        displayFrame: CGRect?,
        windowFrame: CGRect?
    ) {
        // 1. Subtle 50-unit minor subdivisions
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(red: 0.08, green: 0.52, blue: 0.88, alpha: 0.10))
        ctx.setLineWidth(0.75)
        for v in stride(from: 50, through: 950, by: 100) {
            let x = (CGFloat(v) / 1000.0) * width
            let y = height - (CGFloat(v) / 1000.0) * height
            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x, y: height))
            ctx.move(to: CGPoint(x: 0, y: y))
            ctx.addLine(to: CGPoint(x: width, y: y))
        }
        ctx.strokePath()
        ctx.restoreGState()

        // 2. Crisp 100-unit major lines + high-contrast edge labels on all 4 sides
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(red: 0.06, green: 0.48, blue: 0.86, alpha: 0.28))
        ctx.setLineWidth(1.0)
        for v in stride(from: 100, through: 900, by: 100) {
            let x = (CGFloat(v) / 1000.0) * width
            let y = height - (CGFloat(v) / 1000.0) * height
            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x, y: height))
            ctx.move(to: CGPoint(x: 0, y: y))
            ctx.addLine(to: CGPoint(x: width, y: y))
        }
        ctx.strokePath()
        ctx.restoreGState()

        // 3. Optional subtle dashed outline of Active Window Canvas Bounds
        if let win = windowFrame, let disp = displayFrame, disp.width > 0, disp.height > 0 {
            let rx = ((win.minX - disp.minX) / disp.width) * width
            let rw = (win.width / disp.width) * width
            let rh = (win.height / disp.height) * height
            let ry = height - ((win.minY - disp.minY) / disp.height) * height - rh
            let box = CGRect(x: rx, y: ry, width: rw, height: rh).intersection(CGRect(x: 1, y: 1, width: width - 2, height: height - 2))
            if !box.isNull && box.width > 40 && box.height > 40 {
                ctx.saveGState()
                ctx.setStrokeColor(CGColor(red: 0.90, green: 0.25, blue: 0.22, alpha: 0.45))
                ctx.setLineWidth(1.5)
                ctx.setLineDash(phase: 0, lengths: [6, 4])
                ctx.stroke(box)
                ctx.restoreGState()
            }
        }

        // 4. Labeled pills (100..900) along top, bottom, left, right margins
        let pillBg = CGColor(red: 0.05, green: 0.08, blue: 0.14, alpha: 0.82)
        let pillText = CGColor(red: 0.96, green: 0.98, blue: 1.0, alpha: 1.0)
        for v in stride(from: 100, through: 900, by: 100) {
            let label = "\(v)"
            let x = (CGFloat(v) / 1000.0) * width
            let y = height - (CGFloat(v) / 1000.0) * height
            drawBadge(text: label, centeredAt: CGPoint(x: x, y: height - 11), in: ctx, bg: pillBg, fg: pillText, fontSize: 10.5)
            drawBadge(text: label, centeredAt: CGPoint(x: x, y: 11), in: ctx, bg: pillBg, fg: pillText, fontSize: 10.5)
            drawBadge(text: label, centeredAt: CGPoint(x: 17, y: y), in: ctx, bg: pillBg, fg: pillText, fontSize: 10.5)
            drawBadge(text: label, centeredAt: CGPoint(x: width - 17, y: y), in: ctx, bg: pillBg, fg: pillText, fontSize: 10.5)
        }
    }

    private static func drawEdgeRulerTicks(in ctx: CGContext, width: CGFloat, height: CGFloat, step: Int) {
        let pillBg = CGColor(red: 0.07, green: 0.09, blue: 0.13, alpha: 0.72)
        let pillText = CGColor(red: 0.88, green: 0.93, blue: 1.0, alpha: 0.95)
        for v in stride(from: step, through: 1000 - step, by: step) {
            let label = "\(v)"
            let x = (CGFloat(v) / 1000.0) * width
            let y = height - (CGFloat(v) / 1000.0) * height
            drawBadge(text: label, centeredAt: CGPoint(x: x, y: height - 10), in: ctx, bg: pillBg, fg: pillText, fontSize: 9.5)
            drawBadge(text: label, centeredAt: CGPoint(x: 15, y: y), in: ctx, bg: pillBg, fg: pillText, fontSize: 9.5)
        }
    }

    private static func drawSetOfMarkBadges(
        in ctx: CGContext,
        width: CGFloat,
        height: CGFloat,
        elements: [UIElementNode],
        displayFrame: CGRect?
    ) {
        guard !elements.isEmpty else { return }
        let disp = displayFrame ?? CGRect(x: 0, y: 0, width: width, height: height)
        guard disp.width > 0, disp.height > 0 else { return }

        var placedBadgeRects: [CGRect] = []
        let palette: [(CGColor, CGColor)] = [
            (CGColor(red: 0.86, green: 0.14, blue: 0.18, alpha: 0.92), CGColor(red: 0.95, green: 0.24, blue: 0.28, alpha: 0.78)),
            (CGColor(red: 0.08, green: 0.44, blue: 0.88, alpha: 0.92), CGColor(red: 0.18, green: 0.56, blue: 0.98, alpha: 0.78)),
            (CGColor(red: 0.06, green: 0.60, blue: 0.36, alpha: 0.92), CGColor(red: 0.14, green: 0.74, blue: 0.46, alpha: 0.78)),
            (CGColor(red: 0.78, green: 0.42, blue: 0.04, alpha: 0.92), CGColor(red: 0.94, green: 0.56, blue: 0.12, alpha: 0.78))
        ]
        let whiteText = CGColor(red: 1, green: 1, blue: 1, alpha: 1)

        for (idx, el) in elements.prefix(65).enumerated() {
            let rx = ((el.x - disp.minX) / disp.width) * width
            let rw = (el.width / disp.width) * width
            let rh = (el.height / disp.height) * height
            let ry = height - ((el.y - disp.minY) / disp.height) * height - rh
            let box = CGRect(x: rx, y: ry, width: rw, height: rh)
            guard box.width >= 6, box.height >= 6,
                  box.maxX > 0, box.minX < width,
                  box.maxY > 0, box.minY < height else {
                continue
            }

            let colors = palette[idx % palette.count]
            ctx.saveGState()
            ctx.setStrokeColor(colors.1)
            ctx.setLineWidth(1.25)
            ctx.stroke(box.insetBy(dx: -0.5, dy: -0.5))
            ctx.restoreGState()

            let label = "\(el.id)"
            let badgeW: CGFloat = max(18, CGFloat(label.count) * 7.2 + 8)
            let badgeH: CGFloat = 15
            var bx = max(badgeW * 0.5 + 2, min(width - badgeW * 0.5 - 2, box.minX + badgeW * 0.5))
            var by = max(badgeH * 0.5 + 2, min(height - badgeH * 0.5 - 2, box.maxY - badgeH * 0.5))
            var candidate = CGRect(x: bx - badgeW * 0.5, y: by - badgeH * 0.5, width: badgeW, height: badgeH)

            // De-clutter colliding badges cleanly by nudging right/down if needed
            if placedBadgeRects.contains(where: { $0.intersects(candidate) }) {
                bx = max(badgeW * 0.5 + 2, min(width - badgeW * 0.5 - 2, box.maxX - badgeW * 0.5))
                by = max(badgeH * 0.5 + 2, min(height - badgeH * 0.5 - 2, box.minY + badgeH * 0.5))
                candidate = CGRect(x: bx - badgeW * 0.5, y: by - badgeH * 0.5, width: badgeW, height: badgeH)
                if placedBadgeRects.contains(where: { $0.intersects(candidate) }) {
                    continue
                }
            }
            placedBadgeRects.append(candidate)
            drawBadge(text: label, centeredAt: CGPoint(x: bx, y: by), in: ctx, bg: colors.0, fg: whiteText, fontSize: 10.0)
        }
    }

    private static func drawBadge(
        text: String,
        centeredAt center: CGPoint,
        in ctx: CGContext,
        bg: CGColor,
        fg: CGColor,
        fontSize: CGFloat
    ) {
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, fontSize, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: fg
        ]
        guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else {
            return
        }
        let line = CTLineCreateWithAttributedString(attrStr)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let padX: CGFloat = 4.0
        let padY: CGFloat = 2.2
        let pillW = max(16, bounds.width + padX * 2)
        let pillH = max(13, bounds.height + padY * 2)
        let pillRect = CGRect(
            x: center.x - pillW * 0.5,
            y: center.y - pillH * 0.5,
            width: pillW,
            height: pillH
        )

        ctx.saveGState()
        let path = CGPath(roundedRect: pillRect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(bg)
        ctx.fillPath()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(
            x: pillRect.midX - bounds.width * 0.5 - bounds.origin.x,
            y: pillRect.midY - bounds.height * 0.5 - bounds.origin.y
        )
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

/// Lightweight 32x18 luma grid frame-difference detector to avoid sending static frames on M2.
public struct FrameDiffDetector: Sendable {
    public let threshold: Double
    private var previousLuma: [UInt8]?

    public init(threshold: Double = 0.015) {
        self.threshold = threshold
    }

    public mutating func hasSignificantChange(image: CGImage) -> Bool {
        let gridW = 32
        let gridH = 18
        var luma = [UInt8](repeating: 0, count: gridW * gridH)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &luma,
            width: gridW,
            height: gridH,
            bitsPerComponent: 8,
            bytesPerRow: gridW,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return true
        }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: gridW, height: gridH))

        defer { previousLuma = luma }
        guard let prev = previousLuma, prev.count == luma.count else {
            return true
        }

        var diffSum = 0
        for i in 0..<luma.count {
            diffSum += abs(Int(luma[i]) - Int(prev[i]))
        }
        let normalizedDiff = Double(diffSum) / (Double(luma.count) * 255.0)
        return normalizedDiff >= threshold
    }

    public mutating func reset() {
        previousLuma = nil
    }
}

public struct CapturedFrame: Sendable {
    public let jpegData: Data
    public let width: Int
    public let height: Int
    public let displayFrame: CGRect
    public let capturedAt: Date
    public let changedFromPrevious: Bool
}

public actor ScreenCaptureManager {
    private var diffDetector = FrameDiffDetector(threshold: 0.015)
    private let maxWidth: Int
    private let jpegQuality: Double

    public init(maxWidth: Int = 1280, jpegQuality: Double = 0.76) {
        self.maxWidth = maxWidth
        self.jpegQuality = jpegQuality
    }

    public func captureMainDisplay(
        force: Bool = false,
        targetDisplayFrame: CGRect? = nil,
        overlayMode: VisualGroundingOverlayMode = .none,
        elements: [UIElementNode] = [],
        windowFrame: CGRect? = nil
    ) async throws -> CapturedFrame? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let display: SCDisplay
        if let target = targetDisplayFrame,
           let matched = Self.bestMatchingDisplay(in: content.displays, for: target) {
            display = matched
        } else if let first = content.displays.first {
            display = first
        } else {
            throw NSError(domain: "Hercai.Capture", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "Yakalanacak ekran bulunamadı."
            ])
        }

        // Exclude Hercai's own Studio/overlay windows so on-demand screenshots show the user's real desktop
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundle = Bundle.main.bundleIdentifier
        let ownWindows = content.windows.filter { win in
            win.owningApplication?.processID == ownPID ||
            (ownBundle != nil && win.owningApplication?.bundleIdentifier == ownBundle)
        }

        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
        let config = SCStreamConfiguration()
        let scale = min(1.0, Double(maxWidth) / Double(max(1, display.width)))
        config.width = max(320, Int(Double(display.width) * scale))
        config.height = max(180, Int(Double(display.height) * scale))
        config.showsCursor = true
        config.capturesAudio = false

        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let changed = diffDetector.hasSignificantChange(image: cgImage)
        if !force && !changed {
            return nil
        }

        let finalImage: CGImage
        if overlayMode != .none {
            // ALWAYS use the exact captured `display.frame` so Set-of-Mark boxes & 0..1000 rulers
            // are 100% mathematically locked to the actual pixels in `cgImage` (zero multi-monitor drift!).
            finalImage = VisualGroundingAnnotator.annotate(
                image: cgImage,
                mode: overlayMode,
                elements: elements,
                displayFrame: display.frame,
                windowFrame: windowFrame
            )
        } else {
            finalImage = cgImage
        }

        guard let jpeg = encodeJPEG(image: finalImage, quality: jpegQuality) else {
            throw NSError(domain: "Hercai.Capture", code: 500, userInfo: [
                NSLocalizedDescriptionKey: "Ekran karesi JPEG formatına dönüştürülemedi."
            ])
        }

        return CapturedFrame(
            jpegData: jpeg,
            width: finalImage.width,
            height: finalImage.height,
            displayFrame: display.frame,
            capturedAt: Date(),
            changedFromPrevious: changed
        )
    }

    private static func bestMatchingDisplay(in displays: [SCDisplay], for target: CGRect) -> SCDisplay? {
        let center = CGPoint(x: target.midX, y: target.midY)
        if let exact = displays.first(where: { $0.frame.contains(center) }) {
            return exact
        }
        return displays.max(by: { lhs, rhs in
            let a = lhs.frame.intersection(target)
            let b = rhs.frame.intersection(target)
            let areaA = a.isNull ? 0 : a.width * a.height
            let areaB = b.isNull ? 0 : b.width * b.height
            return areaA < areaB
        })
    }

    public func resetDiff() {
        diffDetector.reset()
    }

    private func encodeJPEG(image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
