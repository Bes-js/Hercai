import Foundation
import CoreGraphics
import Vision
import ScreenCaptureKit
import HercaiCore

/// Runs 100% local on-device Apple Vision OCR on the M2 Neural Engine (~30ms)
/// to convert any non-accessible screen text (Canvas, Electron, WebViews, PDFs) into clickable UIElementNodes
/// WITHOUT ever sending an image over the network.
public actor LocalScreenOCR {
    public init() {}

    public func extractScreenTextElements(
        screenSize: CGSize,
        targetDisplayFrame: CGRect? = nil,
        windowFrame: CGRect? = nil,
        startingID: Int,
        maxElements: Int = 35
    ) async throws -> [UIElementNode] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let display: SCDisplay
        if let target = targetDisplayFrame ?? windowFrame,
           let matched = Self.bestMatchingDisplay(in: content.displays, for: target) {
            display = matched
        } else if let first = content.displays.first {
            display = first
        } else {
            return []
        }

        // Exclude Hercai's own windows so OCR NEVER reads Hercai's sidebar ("Ayarlar", "İzinler", etc.)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundle = Bundle.main.bundleIdentifier
        let ownWindows = content.windows.filter { win in
            win.owningApplication?.processID == ownPID ||
            (ownBundle != nil && win.owningApplication?.bundleIdentifier == ownBundle)
        }

        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
        let config = SCStreamConfiguration()
        let scale = min(1.0, 1440.0 / Double(max(1, display.frame.width)))
        config.width = max(480, Int(Double(display.frame.width) * scale))
        config.height = max(270, Int(Double(display.frame.height) * scale))
        config.showsCursor = false
        config.capturesAudio = false

        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let displayBounds = display.frame
        var scanImage = cgImage
        var scanOrigin = displayBounds.origin
        var scanSize = displayBounds.size.width > 0 ? displayBounds.size : screenSize

        // When a specific browser/app windowFrame is provided, crop OCR strictly to that window
        // for higher text clarity (video titles!) and zero background-window clutter.
        if let win = windowFrame {
            let clipped = win.intersection(displayBounds)
            if !clipped.isNull && clipped.width >= 160 && clipped.height >= 120 {
                let sx = Double(cgImage.width) / Double(displayBounds.width)
                let sy = Double(cgImage.height) / Double(displayBounds.height)
                let cropRect = CGRect(
                    x: ((clipped.minX - displayBounds.minX) * sx).rounded(.down),
                    y: ((clipped.minY - displayBounds.minY) * sy).rounded(.down),
                    width: (clipped.width * sx).rounded(.up),
                    height: (clipped.height * sy).rounded(.up)
                ).intersection(CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
                if !cropRect.isNull && cropRect.width >= 60 && cropRect.height >= 60,
                   let cropped = cgImage.cropping(to: cropRect) {
                    scanImage = cropped
                    scanOrigin = clipped.origin
                    scanSize = clipped.size
                }
            }
        }

        return try recognizeText(
            in: scanImage,
            screenSize: scanSize,
            displayOrigin: scanOrigin,
            startingID: startingID,
            maxElements: maxElements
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

    public func recognizeText(
        in cgImage: CGImage,
        screenSize: CGSize,
        displayOrigin: CGPoint = .zero,
        startingID: Int,
        maxElements: Int = 35
    ) throws -> [UIElementNode] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["tr-TR", "en-US"]

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        guard let observations = request.results else { return [] }

        var nodes: [UIElementNode] = []
        var nextID = startingID
        var seen = Set<String>()

        for obs in observations {
            guard nodes.count < maxElements else { break }
            guard let top = obs.topCandidates(1).first, top.confidence >= 0.45 else { continue }
            let text = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 2, !Self.isLikelyGarbageOCR(text) else { continue }

            // Vision boundingBox uses normalized bottom-left origin; convert to global macOS top-left AX coords
            let box = obs.boundingBox
            let localY = ((1.0 - box.maxY) * screenSize.height).rounded()
            // Ignore macOS top menu bar noise
            if localY < 24 { continue }
            let x = (displayOrigin.x + box.minX * screenSize.width).rounded()
            let y = (displayOrigin.y + localY).rounded()
            let w = max(12, (box.width * screenSize.width).rounded())
            let h = max(12, (box.height * screenSize.height).rounded())

            let cleanLabel = String(text.prefix(56))
            let dedup = "\(cleanLabel.lowercased())|\(Int(x / 20))|\(Int(y / 20))"
            guard seen.insert(dedup).inserted else { continue }

            nodes.append(UIElementNode(
                id: nextID,
                role: "OCRText",
                label: cleanLabel,
                value: nil,
                x: x,
                y: y,
                width: w,
                height: h,
                isSecure: false
            ))
            nextID += 1
        }
        return nodes
    }

    /// Targeted high-accuracy on-device Apple Vision OCR inside the active app's window
    /// to reliably locate visual buttons (e.g. YouTube's "Skip >|" overlay button) even when
    /// browser JavaScript-from-AppleEvents is disabled and WebKit hides the button from AX.
    public func findBestTextMatch(
        queries: [String],
        windowFrame: CGRect?,
        displayFrame: CGRect?,
        preferUpperVideoRegion: Bool = false
    ) async -> UIElementNode? {
        let normalizedQueries = queries
            .map { Self.normalizeOCRToken($0) }
            .filter { !$0.isEmpty }
        guard !normalizedQueries.isEmpty else { return nil }

        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
            return nil
        }
        let display: SCDisplay
        if let target = displayFrame ?? windowFrame,
           let matched = Self.bestMatchingDisplay(in: content.displays, for: target) {
            display = matched
        } else if let first = content.displays.first {
            display = first
        } else {
            return nil
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundle = Bundle.main.bundleIdentifier
        let ownWindows = content.windows.filter { win in
            win.owningApplication?.processID == ownPID ||
            (ownBundle != nil && win.owningApplication?.bundleIdentifier == ownBundle)
        }

        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
        let config = SCStreamConfiguration()
        // High resolution (up to 1920px wide) so small overlay buttons like "Skip >|" are crystal clear
        let scale = min(1.0, 1920.0 / Double(max(1, display.width)))
        config.width = max(640, Int(Double(display.width) * scale))
        config.height = max(360, Int(Double(display.height) * scale))
        config.showsCursor = false
        config.capturesAudio = false

        guard let fullImage = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else {
            return nil
        }

        let displayBounds = display.frame
        let imageWidth = Double(fullImage.width)
        let imageHeight = Double(fullImage.height)
        guard displayBounds.width > 0, displayBounds.height > 0, imageWidth > 0, imageHeight > 0 else {
            return nil
        }

        // Crop directly to the active app window so OCR is faster and cannot hit another app
        var scanImage = fullImage
        var scanGlobalRect = displayBounds
        if let win = windowFrame {
            let clipped = win.intersection(displayBounds)
            if !clipped.isNull && clipped.width >= 120 && clipped.height >= 100 {
                let scaleX = imageWidth / displayBounds.width
                let scaleY = imageHeight / displayBounds.height
                let cropRect = CGRect(
                    x: ((clipped.minX - displayBounds.minX) * scaleX).rounded(.down),
                    y: ((clipped.minY - displayBounds.minY) * scaleY).rounded(.down),
                    width: (clipped.width * scaleX).rounded(.up),
                    height: (clipped.height * scaleY).rounded(.up)
                ).intersection(CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))
                if !cropRect.isNull && cropRect.width >= 80 && cropRect.height >= 80,
                   let cropped = fullImage.cropping(to: cropRect) {
                    scanImage = cropped
                    scanGlobalRect = clipped
                }
            }
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US", "tr-TR"]
        request.minimumTextHeight = 0.01

        let handler = VNImageRequestHandler(cgImage: scanImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observations = request.results, !observations.isEmpty else { return nil }

        let skipAdRejectWords = ["#reklam", "sponsored", "views", "izlenme", "streamed", "learn more", "daha fazla", "my ad center"]
        var bestNode: UIElementNode?
        var bestScore = 0

        for obs in observations {
            let candidates = obs.topCandidates(3)
            for cand in candidates {
                guard cand.confidence >= 0.35 else { continue }
                let raw = cand.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard raw.count >= 2, !Self.isLikelyGarbageOCR(raw) else { continue }

                let norm = Self.normalizeOCRToken(raw)
                guard !norm.isEmpty else { continue }

                if preferUpperVideoRegion {
                    let lowerRaw = raw.lowercased()
                    if skipAdRejectWords.contains(where: { lowerRaw.contains($0) }) { continue }
                    // Reject countdown text like "Skip in 5" or "5 saniye sonra atla" — not clickable yet
                    if norm.range(of: #"\b(in\s*\d|sonra|\d\s*s\b)"#, options: .regularExpression) != nil {
                        continue
                    }
                }

                let box = obs.boundingBox
                let localY = (1.0 - box.maxY) * scanGlobalRect.height
                let x = (scanGlobalRect.minX + box.minX * scanGlobalRect.width).rounded()
                let y = (scanGlobalRect.minY + localY).rounded()
                let w = max(24, (box.width * scanGlobalRect.width).rounded())
                let h = max(18, (box.height * scanGlobalRect.height).rounded())

                // Skip browser address bar / top macOS chrome when targeting in-page video controls
                if preferUpperVideoRegion && localY < 56 { continue }

                for q in normalizedQueries {
                    var score = 0
                    if norm == q {
                        score = 120
                    } else if Self.containsWholeWord(norm, word: q), norm.count <= q.count + 10 {
                        score = 95
                    } else if norm.hasPrefix(q), norm.count <= q.count + 8 {
                        score = 80
                    } else if q.count >= 4, norm.contains(q), norm.count <= q.count + 18 {
                        score = 60
                    }
                    guard score > 0 else { continue }

                    if preferUpperVideoRegion {
                        let relY = localY / max(1, scanGlobalRect.height)
                        // Video player sits in top ~82% of browser window; description/comments sit below
                        if relY > 0.84 { continue }
                        if relY >= 0.20 && relY <= 0.80 {
                            score += 18
                        }
                        // Compact button-like text ("Skip", "Reklamı Atla") gets a bonus over wide subtitles
                        if w <= 220 && h <= 64 {
                            score += 12
                        }
                    }

                    if score > bestScore {
                        bestScore = score
                        // Pad the clickable rect slightly around the OCR word so it covers the pill button center cleanly
                        bestNode = UIElementNode(
                            id: -2,
                            role: "OCRButton",
                            label: String(raw.prefix(48)),
                            value: nil,
                            x: x,
                            y: y,
                            width: w,
                            height: h,
                            isSecure: false
                        )
                    }
                }
            }
        }
        return bestNode
    }

    /// Strips icon/punctuation artifacts next to button text (e.g. "Skip >|" -> "skip", "Skip »" -> "skip").
    public static func normalizeOCRToken(_ text: String) -> String {
        let lower = text.lowercased(with: Locale(identifier: "tr_TR"))
        let cleaned = lower
            .replacingOccurrences(of: #"[>|›»▶▸▷•·×✕✖\[\]()]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned
    }

    private static func containsWholeWord(_ haystack: String, word: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: word)
        return haystack.range(of: "(?:^|\\s)\(escaped)(?:$|\\s)", options: .regularExpression) != nil
    }

    /// Rejects garbled OCR / obfuscated base64-like strings (e.g. "K81tt¥iVOSveVPSsabn...")
    public static func isLikelyGarbageOCR(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return true }
        let chars = Array(trimmed)
        if chars.count >= 16 {
            var caseSwitches = 0
            var weirdSymbols = 0
            for i in 1..<chars.count {
                let prev = chars[i - 1]
                let cur = chars[i]
                if (prev.isLowercase && cur.isUppercase) || (prev.isNumber && cur.isLetter) || (prev.isLetter && cur.isNumber) {
                    caseSwitches += 1
                }
                if "¥§¤¦¬±µ¶¿¡~`^".contains(cur) {
                    weirdSymbols += 1
                }
            }
            if weirdSymbols >= 1 && caseSwitches >= 3 { return true }
            if Double(caseSwitches) / Double(chars.count) > 0.22 { return true }
        }
        return false
    }
}
