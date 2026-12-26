import Foundation
import AppKit
import CoreGraphics
import HercaiCore

public enum ActionExecutionError: LocalizedError, Sendable {
    case accessibilityPermissionMissing
    case elementNotFound(Int)
    case targetNotFound(String)
    case appNotFound(String)
    case shellFailed(Int32, String)

    public var errorDescription: String? {
        switch self {
        case .accessibilityPermissionMissing:
            return "Erişilebilirlik (Accessibility) izni olmadan fare/klavye kontrolü yapılamaz."
        case .elementNotFound(let id):
            return "Hedef UI öğesi bulunamadı (#\(id))."
        case .targetNotFound(let reason):
            return reason
        case .appNotFound(let name):
            return "Uygulama bulunamadı: \(name)"
        case .shellFailed(let code, let stderr):
            return "Komut hata kodu \(code) ile bitti: \(stderr)"
        }
    }
}

@MainActor
public final class ActionExecutor {
    public var onCursorMove: ((CGPoint, String?) -> Void)?
    public var onCursorTrace: ((CGPoint, String?) -> Void)?
    public var onCursorGlide: ((CGPoint, String?) async -> Void)?
    public var onCursorClick: ((CGPoint) -> Void)?
    public var onHighlight: ((CGRect, String) -> Void)?
    public var onAnnotate: ((CGRect, String) -> Void)?
    public var onShortcutTriggered: (([String]) -> Void)?
    public var onTextTyped: ((String) -> Void)?
    /// Notifies the overlay when synthetic HID clicks/drags are active so the Dynamic Island
    /// becomes 100% click-through and never intercepts clicks on browser address bars underneath.
    public var onPointerAutomationActive: ((Bool, CGPoint?) -> Void)?
    /// True while Hercai itself is moving/clicking the HID pointer so Instant Mouse Takeover never false-triggers.
    public private(set) var isSynthesizingMouse: Bool = false
    public private(set) var lastSyntheticMouseAt: Date = .distantPast
    /// Preserves the user's physical mouse location when performing AI clicks so the AI cursor feels independent.
    public var preserveUserMousePosition: Bool = true
    private let browserDOM = BrowserDOMReader()
    private let systemTools = MacSystemTools()
    private let macBridge = MacAutomationBridge()
    private let mcpClient = MCPBridgeClient()
    private let axReader = AccessibilityTreeReader()
    public var mcpServersProvider: (() -> [MCPServerConfig])?
    /// Targeted on-device Apple Vision OCR fallback injected from HercaiApp so ActionExecutor can
    /// visually locate & click buttons (like YouTube's "Skip >|") even when JS-from-AppleEvents is off.
    public var ocrFindElement: ((_ queries: [String], _ windowFrame: CGRect?, _ displayFrame: CGRect?, _ preferUpperVideoRegion: Bool) async -> UIElementNode?)?

    public init() {}

    /// Pastes Unicode-safe text (including Turkish characters `çğıöşüİ`) into the currently focused
    /// input field in any macOS app while cleanly preserving and restoring the user's clipboard.
    public func pasteTextPreservingClipboard(_ text: String) async {
        guard !text.isEmpty else { return }
        let pb = NSPasteboard.general
        let savedString = pb.string(forType: .string)
        pb.clearContents()
        pb.setString(text, forType: .string)
        try? await Task.sleep(for: .milliseconds(30))
        sendShortcut(["cmd", "v"])
        try? await Task.sleep(for: .milliseconds(140))
        if let savedString {
            pb.clearContents()
            pb.setString(savedString, forType: .string)
        }
    }

    public func execute(_ action: AgentAction, in context: ScreenContext) async throws -> String {
        switch action {
        case .clickElement(let id, let label):
            guard AXIsProcessTrusted() else { throw ActionExecutionError.accessibilityPermissionMissing }
            if let label, Self.isSkipAdQuery(label) {
                return try await skipActiveAd(in: context)
            }
            var resolvedNode = resolveElement(id: id, label: label, in: context.elements)
            if resolvedNode == nil, let label,
               !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !Self.looksLikeCSSSelector(label) {
                resolvedNode = await axReader.findDeepElementAsync(
                    matchingQueries: [label],
                    bundleIdentifier: context.bundleIdentifier
                )
            }
            if resolvedNode == nil, let label,
               !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !Self.looksLikeCSSSelector(label) {
                resolvedNode = await ocrFindElement?([label], context.windowFrame, context.displayFrame, false)
            }
            guard let initialNode = resolvedNode else {
                throw ActionExecutionError.elementNotFound(id)
            }
            // Activate target app first (and wait for Stage Manager's slide-in animation if it wasn't frontmost!)
            let windowShifted = await ensureTargetAppUnobstructed(
                bundleID: context.bundleIdentifier,
                targetPoint: initialNode.center
            )
            // Re-resolve live coordinates AFTER Stage Manager finishes positioning the window
            var finalNode = initialNode
            if windowShifted {
                let freshContext = axReader.readFrontmostContext()
                if freshContext.bundleIdentifier == context.bundleIdentifier,
                   let freshNode = resolveElement(id: initialNode.id, label: initialNode.label, in: freshContext.elements) {
                    finalNode = freshNode
                }
            }
            // If a browser element is clipped at the top (e.g., stuck under YouTube's sticky header after scrolling)
            // or cut off at the bottom of the viewport, smoothly nudge it into the unobstructed center BEFORE clicking!
            let isBrowser = context.bundleIdentifier.map { BrowserDOMReader.supportedBrowsers[$0] != nil } ?? false
            var clickPoint = finalNode.center
            var highlightRect = finalNode.rect
            let safety = Self.safeClickablePoint(
                for: finalNode.rect,
                webAreaFrame: context.webAreaFrame,
                windowFrame: context.windowFrame,
                isBrowser: isBrowser
            )
            if abs(safety.neededScrollPixels) >= 24 {
                // Positive neededScrollPixels = scroll UP (reveal top-cut element); negative = scroll DOWN (reveal bottom-cut element)
                let scrolledPx = await performMeasuredPixelScroll(
                    pixelDeltaY: safety.neededScrollPixels,
                    in: context
                )
                if abs(scrolledPx) >= 12 {
                    try? await Task.sleep(for: .milliseconds(160))
                    // Re-resolve live element rect after scrolling; fallback to shifting by exact scrolled pixels
                    let refreshed = axReader.readFrontmostContext()
                    if refreshed.bundleIdentifier == context.bundleIdentifier,
                       let updated = resolveElement(id: finalNode.id, label: finalNode.label, in: refreshed.elements) {
                        finalNode = updated
                        let recheck = Self.safeClickablePoint(
                            for: updated.rect,
                            webAreaFrame: refreshed.webAreaFrame ?? context.webAreaFrame,
                            windowFrame: refreshed.windowFrame ?? context.windowFrame,
                            isBrowser: isBrowser
                        )
                        clickPoint = recheck.point
                        highlightRect = updated.rect
                    } else {
                        // Scroll UP (+scrolledPx) moves page content DOWN (+scrolledPx in CG screen Y)
                        clickPoint = CGPoint(x: finalNode.center.x, y: finalNode.center.y + scrolledPx)
                        highlightRect = finalNode.rect.offsetBy(dx: 0, dy: scrolledPx)
                    }
                } else {
                    clickPoint = safety.point
                }
            } else {
                clickPoint = safety.point
            }

            onHighlight?(highlightRect, finalNode.label)
            try await moveAndClick(at: clickPoint, clickCount: 1, label: finalNode.label)
            return "Tıklandı: \(finalNode.label) (#\(finalNode.id))"

        case .clickPoint(let x, let y):
            guard AXIsProcessTrusted() else { throw ActionExecutionError.accessibilityPermissionMissing }
            let point = denormalize(x: x, y: y, screenSize: context.screenSize, displayFrame: context.displayFrame)
            _ = await ensureTargetAppUnobstructed(bundleID: context.bundleIdentifier, targetPoint: point)
            try await moveAndClick(at: point, clickCount: 1, label: "Tıklıyor")
            return "Tıklandı: (\(Int(point.x)), \(Int(point.y)))"

        case .doubleClickPoint(let x, let y):
            guard AXIsProcessTrusted() else { throw ActionExecutionError.accessibilityPermissionMissing }
            let point = denormalize(x: x, y: y, screenSize: context.screenSize, displayFrame: context.displayFrame)
            _ = await ensureTargetAppUnobstructed(bundleID: context.bundleIdentifier, targetPoint: point)
            try await moveAndClick(at: point, clickCount: 2, label: "Çift tıklıyor")
            return "Çift tıklandı: (\(Int(point.x)), \(Int(point.y)))"

        case .hoverPoint(let x, let y):
            guard AXIsProcessTrusted() else { throw ActionExecutionError.accessibilityPermissionMissing }
            let point = denormalize(x: x, y: y, screenSize: context.screenSize, displayFrame: context.displayFrame)
            _ = await ensureTargetAppUnobstructed(bundleID: context.bundleIdentifier, targetPoint: point)
            try await performHoverSweep(at: point, label: "Üzerine geliyor...")
            return "Üzerine gelindi (hover): (\(Int(point.x)), \(Int(point.y)))"

        case .drag(let fx, let fy, let tx, let ty):
            guard AXIsProcessTrusted() else { throw ActionExecutionError.accessibilityPermissionMissing }
            let start = denormalize(x: fx, y: fy, screenSize: context.screenSize, displayFrame: context.displayFrame)
            let end = denormalize(x: tx, y: ty, screenSize: context.screenSize, displayFrame: context.displayFrame)
            _ = await ensureTargetAppUnobstructed(bundleID: context.bundleIdentifier, targetPoint: start)
            try await performContinuousDrawPath(points: [start, end], closePath: false, label: "Sürüklüyor")
            return "Sürüklendi: (\(Int(start.x)), \(Int(start.y))) → (\(Int(end.x)), \(Int(end.y)))"

        case .drawPath(let rawPoints, let closePath):
            guard AXIsProcessTrusted() else { throw ActionExecutionError.accessibilityPermissionMissing }
            let screenPoints: [CGPoint] = rawPoints.compactMap { pair in
                guard pair.count >= 2 else { return nil }
                return denormalize(x: pair[0], y: pair[1], screenSize: context.screenSize, displayFrame: context.displayFrame)
            }
            guard screenPoints.count >= 2 else {
                throw ActionExecutionError.targetNotFound("Çizim yolu için en az 2 nokta gerekli.")
            }
            _ = await ensureTargetAppUnobstructed(bundleID: context.bundleIdentifier, targetPoint: screenPoints[0])
            let smoothed = DrawingGeometry.smoothPolyline(screenPoints, closePath: closePath, samplesPerSegment: 4)
            try await performContinuousDrawPath(
                points: smoothed,
                closePath: closePath,
                label: "Çiziyor...",
                reselectExcalidrawPencil: Self.isExcalidrawSurface(context)
            )
            return "Çizildi (\(screenPoints.count) nokta)"

        case .drawStrokes(let rawStrokes, let closePaths):
            guard AXIsProcessTrusted() else { throw ActionExecutionError.accessibilityPermissionMissing }
            var built: [DrawingGeometry.Stroke] = []
            for (idx, rawPts) in rawStrokes.enumerated() {
                let pts: [CGPoint] = rawPts.compactMap { pair in
                    guard pair.count >= 2 else { return nil }
                    return denormalize(x: pair[0], y: pair[1], screenSize: context.screenSize, displayFrame: context.displayFrame)
                }
                guard pts.count >= 2 else { continue }
                let shouldClose = idx < closePaths.count ? closePaths[idx] : false
                let smoothed = DrawingGeometry.smoothPolyline(pts, closePath: shouldClose, samplesPerSegment: 4)
                built.append(DrawingGeometry.Stroke(points: smoothed, closePath: shouldClose))
            }
            guard !built.isEmpty, let firstPt = built.first?.points.first else {
                throw ActionExecutionError.targetNotFound("Geçerli çizim darbesi bulunamadı.")
            }
            _ = await ensureTargetAppUnobstructed(bundleID: context.bundleIdentifier, targetPoint: firstPt)
            try await performMultiStrokeSketch(
                strokes: built,
                label: "Çiziyor...",
                reselectExcalidrawPencil: Self.isExcalidrawSurface(context)
            )
            return "Çizildi (\(built.count) fırça darbesi)"

        case .drawShape(let shape, let cx, let cy, let rx, let ry, let startDeg, let endDeg):
            guard AXIsProcessTrusted() else { throw ActionExecutionError.accessibilityPermissionMissing }
            let center = denormalize(x: cx, y: cy, screenSize: context.screenSize, displayFrame: context.displayFrame)
            let size = context.displayFrame?.size ?? context.screenSize
            // Use uniform min-dimension pixel scaling for true circles/stars/hearts so they NEVER stretch into ovals!
            let uniformScale = min(size.width, size.height) / 1000.0
            let isUniform = ["circle", "star", "heart"].contains(shape.lowercased())
            let pxRX = isUniform ? max(6, rx * uniformScale) : max(6, (rx / 1000.0) * size.width)
            let pxRY = isUniform ? max(6, ry * uniformScale) : max(6, (ry / 1000.0) * size.height)
            let stroke = DrawingGeometry.shapeStroke(
                shape: shape,
                cx: center.x,
                cy: center.y,
                rx: pxRX,
                ry: pxRY,
                startDeg: CGFloat(startDeg),
                endDeg: CGFloat(endDeg)
            )
            _ = await ensureTargetAppUnobstructed(bundleID: context.bundleIdentifier, targetPoint: stroke.points.first ?? center)
            try await performContinuousDrawPath(
                points: stroke.points,
                closePath: stroke.closePath,
                label: "Çiziyor...",
                reselectExcalidrawPencil: Self.isExcalidrawSurface(context)
            )
            return "Şekil çizildi: \(shape)"

        case .drawSVG(let svg, let width, let height):
            return try await executeDrawSVG(
                svg: svg,
                width: width,
                height: height,
                in: context,
                userPrompt: nil
            )

        case .seekVideo(let seconds):
            return try await performInTabVideoSeek(seconds: seconds, context: context)

        case .typeText(let text):
            guard AXIsProcessTrusted() else { throw ActionExecutionError.accessibilityPermissionMissing }
            _ = await ensureTargetAppActive(bundleID: context.bundleIdentifier)
            onTextTyped?(text)
            await pasteTextPreservingClipboard(text)
            return "Yazıldı: \(text)"

        case .pressShortcut(let keys):
            guard AXIsProcessTrusted() else { throw ActionExecutionError.accessibilityPermissionMissing }
            _ = await ensureTargetAppActive(bundleID: context.bundleIdentifier)
            onShortcutTriggered?(keys)
            sendShortcut(keys)
            return "Kısayol gönderildi: \(keys.joined(separator: "+"))"

        case .scroll(let dx, let dy):
            guard AXIsProcessTrusted() else { throw ActionExecutionError.accessibilityPermissionMissing }
            return try await performWindowScroll(dx: dx, dy: dy, in: context)

        case .openApp(let name):
            try await openApplication(named: name)
            return "Açıldı: \(name)"

        case .openURL(let urlString, let app):
            try await openWebURL(urlString, inApp: app)
            return app.map { "\($0) ile açıldı: \(urlString)" } ?? "Açıldı: \(urlString)"

        case .domClick(let query):
            if Self.isSkipAdQuery(query) {
                return try await skipActiveAd(in: context)
            }
            if let domRes = await browserDOM.executeDOMClickWithPoint(query: query, bundleIdentifier: context.bundleIdentifier) {
                if let pt = domRes.screenPoint {
                    if let onCursorGlide {
                        await onCursorGlide(pt, domRes.label)
                    } else {
                        onCursorMove?(pt, domRes.label)
                    }
                    onCursorClick?(pt)
                }
                return "Tıklandı: \(domRes.label)"
            }
            // Smart multi-layer fallback:
            // If query is a raw CSS selector (e.g. "a.button", "a#video-title") and browser JS is disabled,
            // NEVER freeze scanning AX/OCR for the literal string "a.button"!
            guard AXIsProcessTrusted() else { throw ActionExecutionError.accessibilityPermissionMissing }
            var foundNode: UIElementNode? = nil
            if Self.looksLikeCSSSelector(query) {
                // Recover gracefully if it's clearly targeting a YouTube video card/link
                if let url = context.browserURL?.lowercased(), url.contains("youtube.com"),
                   Self.looksLikeVideoLinkSelector(query) {
                    foundNode = Self.firstLikelyYouTubeVideoElement(in: context.elements)
                }
                if foundNode == nil {
                    throw ActionExecutionError.targetNotFound(
                        "CSS seçicisi ('\(query)') tarayıcıda çalışmadı. Visible UI Elements listesindeki gerçek id ile clickElement kullan."
                    )
                }
            } else {
                foundNode = resolveElement(id: -1, label: query, in: context.elements)
                if foundNode == nil {
                    foundNode = await axReader.findDeepElementAsync(
                        matchingQueries: [query],
                        bundleIdentifier: context.bundleIdentifier
                    )
                }
                if foundNode == nil {
                    foundNode = await ocrFindElement?([query], context.windowFrame, context.displayFrame, false)
                }
            }
            if let initialNode = foundNode {
                let shifted = await ensureTargetAppUnobstructed(bundleID: context.bundleIdentifier, targetPoint: initialNode.center)
                var finalNode = initialNode
                if shifted && initialNode.role != "OCRButton" {
                    let fresh = axReader.readFrontmostContext()
                    if fresh.bundleIdentifier == context.bundleIdentifier,
                       let updated = resolveElement(id: -1, label: initialNode.label, in: fresh.elements) {
                        finalNode = updated
                    } else if fresh.bundleIdentifier == context.bundleIdentifier {
                        if let deepUpdated = await axReader.findDeepElementAsync(
                            matchingQueries: [initialNode.label],
                            bundleIdentifier: context.bundleIdentifier
                        ) {
                            finalNode = deepUpdated
                        }
                    }
                }
                onHighlight?(finalNode.rect, finalNode.label)
                try await moveAndClick(at: finalNode.center, clickCount: 1, label: finalNode.label)
                return "Tıklandı: \(finalNode.label)"
            }
            throw ActionExecutionError.targetNotFound("'\(query)' öğesi ekranda bulunamadı.")

        case .domType(let query, let text, let submit):
            onTextTyped?(text)
            if let typedLabel = await browserDOM.executeDOMType(
                query: query,
                text: text,
                submit: submit,
                bundleIdentifier: context.bundleIdentifier
            ) {
                return submit ? "DOM yazıldı & gönderildi (\(typedLabel)): \(text)" : "DOM yazıldı (\(typedLabel)): \(text)"
            }
            // Smart Chrome/Safari/Electron fallback:
            // 1) Bring browser to front and wait for Stage Manager / Chrome focus to settle
            // 2) Focus the address/search bar via ⌘L OR locate & click the real input element (AX / Deep AX / OCR)
            // 3) Replace existing query (⌘A) and paste via clipboard-preserving ⌘V (100% Chrome + Turkish Unicode safe!)
            guard AXIsProcessTrusted() else { throw ActionExecutionError.accessibilityPermissionMissing }
            let isBrowser = context.bundleIdentifier.map { BrowserDOMReader.supportedBrowsers[$0] != nil } ?? false
            let anchorPt = context.windowFrame.map { CGPoint(x: $0.midX, y: $0.minY + 120) }
                ?? CGPoint(x: context.screenSize.width * 0.5, y: 120)
            let shifted = await ensureTargetAppUnobstructed(bundleID: context.bundleIdentifier, targetPoint: anchorPt)

            // Fast & 100%-reliable path for Chrome/Safari address bar / omnibox or New Tab search
            if isBrowser && Self.isAddressBarQuery(query, url: context.browserURL) {
                sendShortcut(["cmd", "l"])
                try await Task.sleep(for: .milliseconds(95))
                await pasteTextPreservingClipboard(text)
                if submit {
                    try await Task.sleep(for: .milliseconds(60))
                    sendShortcut(["return"])
                }
                return submit ? "Adres çubuğuna yazıldı & arandı: \(text)" : "Adres çubuğuna yazıldı: \(text)"
            }

            // Re-read fresh elements if app just activated (also unlocks Chrome AXEnhancedUserInterface!)
            let activeElements: [UIElementNode]
            if shifted || context.elements.isEmpty {
                let fresh = axReader.readFrontmostContext()
                activeElements = (fresh.bundleIdentifier == context.bundleIdentifier && !fresh.elements.isEmpty)
                    ? fresh.elements
                    : context.elements
            } else {
                activeElements = context.elements
            }

            var targetNode = Self.resolveInputElement(query: query, in: activeElements)
            if targetNode == nil {
                let searchQueries = Self.looksLikeCSSSelector(query)
                    ? ["search", "ara", "arama", "google", "address and search bar", "adres ve arama çubuğu"]
                    : [query, "search", "ara", "arama"]
                targetNode = await axReader.findDeepElementAsync(
                    matchingQueries: searchQueries,
                    preferredRoles: ["AXTextField", "AXComboBox", "AXSearchField", "AXTextArea"],
                    bundleIdentifier: context.bundleIdentifier,
                    maxDepth: 24
                )
            }
            if targetNode == nil && !Self.looksLikeCSSSelector(query) {
                targetNode = await ocrFindElement?([query, "Search", "Ara"], context.windowFrame, context.displayFrame, false)
            }

            if let node = targetNode {
                onHighlight?(node.rect, node.label)
                try await moveAndClick(at: node.center, clickCount: 1, label: node.label)
                try await Task.sleep(for: .milliseconds(105))
                // Clear any existing query inside the focused field before pasting the new text
                sendShortcut(["cmd", "a"])
                try await Task.sleep(for: .milliseconds(35))
                await pasteTextPreservingClipboard(text)
                if submit {
                    try await Task.sleep(for: .milliseconds(65))
                    sendShortcut(["return"])
                }
                return submit ? "Yazıldı & gönderildi (\(node.label)): \(text)" : "Yazıldı (\(node.label)): \(text)"
            }

            // Final browser rescue: YouTube `/` shortcut or Chrome/Safari omnibox `⌘L` when query is search-related
            if isBrowser && Self.isSearchQueryIntent(query) {
                if let url = context.browserURL?.lowercased(), url.contains("youtube.com") {
                    sendShortcut(["/"])
                    try await Task.sleep(for: .milliseconds(105))
                    sendShortcut(["cmd", "a"])
                    try await Task.sleep(for: .milliseconds(35))
                    await pasteTextPreservingClipboard(text)
                    if submit {
                        try await Task.sleep(for: .milliseconds(65))
                        sendShortcut(["return"])
                    }
                    return submit ? "YouTube aramada yazıldı & arandı: \(text)" : "YouTube aramada yazıldı: \(text)"
                } else {
                    sendShortcut(["cmd", "l"])
                    try await Task.sleep(for: .milliseconds(95))
                    await pasteTextPreservingClipboard(text)
                    if submit {
                        try await Task.sleep(for: .milliseconds(65))
                        sendShortcut(["return"])
                    }
                    return submit ? "Tarayıcıda arandı: \(text)" : "Tarayıcıya yazıldı: \(text)"
                }
            }

            throw ActionExecutionError.targetNotFound("'\(query)' yazı alanı ekranda bulunamadı.")

        case .systemControl(let command, let value):
            return try await systemTools.executeSystemControl(command: command, value: value)

        case .createNote(let title, let body):
            return try await systemTools.createNote(title: title, body: body)

        case .createReminder(let title, let due):
            return try await systemTools.createReminder(title: title, due: due)

        case .runShortcut(let name, let input):
            return try await macBridge.runShortcut(name: name, input: input)

        case .draftMail(let to, let subject, let body):
            return await macBridge.draftMail(to: to, subject: subject, body: body)

        case .createCalendarEvent(let title, let startText, let durationMinutes):
            return await macBridge.createCalendarEvent(title: title, startText: startText, durationMinutes: durationMinutes)

        case .findFiles(let query, let revealFirst):
            return await macBridge.findFiles(query: query, revealFirst: revealFirst)

        case .callMCPTool(let serverName, let tool, let argumentsJSON):
            let servers = mcpServersProvider?() ?? []
            guard let server = servers.first(where: {
                $0.isEnabled && $0.name.caseInsensitiveCompare(serverName) == .orderedSame
            }) else {
                return "MCP sunucusu bulunamadı veya kapalı: \(serverName)"
            }
            return try await mcpClient.callTool(server: server, toolName: tool, argumentsJSON: argumentsJSON)

        case .wait(let milliseconds):
            let clamped = max(100, min(5000, milliseconds))
            try await Task.sleep(for: .milliseconds(clamped))
            return "\(clamped) ms beklendi"

        case .requestScreenshot(let reason):
            return "Ekran görüntüsü isteniyor: \(reason.isEmpty ? "görsel doğrulama" : reason)"

        case .highlightElement(let id, let note):
            if let node = resolveElement(id: id, label: note.isEmpty ? nil : note, in: context.elements) {
                let caption = note.isEmpty ? node.label : note
                if let onCursorGlide {
                    await onCursorGlide(node.center, "Gösteriliyor")
                } else {
                    onCursorMove?(node.center, "Gösteriliyor")
                }
                if let onAnnotate {
                    onAnnotate(node.rect, caption)
                } else {
                    onHighlight?(node.rect, caption)
                }
                return "Gösterildi: \(caption)"
            }
            throw ActionExecutionError.elementNotFound(id)

        case .speak(let text):
            return text

        case .runShell(let command):
            return try await runShellCommand(command)

        case .done(let summary):
            return summary
        }
    }

    /// Maps LLM scroll deltas into measured, overshoot-free viewport steps (~35-55% of viewport height)
    /// so scrolling past YouTube ads/banners NEVER jumps past the first organic video and strands it above the top edge.
    public static func normalizedScrollLines(rawDelta: Double) -> Int {
        guard abs(rawDelta) > 0.01 else { return 0 }
        let sign = rawDelta < 0 ? -1 : 1
        let magnitude = abs(rawDelta)
        let measured: Int
        if magnitude <= 3.0 {
            measured = 4      // gentle fine-adjust (~180-220px)
        } else if magnitude <= 7.0 {
            measured = 6      // standard controlled page advance (~300-360px)
        } else {
            measured = min(12, Int(magnitude.rounded())) // larger explicit jump, capped to prevent full-page overshoot
        }
        return sign * measured
    }

    /// Computes a safe unobstructed click point for an element inside a browser/window viewport.
    /// If the element is partially clipped above the sticky header (e.g., YouTube top bar after scrolling)
    /// or below the bottom edge, returns the exact pixel scroll needed (`> 0` scroll UP, `< 0` scroll DOWN)
    /// to bring it cleanly into view before clicking.
    public static func safeClickablePoint(
        for elementRect: CGRect,
        webAreaFrame: CGRect?,
        windowFrame: CGRect?,
        isBrowser: Bool
    ) -> (point: CGPoint, neededScrollPixels: Double) {
        let center = CGPoint(x: elementRect.midX, y: elementRect.midY)
        guard isBrowser, let container = webAreaFrame ?? windowFrame, container.height > 200 else {
            return (center, 0)
        }

        // Reserve top sticky header clearance (YouTube/Google/Twitch navbars are ~56-64pt inside AXWebArea)
        let stickyHeaderPad: CGFloat = webAreaFrame != nil ? 68.0 : 148.0
        let safeTop = container.minY + stickyHeaderPad
        let safeBottom = container.maxY - 16.0
        guard safeBottom > safeTop + 60 else { return (center, 0) }

        // Do not scroll if the element itself IS part of the top sticky header (e.g., search bar / logo / tabs)
        let isStickyChrome = elementRect.height <= 56 && elementRect.minY >= container.minY - 6 && elementRect.maxY <= safeTop + 6
        if isStickyChrome {
            return (center, 0)
        }

        // Case 1: Content block is clipped at the TOP edge (stuck behind sticky navbar or scrolled partially off-screen)
        if elementRect.minY < safeTop && elementRect.maxY > container.minY {
            let neededUp = Double(safeTop - elementRect.minY + 72.0)
            let clampedUp = min(max(120.0, neededUp), Double(container.height * 0.55))
            // Fallback visible-slice point in case page is already at scrollY == 0
            let visTop = max(elementRect.minY, safeTop)
            let visBot = min(elementRect.maxY, safeBottom)
            let fallbackY = visBot > visTop + 12 ? (visTop + visBot) * 0.5 : min(safeBottom - 10, max(safeTop + 10, center.y))
            return (CGPoint(x: center.x, y: fallbackY), clampedUp)
        }

        // Case 2: Content block is clipped at the BOTTOM edge
        if elementRect.maxY > safeBottom && elementRect.minY < container.maxY + 120 {
            let neededDown = Double(elementRect.maxY - safeBottom + 72.0)
            let clampedDown = min(max(120.0, neededDown), Double(container.height * 0.55))
            let visTop = max(elementRect.minY, safeTop)
            let visBot = min(elementRect.maxY, safeBottom)
            let fallbackY = visBot > visTop + 12 ? (visTop + visBot) * 0.5 : min(safeBottom - 10, max(safeTop + 10, center.y))
            return (CGPoint(x: center.x, y: fallbackY), -clampedDown)
        }

        return (center, 0)
    }

    /// Executes an exact, overshoot-free pixel scroll inside the active browser/window.
    /// Positive `pixelDeltaY` scrolls UP (revealing content cut off at top); negative scrolls DOWN.
    /// Returns the estimated signed pixels moved in screen-Y direction (`+` = content moved down / scrolled UP).
    private func performMeasuredPixelScroll(pixelDeltaY: Double, in context: ScreenContext) async -> Double {
        let viewportH = Double(context.webAreaFrame?.height ?? context.windowFrame?.height ?? 720)
        let maxSingleJump = max(240.0, viewportH * 0.55)
        let clampedPx = max(-maxSingleJump, min(maxSingleJump, pixelDeltaY))
        guard abs(clampedPx) >= 12 else { return 0 }

        // Browser DOM fast path: positive CSS scrollBy = scroll DOWN, so negate our macOS wheel sign!
        if await browserDOM.scrollActiveTab(pixelDeltaY: -clampedPx, bundleIdentifier: context.bundleIdentifier) {
            return clampedPx
        }

        // Universal macOS exact `.pixel` scroll wheel (eliminates `.line` momentum acceleration overshoot!)
        let scrollCenter: CGPoint = {
            if let wa = context.webAreaFrame, wa.width > 160, wa.height > 160 {
                return CGPoint(x: wa.midX, y: wa.midY)
            }
            if let win = context.windowFrame, win.width > 160, win.height > 160 {
                return CGPoint(x: win.midX, y: win.midY)
            }
            let disp = context.displayFrame ?? CGRect(origin: .zero, size: context.screenSize)
            return CGPoint(x: disp.midX, y: disp.midY)
        }()

        isSynthesizingMouse = true
        lastSyntheticMouseAt = Date()
        onPointerAutomationActive?(true, scrollCenter)
        let savedUserMouse = CGEvent(source: nil)?.location
        defer {
            onPointerAutomationActive?(false, nil)
            isSynthesizingMouse = false
            lastSyntheticMouseAt = Date()
            if preserveUserMousePosition, let savedUserMouse {
                CGWarpMouseCursorPosition(savedUserMouse)
            }
        }

        let source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0.0
        CGWarpMouseCursorPosition(scrollCenter)
        if let moved = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: scrollCenter, mouseButton: .left) {
            moved.setIntegerValueField(.mouseEventButtonNumber, value: 0)
            moved.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(for: .milliseconds(35))

        let ticks = 8
        let perTickPx = Int32((clampedPx / Double(ticks)).rounded())
        guard perTickPx != 0 else { return 0 }
        for _ in 0..<ticks {
            if let event = CGEvent(
                scrollWheelEvent2Source: source,
                units: .pixel,
                wheelCount: 2,
                wheel1: perTickPx,
                wheel2: 0,
                wheel3: 0
            ) {
                event.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(for: .milliseconds(22))
        }
        return Double(perTickPx) * Double(ticks)
    }

    /// Targets the active application window cleanly before posting measured, overshoot-free pixel scroll events
    /// (always keeping ~50% viewport overlap so videos are NEVER skipped or stranded behind top sticky headers).
    private func performWindowScroll(dx: Double, dy: Double, in context: ScreenContext) async throws -> String {
        let scrollCenter: CGPoint = {
            if let wa = context.webAreaFrame, wa.width > 160, wa.height > 160 {
                return CGPoint(x: wa.midX, y: wa.midY)
            }
            if let win = context.windowFrame, win.width > 160, win.height > 160 {
                return CGPoint(x: win.midX, y: win.midY)
            }
            let disp = context.displayFrame ?? CGRect(origin: .zero, size: context.screenSize)
            return CGPoint(x: disp.midX, y: disp.midY)
        }()

        let linesY = Self.normalizedScrollLines(rawDelta: dy)
        let linesX = Self.normalizedScrollLines(rawDelta: dx)
        let effectiveY = (linesY == 0 && linesX == 0) ? -6 : linesY
        let dirLabel = effectiveY < 0 ? "Aşağı kaydırılıyor..." : (effectiveY > 0 ? "Yukarı kaydırılıyor..." : "Kaydırılıyor...")

        _ = await ensureTargetAppUnobstructed(bundleID: context.bundleIdentifier, targetPoint: scrollCenter)
        if let onCursorGlide {
            await onCursorGlide(scrollCenter, dirLabel)
        } else {
            onCursorMove?(scrollCenter, dirLabel)
        }

        // Viewport-proportioned pixel target: 6 lines ≈ 330px, capped at ~52% of visible browser height so nothing is ever skipped!
        let viewportH = Double(context.webAreaFrame?.height ?? context.windowFrame?.height ?? 720)
        let maxStepPx = max(240.0, viewportH * 0.52)
        let desiredWheelPxY = max(-maxStepPx, min(maxStepPx, Double(effectiveY) * 55.0))
        let desiredWheelPxX = Double(linesX) * 45.0

        // Fast path: exact browser DOM scroll when JS-from-AppleEvents is allowed
        if linesX == 0 && effectiveY != 0 {
            if await browserDOM.scrollActiveTab(pixelDeltaY: -desiredWheelPxY, bundleIdentifier: context.bundleIdentifier) {
                try await Task.sleep(for: .milliseconds(160))
                return effectiveY < 0 ? "Aşağı kaydırıldı" : "Yukarı kaydırıldı"
            }
        }

        // Universal macOS path: exact `.pixel` wheel ticks (ZERO macOS `.line` momentum overshoot!)
        isSynthesizingMouse = true
        lastSyntheticMouseAt = Date()
        onPointerAutomationActive?(true, scrollCenter)
        let savedUserMouse = CGEvent(source: nil)?.location
        defer {
            onPointerAutomationActive?(false, nil)
            isSynthesizingMouse = false
            lastSyntheticMouseAt = Date()
            if preserveUserMousePosition, let savedUserMouse {
                CGWarpMouseCursorPosition(savedUserMouse)
            }
        }

        let source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0.0
        CGWarpMouseCursorPosition(scrollCenter)
        let moved = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: scrollCenter, mouseButton: .left)
        moved?.setIntegerValueField(.mouseEventButtonNumber, value: 0)
        moved?.post(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(40))

        let ticks = 8
        let perTickY: Int32 = effectiveY == 0 ? 0 : Int32((desiredWheelPxY / Double(ticks)).rounded())
        let perTickX: Int32 = linesX == 0 ? 0 : Int32((desiredWheelPxX / Double(ticks)).rounded())

        for _ in 0..<ticks {
            if let event = CGEvent(
                scrollWheelEvent2Source: source,
                units: .pixel,
                wheelCount: 2,
                wheel1: perTickY,
                wheel2: perTickX,
                wheel3: 0
            ) {
                event.post(tap: .cghidEventTap)
            }
            try await Task.sleep(for: .milliseconds(24))
        }
        try await Task.sleep(for: .milliseconds(150))
        return effectiveY < 0 ? "Aşağı kaydırıldı" : (effectiveY > 0 ? "Yukarı kaydırıldı" : "Kaydırıldı")
    }

    public func denormalize(x: Double, y: Double, screenSize: CGSize, displayFrame: CGRect? = nil) -> CGPoint {
        let clampedX = max(0, min(1000, x))
        let clampedY = max(0, min(1000, y))
        let origin = displayFrame?.origin ?? .zero
        let size = displayFrame?.size ?? screenSize
        return CGPoint(
            x: origin.x + (clampedX / 1000.0) * size.width,
            y: origin.y + (clampedY / 1000.0) * size.height
        )
    }

    private func moveAndClick(at target: CGPoint, clickCount: Int, label: String?) async throws {
        // 1. Realistic curved 60fps glide of independent Freefall-style AI cursor to target (across all monitors!)
        if let onCursorGlide {
            await onCursorGlide(target, label)
        } else {
            onCursorMove?(target, label)
            try await Task.sleep(for: .milliseconds(160))
        }
        onCursorClick?(target)

        // 2. Capture user's current physical mouse position so we can restore it cleanly after the click finishes
        isSynthesizingMouse = true
        onPointerAutomationActive?(true, target)
        defer {
            onPointerAutomationActive?(false, nil)
            isSynthesizingMouse = false
            lastSyntheticMouseAt = Date()
        }
        // Let WindowServer commit `ignoresMouseEvents = true` on the Dynamic Island before clicking near the top edge
        if target.y < 180 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let savedUserMouse = CGEvent(source: nil)?.location
        let source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0.0

        // 3. Move real HID pointer + post `.mouseMoved` and wait 40ms so Chrome/Safari & Stage Manager
        // update their hover hit-test to `target` BEFORE `leftMouseDown` fires (prevents empty-space misclicks!).
        CGWarpMouseCursorPosition(target)
        let moved = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: target, mouseButton: .left)
        moved?.setIntegerValueField(.mouseEventButtonNumber, value: 0)
        moved?.post(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(40))

        for i in 1...clickCount {
            let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: target, mouseButton: .left)
            down?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            down?.setIntegerValueField(.mouseEventButtonNumber, value: 0)
            down?.setDoubleValueField(.mouseEventPressure, value: 1.0)
            down?.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(40))

            let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: target, mouseButton: .left)
            up?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            up?.setIntegerValueField(.mouseEventButtonNumber, value: 0)
            up?.post(tap: .cghidEventTap)
            if i < clickCount {
                try await Task.sleep(for: .milliseconds(55))
            }
        }

        // 4. Wait 65ms so Safari/WebKit finishes processing mouseUp at `target`, then restore physical mouse
        try await Task.sleep(for: .milliseconds(65))
        if preserveUserMousePosition, let savedUserMouse {
            CGWarpMouseCursorPosition(savedUserMouse)
        }
    }

    /// Performs a realistic animated mouse drag from `start` to `end` (sliders, YouTube progress bar, windows).
    private func performSmoothDrag(from start: CGPoint, to end: CGPoint, label: String) async throws {
        try await performContinuousDrawPath(points: [start, end], closePath: false, label: label)
    }

    /// Subdivides a multi-point polyline into smooth dense pixel steps for continuous held-button drawing.
    public static func interpolateDrawingPoints(
        _ points: [CGPoint],
        closePath: Bool,
        maxSegmentLength: CGFloat = 7.0
    ) -> [CGPoint] {
        guard points.count >= 2 else { return points }
        var waypoints = points
        if closePath, let first = points.first, let last = points.last,
           hypot(first.x - last.x, first.y - last.y) > 2.0 {
            waypoints.append(first)
        }
        var dense: [CGPoint] = [waypoints[0]]
        for i in 1..<waypoints.count {
            let a = waypoints[i - 1]
            let b = waypoints[i]
            let dist = hypot(b.x - a.x, b.y - a.y)
            guard dist > 0.5 else { continue }
            let steps = max(3, min(70, Int(ceil(dist / max(2.0, maxSegmentLength)))))
            for s in 1...steps {
                let t = CGFloat(s) / CGFloat(steps)
                dense.append(CGPoint(
                    x: a.x + (b.x - a.x) * t,
                    y: a.y + (b.y - a.y) * t
                ))
            }
        }
        return dense
    }

    /// Executes `drawSVG` with real canvas focus clicking and pointer positioning so Excalidraw
    /// always receives `Cmd+V` inside the viewport even when the prompt was typed in Hercai's Ask Bar.
    public func executeDrawSVG(
        svg: String,
        width: Double?,
        height: Double?,
        in context: ScreenContext,
        userPrompt: String? = nil
    ) async throws -> String {
        guard AXIsProcessTrusted() else { throw ActionExecutionError.accessibilityPermissionMissing }
        let canvasBounds: CGRect = {
            if let win = context.windowFrame, win.width > 180, win.height > 160 {
                return win.insetBy(dx: min(60, win.width * 0.08), dy: min(85, win.height * 0.12))
            }
            let disp = context.displayFrame ?? CGRect(origin: .zero, size: context.screenSize)
            return disp.insetBy(dx: disp.width * 0.14, dy: disp.height * 0.16)
        }()
        let canvasCenter = CGPoint(x: canvasBounds.midX, y: canvasBounds.midY)

        let switched = await ensureTargetAppUnobstructed(bundleID: context.bundleIdentifier, targetPoint: canvasCenter)
        if switched {
            try await Task.sleep(for: .milliseconds(160))
        }

        let isExcalidraw = Self.isExcalidrawSurface(context, userPrompt: userPrompt)
        let pb = NSPasteboard.general
        let savedString = pb.string(forType: .string)
        let savedUserMouse = CGEvent(source: nil)?.location

        isSynthesizingMouse = true
        lastSyntheticMouseAt = Date()
        onPointerAutomationActive?(true, canvasCenter)
        defer {
            onPointerAutomationActive?(false, nil)
            isSynthesizingMouse = false
            lastSyntheticMouseAt = Date()
            if preserveUserMousePosition, let savedUserMouse {
                CGWarpMouseCursorPosition(savedUserMouse)
            }
            if let savedString {
                pb.clearContents()
                pb.setString(savedString, forType: .string)
            }
        }

        let eventSource = CGEventSource(stateID: .hidSystemState)
        eventSource?.localEventsSuppressionInterval = 0.0

        func warpAndHover(_ pt: CGPoint) async throws {
            CGWarpMouseCursorPosition(pt)
            let moved = CGEvent(mouseEventSource: eventSource, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left)
            moved?.setIntegerValueField(.mouseEventButtonNumber, value: 0)
            moved?.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(45))
        }

        func clickCanvasToFocus(_ pt: CGPoint) async throws {
            try await warpAndHover(pt)
            let down = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left)
            down?.setIntegerValueField(.mouseEventClickState, value: 1)
            down?.setIntegerValueField(.mouseEventButtonNumber, value: 0)
            down?.setDoubleValueField(.mouseEventPressure, value: 1.0)
            down?.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(38))
            let up = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)
            up?.setIntegerValueField(.mouseEventClickState, value: 1)
            up?.setIntegerValueField(.mouseEventButtonNumber, value: 0)
            up?.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(75))
        }

        // Real physical click inside the canvas guarantees browser/Excalidraw keyboard focus
        // even when the command was typed into Hercai's Ask Bar or Tray Popover!
        try await clickCanvasToFocus(canvasCenter)
        sendShortcut(["escape"])
        try await Task.sleep(for: .milliseconds(85))

        if isExcalidraw {
            guard let converted = SVGToExcalidrawConverter.convert(
                svg: svg,
                targetWidth: width,
                targetHeight: height
            ) else {
                throw ActionExecutionError.targetNotFound("SVG verisi geçerli vektör öğelerine dönüştürülemedi; geçerli <svg> etiketleri kullan.")
            }
            if let onCursorGlide {
                await onCursorGlide(canvasCenter, "Vektör çiziliyor...")
            } else {
                onCursorMove?(canvasCenter, "Vektör çiziliyor...")
            }
            try await warpAndHover(canvasCenter)
            pb.clearContents()
            pb.setString(converted.clipboardJSON, forType: .string)
            try await Task.sleep(for: .milliseconds(65))
            sendShortcut(["cmd", "v"])
            onCursorClick?(canvasCenter)
            try await Task.sleep(for: .milliseconds(480))
            return "Vektör çizim yerleştirildi (\(converted.elementCount) Excalidraw öğesi)"
        } else {
            // Figma, tldraw, Miro, Keynote, Freeform: place native SVG + plain text SVG on clipboard
            if let onCursorGlide {
                await onCursorGlide(canvasCenter, "Vektör çiziliyor...")
            } else {
                onCursorMove?(canvasCenter, "Vektör çiziliyor...")
            }
            try await warpAndHover(canvasCenter)
            let svgData = Data(svg.utf8)
            pb.clearContents()
            pb.setData(svgData, forType: NSPasteboard.PasteboardType("public.svg"))
            pb.setData(svgData, forType: NSPasteboard.PasteboardType("image/svg+xml"))
            pb.setString(svg, forType: .string)
            try await Task.sleep(for: .milliseconds(65))
            sendShortcut(["cmd", "v"])
            onCursorClick?(canvasCenter)
            try await Task.sleep(for: .milliseconds(480))
            return "SVG vektör çizimi yapıştırıldı"
        }
    }

    /// Detects Excalidraw (web or desktop) via URL/title, user prompt cue, or Excalidraw toolbar AX signature.
    public static func isExcalidrawSurface(_ context: ScreenContext, userPrompt: String? = nil) -> Bool {
        let surface = ((context.browserURL ?? "") + " " + context.windowTitle + " " + context.appName).lowercased()
        if surface.contains("excalidraw") {
            return true
        }
        if let prompt = userPrompt?.lowercased(),
           prompt.contains("excalidraw") || prompt.contains("excalidra") {
            return true
        }
        let labels = context.elements.map { $0.label.lowercased() }.joined(separator: " ")
        if labels.contains("excalidraw")
            || (labels.contains("freedraw") && (labels.contains("library") || labels.contains("rectangle")))
            || (labels.contains("serbest") && labels.contains("kitaplık")) {
            return true
        }
        return false
    }

    /// Executes an entire multi-stroke vector sequence seamlessly without restoring the physical mouse
    /// between individual strokes (zero cursor flicker, rock-solid Excalidraw/Figma/Canvas rendering!).
    private func performMultiStrokeSketch(
        strokes: [DrawingGeometry.Stroke],
        label: String,
        reselectExcalidrawPencil: Bool = false
    ) async throws {
        isSynthesizingMouse = true
        lastSyntheticMouseAt = Date()
        onPointerAutomationActive?(true, strokes.first?.points.first)
        defer {
            onPointerAutomationActive?(false, nil)
            isSynthesizingMouse = false
            lastSyntheticMouseAt = Date()
        }

        let savedUserMouse = CGEvent(source: nil)?.location
        let source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0.0

        for (strokeIdx, stroke) in strokes.enumerated() {
            if Task.isCancelled { break }
            let dense = Self.interpolateDrawingPoints(stroke.points, closePath: stroke.closePath, maxSegmentLength: 7.0)
            guard let start = dense.first, let end = dense.last, dense.count >= 2 else { continue }

            // Re-arm Freedraw Pencil ('7') before every stroke on Excalidraw so tool auto-reset never turns stroke #2 into a selection drag!
            if reselectExcalidrawPencil {
                sendShortcut(["7"])
                try await Task.sleep(for: .milliseconds(26))
            }

            // Smooth quick pen lift to the start of the next stroke
            if strokeIdx == 0, let onCursorGlide {
                await onCursorGlide(start, label)
            } else if let onCursorTrace {
                onCursorTrace(start, label)
            } else {
                onCursorMove?(start, label)
            }

            CGWarpMouseCursorPosition(start)
            if let moved = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left) {
                moved.setIntegerValueField(.mouseEventButtonNumber, value: 0)
                moved.post(tap: .cghidEventTap)
            }
            try await Task.sleep(for: .milliseconds(32))

            if let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left) {
                down.setIntegerValueField(.mouseEventClickState, value: 1)
                down.setIntegerValueField(.mouseEventButtonNumber, value: 0)
                down.setDoubleValueField(.mouseEventPressure, value: 1.0)
                down.post(tap: .cghidEventTap)
            }
            try await Task.sleep(for: .milliseconds(36))

            var prev = start
            let stepDelayMs: UInt64 = dense.count > 100 ? 4 : 6
            for idx in 1..<dense.count {
                if Task.isCancelled { break }
                let pt = dense[idx]
                let dx = Int64((pt.x - prev.x).rounded())
                let dy = Int64((pt.y - prev.y).rounded())
                if let dragEv = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: pt, mouseButton: .left) {
                    dragEv.setIntegerValueField(.mouseEventClickState, value: 1)
                    dragEv.setIntegerValueField(.mouseEventButtonNumber, value: 0)
                    dragEv.setIntegerValueField(.mouseEventDeltaX, value: dx)
                    dragEv.setIntegerValueField(.mouseEventDeltaY, value: dy)
                    dragEv.setDoubleValueField(.mouseEventPressure, value: 1.0)
                    dragEv.post(tap: .cghidEventTap)
                }
                lastSyntheticMouseAt = Date()
                if idx % 3 == 0 || idx == dense.count - 1 {
                    if let onCursorTrace {
                        onCursorTrace(pt, label)
                    } else {
                        onCursorMove?(pt, label)
                    }
                }
                prev = pt
                try await Task.sleep(for: .milliseconds(stepDelayMs))
            }

            try await Task.sleep(for: .milliseconds(34))
            if let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left) {
                up.setIntegerValueField(.mouseEventClickState, value: 1)
                up.setIntegerValueField(.mouseEventButtonNumber, value: 0)
                up.post(tap: .cghidEventTap)
            }
            lastSyntheticMouseAt = Date()
            try await Task.sleep(for: .milliseconds(48))
        }

        if preserveUserMousePosition, let savedUserMouse {
            CGWarpMouseCursorPosition(savedUserMouse)
        }
    }

    /// Holds left mouse button DOWN continuously from the first point through every interpolated waypoint
    /// without mid-stroke `CGWarpMouseCursorPosition` interruptions (which cancel drags in Safari/Excalidraw/Canvas!).
    private func performContinuousDrawPath(
        points: [CGPoint],
        closePath: Bool,
        label: String,
        reselectExcalidrawPencil: Bool = false
    ) async throws {
        let densePoints = Self.interpolateDrawingPoints(points, closePath: closePath, maxSegmentLength: 7.0)
        guard let start = densePoints.first, let end = densePoints.last, densePoints.count >= 2 else { return }

        if reselectExcalidrawPencil {
            sendShortcut(["7"])
            try await Task.sleep(for: .milliseconds(26))
        }

        if let onCursorGlide {
            await onCursorGlide(start, label)
        } else {
            onCursorMove?(start, label)
            try await Task.sleep(for: .milliseconds(120))
        }

        isSynthesizingMouse = true
        lastSyntheticMouseAt = Date()
        onPointerAutomationActive?(true, start)
        defer {
            onPointerAutomationActive?(false, nil)
            isSynthesizingMouse = false
            lastSyntheticMouseAt = Date()
        }

        let savedUserMouse = CGEvent(source: nil)?.location
        let source = CGEventSource(stateID: .hidSystemState)
        // Critical: disable macOS post-warp event suppression so zero drag events are dropped!
        source?.localEventsSuppressionInterval = 0.0

        // 1. Position pointer ONCE at start and notify WebKit/Canvas hover state BEFORE pressing button down
        CGWarpMouseCursorPosition(start)
        if let moved = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left) {
            moved.setIntegerValueField(.mouseEventButtonNumber, value: 0)
            moved.post(tap: .cghidEventTap)
        }
        try await Task.sleep(for: .milliseconds(45))

        // 2. Press and HOLD left mouse button down (with explicit pressure + clickState = 1 for HTML5 PointerEvents!)
        if let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left) {
            down.setIntegerValueField(.mouseEventClickState, value: 1)
            down.setIntegerValueField(.mouseEventButtonNumber, value: 0)
            down.setDoubleValueField(.mouseEventPressure, value: 1.0)
            down.post(tap: .cghidEventTap)
        }
        onCursorClick?(start)
        // Allow Excalidraw/Figma/Canvas pointerdown handler to begin the Freedraw/Shape stroke before dragging
        try await Task.sleep(for: .milliseconds(55))

        // 3. Stream continuous `.leftMouseDragged` events with exact dx/dy deltas (NO CGWarp inside the hold loop!)
        var prev = start
        let stepDelayMs: UInt64 = densePoints.count > 120 ? 5 : 8
        for idx in 1..<densePoints.count {
            if Task.isCancelled { break }
            let pt = densePoints[idx]
            let dx = Int64((pt.x - prev.x).rounded())
            let dy = Int64((pt.y - prev.y).rounded())
            if let dragEv = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: pt, mouseButton: .left) {
                dragEv.setIntegerValueField(.mouseEventClickState, value: 1)
                dragEv.setIntegerValueField(.mouseEventButtonNumber, value: 0)
                dragEv.setIntegerValueField(.mouseEventDeltaX, value: dx)
                dragEv.setIntegerValueField(.mouseEventDeltaY, value: dy)
                dragEv.setDoubleValueField(.mouseEventPressure, value: 1.0)
                dragEv.post(tap: .cghidEventTap)
            }
            lastSyntheticMouseAt = Date()
            if idx % 2 == 0 || idx == densePoints.count - 1 {
                if let onCursorTrace {
                    onCursorTrace(pt, label)
                } else {
                    onCursorMove?(pt, label)
                }
            }
            prev = pt
            try await Task.sleep(for: .milliseconds(stepDelayMs))
        }

        // 4. Hold briefly at final waypoint so WebKit/Excalidraw commits the end of the stroke, then release
        try await Task.sleep(for: .milliseconds(45))
        if let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left) {
            up.setIntegerValueField(.mouseEventClickState, value: 1)
            up.setIntegerValueField(.mouseEventButtonNumber, value: 0)
            up.post(tap: .cghidEventTap)
        }
        lastSyntheticMouseAt = Date()
        try await Task.sleep(for: .milliseconds(70))

        if preserveUserMousePosition, let savedUserMouse {
            CGWarpMouseCursorPosition(savedUserMouse)
        }
    }

    /// Performs a realistic pointer glide + micro-sweep hover without clicking and WITHOUT warping away,
    /// so hidden-on-hover controls (video player scrub bars, YouTube/Twitch/Netflix HUDs, hover menus) stay revealed!
    private func performHoverSweep(at target: CGPoint, label: String?) async throws {
        if let onCursorGlide {
            await onCursorGlide(target, label)
        } else {
            onCursorMove?(target, label)
            try await Task.sleep(for: .milliseconds(120))
        }

        isSynthesizingMouse = true
        onPointerAutomationActive?(true, target)
        defer {
            onPointerAutomationActive?(false, nil)
            isSynthesizingMouse = false
            lastSyntheticMouseAt = Date()
        }
        if target.y < 180 {
            try await Task.sleep(for: .milliseconds(20))
        }

        let source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0.0
        // Micro-sweep motion (A -> B -> target) reliably triggers HTML5/WebKit/Chromium `mousemove` hover wake-up!
        let sweepPoints = [
            CGPoint(x: target.x - 18, y: target.y - 6),
            CGPoint(x: target.x + 8, y: target.y + 3),
            target
        ]
        var prev = sweepPoints[0]
        for pt in sweepPoints {
            CGWarpMouseCursorPosition(pt)
            if let moved = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left) {
                moved.setIntegerValueField(.mouseEventButtonNumber, value: 0)
                moved.setIntegerValueField(.mouseEventDeltaX, value: Int64((pt.x - prev.x).rounded()))
                moved.setIntegerValueField(.mouseEventDeltaY, value: Int64((pt.y - prev.y).rounded()))
                moved.post(tap: .cghidEventTap)
            }
            prev = pt
            lastSyntheticMouseAt = Date()
            try await Task.sleep(for: .milliseconds(45))
        }
        // Hold briefly so CSS fade-in transitions (video player scrub bar, hover buttons) finish appearing
        try await Task.sleep(for: .milliseconds(220))
    }

    /// Scrubs the video progress bar directly inside the active tab (never opens a duplicate tab!).
    /// 1) Uses direct HTML5 `<video>` + visible progress bar glide when browser JS is enabled.
    /// 2) Falls back to genuinely hovering over the video player (WITHOUT warping away so `mouseleave` never hides the bar!),
    ///    locating the deep `AXSlider` timeline, and clicking/scrubbing directly to the exact timestamp!
    private func performInTabVideoSeek(seconds: Int, context: ScreenContext) async throws -> String {
        let clampedSec = max(0, seconds)
        let formatted = String(format: "%d:%02d", clampedSec / 60, clampedSec % 60)

        // Path A: Direct DOM `<video>` seek + visual cursor glide along progress bar
        if let domRes = await browserDOM.seekActiveVideo(seconds: clampedSec, bundleIdentifier: context.bundleIdentifier) {
            if let startPt = domRes.barStart, let targetPt = domRes.barTarget {
                if let onCursorGlide {
                    await onCursorGlide(startPt, "Video çubuğu")
                    await onCursorGlide(targetPt, "Video → \(domRes.formattedTime)")
                }
                onCursorClick?(targetPt)
            }
            return "Video \(domRes.formattedTime) konumuna sarıldı"
        }

        // Path B: Hover-wake the video player (keeping pointer hovered so controls STAY visible!) -> deep AXSlider scrub
        guard AXIsProcessTrusted() else { throw ActionExecutionError.accessibilityPermissionMissing }
        let savedUserMouse = CGEvent(source: nil)?.location
        var slider: AccessibilityTreeReader.SliderInfo? = nil

        if let win = context.windowFrame, win.width > 120, win.height > 120 {
            // Try left-center video region first (standard YouTube layout), then center (theater / fullscreen / Netflix / QuickTime)
            let wakeCandidates = [
                CGPoint(x: win.minX + win.width * 0.36, y: win.minY + min(win.height * 0.42, 330)),
                CGPoint(x: win.midX, y: win.minY + min(win.height * 0.45, 360))
            ]
            for wakePt in wakeCandidates {
                _ = await ensureTargetAppUnobstructed(bundleID: context.bundleIdentifier, targetPoint: wakePt)
                try await performHoverSweep(at: wakePt, label: "Video kontrolleri açılıyor...")
                if let found = axReader.findVideoSeekSlider(bundleIdentifier: context.bundleIdentifier),
                   found.maxValue > 0 {
                    slider = found
                    break
                }
            }
        } else {
            slider = axReader.findVideoSeekSlider(bundleIdentifier: context.bundleIdentifier)
        }

        if let slider, slider.maxValue > 0 {
            let curRatio = max(0.01, min(0.99, slider.currentValue / slider.maxValue))
            let targetRatio = max(0.01, min(0.99, Double(clampedSec) / slider.maxValue))
            let startPt = CGPoint(
                x: slider.frame.minX + slider.frame.width * curRatio,
                y: slider.frame.midY
            )
            let targetPt = CGPoint(
                x: slider.frame.minX + slider.frame.width * targetRatio,
                y: slider.frame.midY
            )
            onHighlight?(slider.frame, "Video → \(formatted)")
            // Click directly on the revealed progress bar at the exact target ratio (much cleaner & less prone to drag jitter than dragging across tiny 4px YouTube bars!)
            if let onCursorGlide {
                await onCursorGlide(startPt, "Video çubuğu")
            }
            try await moveAndClick(at: targetPt, clickCount: 1, label: "Video → \(formatted)")
            if preserveUserMousePosition, let savedUserMouse {
                CGWarpMouseCursorPosition(savedUserMouse)
            }
            return "Video çubuğu \(formatted) konumuna getirildi"
        }

        throw ActionExecutionError.targetNotFound("Video ilerleme çubuğu bulunamadı — önce videonun üzerine hoverPoint ile gelip çubuğa tıkla.")
    }

    private func typeUnicode(_ text: String) {
        let utf16 = Array(text.utf16)
        guard !utf16.isEmpty else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0.0
        // Post 1 UTF-16 code unit per CGEvent so Chromium/Chrome Omnibox & Electron apps never drop characters
        for unit in utf16 {
            var codeUnit = unit
            let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
            down?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &codeUnit)
            up?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &codeUnit)
            down?.post(tap: .cghidEventTap)
            up?.post(tap: .cghidEventTap)
            usleep(3000)
        }
    }

    private func sendShortcut(_ keys: [String]) {
        var flags: CGEventFlags = []
        var keyCode: CGKeyCode?
        for raw in keys {
            switch raw.lowercased() {
            case "cmd", "command", "⌘": flags.insert(.maskCommand)
            case "shift", "⇧": flags.insert(.maskShift)
            case "opt", "option", "alt", "⌥": flags.insert(.maskAlternate)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            case "return", "enter": keyCode = 36
            case "tab": keyCode = 48
            case "space": keyCode = 49
            case "delete", "backspace": keyCode = 51
            case "esc", "escape": keyCode = 53
            case "left": keyCode = 123
            case "right": keyCode = 124
            case "down": keyCode = 125
            case "up": keyCode = 126
            case "/": keyCode = 44
            default:
                if let mapped = Self.letterKeyCodes[raw.lowercased()] {
                    keyCode = mapped
                }
            }
        }
        guard let code = keyCode else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    /// Detects raw CSS selectors like `"a.button"`, `"a#video-title"`, `".ytp-skip"`, `"div > a"`, `"button[aria-label=...]"`.
    /// Prevents wasting AX/OCR scans searching for literal CSS syntax when browser JS-from-AppleEvents is disabled.
    public static func looksLikeCSSSelector(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return false }
        if q.hasPrefix(".") || q.hasPrefix("#") || q.hasPrefix("[") { return true }
        if q.contains(" > ") || q.contains("[href") || q.contains("[aria-") || q.contains("[data-") || q.contains(":nth-") || q.contains(":first-") {
            return true
        }
        // Patterns like "a.button", "a#video-title", "ytd-video-renderer a", "button.yt-spec-button"
        if q.range(of: #"^(?:[a-z][a-z0-9-]*)(?:[.#\[][a-zA-Z0-9_-]+)"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private static func looksLikeVideoLinkSelector(_ query: String) -> Bool {
        let q = query.lowercased()
        return q.contains("video") || q.contains("thumb") || q.contains("watch") || q.contains("ytd-")
            || q.hasPrefix("a.") || q.hasPrefix("a#") || q.hasPrefix("a[")
    }

    /// Picks the first real visible YouTube video title link from AX elements (excluding nav/ad/subscribe chrome).
    public static func firstLikelyYouTubeVideoElement(in elements: [UIElementNode]) -> UIElementNode? {
        let ignored: Set<String> = [
            "youtube home", "home", "shorts", "subscriptions", "you", "sign in", "history",
            "watch", "learn more", "subscribe", "guide", "settings", "ana sayfa", "abonelikler",
            "oturum aç", "geçmiş", "izle", "abone ol", "daha fazla bilgi"
        ]
        return elements.first { el in
            let role = el.role.lowercased()
            guard role.contains("link") else { return false }
            let clean = el.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = clean.lowercased()
            guard clean.count >= 12,
                  !ignored.contains(lower),
                  !lower.hasPrefix("go to channel"),
                  !lower.contains("google cloud"),
                  !lower.contains("sponsored"),
                  !AccessibilityTreeReader.isLikelyGarbageLabel(clean) else {
                return false
            }
            return true
        }
    }

    /// Detects whether a query targets YouTube / video player "Skip Ad" / "Reklamı Atla" buttons.
    public static func isSkipAdQuery(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(with: Locale(identifier: "tr_TR"))
        if q == "__skip_ad__" { return true }
        let exact: Set<String> = [
            "skip", "skip ad", "skip ads", "reklamı atla", "reklami atla",
            "reklamı geç", "reklami gec", "reklam atla", "reklam geç", "atla"
        ]
        if exact.contains(q) { return true }
        if q.contains("skip-ad") || q.contains("skip_ad") || q.contains("ytp-skip") || q.contains("ytp-ad-skip") {
            return true
        }
        return false
    }

    /// 3-layer verified Skip Ad executor (works even when Safari "Allow JavaScript from Apple Events" is OFF):
    /// 1) Direct YouTube DOM click (`.ytp-skip-ad-button` / `.ytp-ad-skip-button-modern`)
    /// 2) Deep macOS Accessibility search (depth 28, reading child AXStaticText inside WebKit buttons)
    /// 3) High-accuracy local Apple Vision OCR cropped to the active browser window
    /// Never claims success unless a real visible Skip button was actually found and clicked!
    private func skipActiveAd(in context: ScreenContext) async throws -> String {
        // Layer 1: Browser DOM JS click (fastest when JS-from-AppleEvents is enabled)
        if let domRes = await browserDOM.clickYouTubeSkipAd(bundleIdentifier: context.bundleIdentifier) {
            if let pt = domRes.screenPoint {
                if let onCursorGlide {
                    await onCursorGlide(pt, "Reklamı Atla")
                } else {
                    onCursorMove?(pt, "Reklamı Atla")
                }
                onCursorClick?(pt)
            }
            return "Reklam atlandı (\(domRes.label.isEmpty ? "Skip" : domRes.label))"
        }

        guard AXIsProcessTrusted() else { throw ActionExecutionError.accessibilityPermissionMissing }

        // Ensure target browser window is active & unobscured before scanning AX / OCR
        let anchorPoint: CGPoint
        if let win = context.windowFrame {
            anchorPoint = CGPoint(x: win.minX + win.width * 0.45, y: win.minY + min(win.height * 0.45, 360))
        } else {
            anchorPoint = CGPoint(x: context.screenSize.width * 0.45, y: context.screenSize.height * 0.45)
        }
        _ = await ensureTargetAppUnobstructed(bundleID: context.bundleIdentifier, targetPoint: anchorPoint)

        // Layer 2: Deep macOS AX search up to depth 28 (strictly buttons, rejecting #reklam description links!)
        let skipQueries = ["skip", "skip ad", "skip ads", "reklamı atla", "reklami atla", "reklamı geç", "atla"]
        let rejectTerms = ["#reklam", "sponsored", "views", "izlenme", "my ad center", "learn more", "daha fazla", "skip in", "sonra"]

        if let axNode = await axReader.findDeepElementAsync(
            matchingQueries: skipQueries,
            preferredRoles: ["AXButton", "AXGroup"],
            bundleIdentifier: context.bundleIdentifier,
            maxDepth: 28,
            rejectSubstrings: rejectTerms
        ) {
            onHighlight?(axNode.rect, "Reklamı Atla")
            try await moveAndClick(at: axNode.center, clickCount: 1, label: "Reklamı Atla")
            return "Reklam atlandı (\(axNode.label))"
        }

        // Layer 3: High-accuracy Apple Vision OCR cropped strictly to the active browser window
        if let ocrNode = await ocrFindElement?(
            ["Skip", "Skip Ad", "Skip Ads", "Reklamı Atla", "Reklamı Geç", "Atla"],
            context.windowFrame,
            context.displayFrame,
            true
        ) {
            onHighlight?(ocrNode.rect, "Reklamı Atla")
            try await moveAndClick(at: ocrNode.center, clickCount: 1, label: "Reklamı Atla")
            return "Reklam atlandı (\(ocrNode.label))"
        }

        throw ActionExecutionError.targetNotFound("Aktif 'Reklamı Atla / Skip' butonu ekranda bulunamadı.")
    }

    /// Resolves a target element strictly by ID and/or label, preferring interactive buttons and
    /// NEVER blindly clicking an unrelated or garbled element when the expected label mismatches.
    public func resolveElement(id: Int, label: String?, in elements: [UIElementNode]) -> UIElementNode? {
        let validElements = elements.filter { !AccessibilityTreeReader.isLikelyGarbageLabel($0.label) }
        let expectedRaw = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let expected = expectedRaw.lowercased(with: Locale(identifier: "tr_TR"))

        if id >= 0, let byID = validElements.first(where: { $0.id == id }) {
            if expected.isEmpty {
                return byID
            }
            let byIDLower = byID.label.lowercased(with: Locale(identifier: "tr_TR"))
            if Self.labelsReasonablyMatch(candidate: byIDLower, expected: expected) {
                return byID
            }
            // Model passed a mismatched ID + label (e.g. id=23 with label="Skip" while id=23 is something else):
            // try finding the real element matching `expected`, otherwise return nil so deep AX / OCR fallback runs!
            return Self.bestLabelMatch(expected: expected, in: validElements)
        }

        guard !expected.isEmpty else { return nil }
        return Self.bestLabelMatch(expected: expected, in: validElements)
    }

    private static func labelsReasonablyMatch(candidate: String, expected: String) -> Bool {
        if candidate == expected || candidate.contains(expected) || expected.contains(candidate) {
            return true
        }
        let candWords = Set(candidate.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 3 })
        let expWords = Set(expected.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 3 })
        return !candWords.isEmpty && !expWords.isEmpty && !candWords.isDisjoint(with: expWords)
    }

    private static func bestLabelMatch(expected: String, in elements: [UIElementNode]) -> UIElementNode? {
        var best: UIElementNode?
        var bestScore = 0
        for el in elements {
            let cand = el.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(with: Locale(identifier: "tr_TR"))
            guard !cand.isEmpty else { continue }
            let roleLower = el.role.lowercased()
            let roleBonus = (roleLower.contains("button") || roleLower.contains("switch") || roleLower.contains("checkbox")) ? 12 : 0

            var score = 0
            if cand == expected {
                score = 120 + roleBonus
            } else if containsWholeWord(cand, word: expected), cand.count <= expected.count + 16 {
                score = 95 + roleBonus
            } else if cand.hasPrefix(expected), cand.count <= expected.count + 14 {
                score = 80 + roleBonus
            } else if expected.count >= 4, cand.contains(expected), cand.count <= expected.count + 28 {
                score = 60 + roleBonus
            }
            if score > bestScore {
                bestScore = score
                best = el
            }
        }
        return best
    }

    private static func containsWholeWord(_ haystack: String, word: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: word)
        return haystack.range(of: "(?:^|\\s|[^\\p{L}\\p{N}])\(escaped)(?:$|\\s|[^\\p{L}\\p{N}])", options: .regularExpression) != nil
    }

    /// Moves Hercai's own Studio window out of the way and brings the real target app to front
    /// so AI clicks NEVER accidentally hit Hercai's own UI or empty Stage Manager desktop margins.
    /// Returns `true` if app focus or window layering changed (caller should re-read live AX coords after Stage Manager animates).
    @discardableResult
    private func ensureTargetAppUnobstructed(bundleID: String?, targetPoint: CGPoint) async -> Bool {
        var didReorder = false
        var switchedApps = false

        for win in NSApp.windows where win.isVisible && win.level == .normal && !win.ignoresMouseEvents {
            if let screenHeight = NSScreen.screens.first?.frame.height {
                let appKitPt = CGPoint(x: targetPoint.x, y: screenHeight - targetPoint.y)
                if win.frame.contains(appKitPt) || NSApp.isActive {
                    win.orderBack(nil)
                    didReorder = true
                }
            }
        }
        if let bundleID,
           bundleID != Bundle.main.bundleIdentifier,
           let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            let alreadyFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID
            if !alreadyFront {
                app.activate()
                switchedApps = true
                didReorder = true
            }
        }
        if switchedApps {
            // Allow macOS Stage Manager's slide-to-center animation (~380 ms) to settle before clicking
            try? await Task.sleep(for: .milliseconds(380))
        } else if didReorder {
            try? await Task.sleep(for: .milliseconds(130))
        }
        return didReorder
    }

    private func activateTargetAppIfNeeded(bundleID: String?) {
        guard let bundleID,
              bundleID != Bundle.main.bundleIdentifier,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            return
        }
        app.activate()
    }

    @discardableResult
    private func ensureTargetAppActive(bundleID: String?) async -> Bool {
        guard let bundleID,
              bundleID != Bundle.main.bundleIdentifier,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            return false
        }
        let alreadyFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID
        if !alreadyFront {
            app.activate()
            try? await Task.sleep(for: .milliseconds(220))
            return true
        }
        return false
    }

    /// True when the query targets the browser's address / omnibox bar or when the active tab is a blank/new tab.
    public static func isAddressBarQuery(_ query: String, url: String?) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(with: Locale(identifier: "tr_TR"))
        let addressKeywords = [
            "address", "adres", "omnibox", "url", "smart search field",
            "address and search", "adres ve arama", "arama çubuğu", "search google or type a url"
        ]
        if addressKeywords.contains(where: { q.contains($0) }) {
            return true
        }
        let lowerURL = (url ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowerURL.isEmpty || lowerURL.hasPrefix("chrome://newtab") || lowerURL.hasPrefix("about:blank") || lowerURL.hasPrefix("favorites://") {
            return isSearchQueryIntent(query)
        }
        return false
    }

    public static func isSearchQueryIntent(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(with: Locale(identifier: "tr_TR"))
        if q.isEmpty { return true }
        let keywords = ["search", "ara", "arama", "google", "query", "input", "box", "field", "q"]
        return keywords.contains(where: { q == $0 || q.contains($0) })
    }

    /// Locates the best visible input field (`TextField`, `ComboBox`, `SearchField`, `TextArea`) matching `query`,
    /// preferring page search fields over browser address bars when typing into a website (e.g. YouTube/Google in Chrome).
    public static func resolveInputElement(query: String, in elements: [UIElementNode]) -> UIElementNode? {
        let inputRoles = ["textfield", "searchfield", "combobox", "textarea", "searchbox", "textbox", "input"]
        let inputs = elements.filter { el in
            let r = el.role.lowercased()
            return inputRoles.contains(where: { r.contains($0) }) && !AccessibilityTreeReader.isLikelyGarbageLabel(el.label)
        }
        guard !inputs.isEmpty else { return nil }

        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(with: Locale(identifier: "tr_TR"))

        if !looksLikeCSSSelector(query) && !q.isEmpty {
            if let exact = inputs.first(where: { $0.label.lowercased(with: Locale(identifier: "tr_TR")) == q }) {
                return exact
            }
            if let contains = inputs.first(where: { $0.label.lowercased(with: Locale(identifier: "tr_TR")).contains(q) }) {
                return contains
            }
        }

        // Generic search query or CSS input selector (e.g. "input[name=q]", "Search", "Arama"):
        // prefer an in-page search box (non-address-bar) first, then fall back to the address bar if it's the only input.
        if isSearchQueryIntent(query) {
            let pageSearch = inputs.first { el in
                let l = el.label.lowercased(with: Locale(identifier: "tr_TR"))
                let isAddr = l.contains("address") || l.contains("adres") || l.contains("smart search field")
                return !isAddr && (l.contains("search") || l.contains("ara") || el.role.lowercased().contains("combo") || el.role.lowercased().contains("search"))
            }
            if let pageSearch { return pageSearch }
            if let nonAddr = inputs.first(where: {
                let l = $0.label.lowercased()
                return !l.contains("address") && !l.contains("adres") && !l.contains("smart search field")
            }) {
                return nonAddr
            }
            return inputs.first
        }

        return nil
    }

    private func openWebURL(_ rawURL: String, inApp appName: String?) async throws {
        var normalized = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCustomScheme = normalized.hasPrefix("x-apple.systempreferences:")
            || normalized.hasPrefix("mailto:")
            || normalized.hasPrefix("file:")
            || normalized.contains("://")
        if !hasCustomScheme {
            normalized = "https://\(normalized)"
        }
        var args: [String] = []
        if let appName, !appName.isEmpty {
            let resolved = Self.appAliases[appName.lowercased()] ?? appName
            args.append(contentsOf: ["-a", resolved])
        }
        args.append(normalized)
        let status: Int32 = await withCheckedContinuation { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = args
            proc.terminationHandler = { p in continuation.resume(returning: p.terminationStatus) }
            do { try proc.run() } catch { continuation.resume(returning: -1) }
        }
        if status != 0 {
            throw ActionExecutionError.appNotFound(appName ?? normalized)
        }
    }

    private func openApplication(named rawName: String) async throws {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = Self.appAliases[trimmed.lowercased()] ?? trimmed

        let searchDirs = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            NSHomeDirectory() + "/Applications"
        ]
        let lowerTarget = resolvedName.lowercased()
        for dir in searchDirs {
            let direct = "\(dir)/\(resolvedName).app"
            if FileManager.default.fileExists(atPath: direct) {
                let url = URL(fileURLWithPath: direct)
                _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
                return
            }
            if let items = try? FileManager.default.contentsOfDirectory(atPath: dir) {
                if let match = items.first(where: {
                    $0.lowercased().hasSuffix(".app") &&
                    $0.dropLast(4).lowercased() == lowerTarget
                }) {
                    let url = URL(fileURLWithPath: "\(dir)/\(match)")
                    _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
                    return
                }
            }
        }

        // Fallback via macOS LaunchServices (`open -a`)
        let status: Int32 = await withCheckedContinuation { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = ["-a", resolvedName]
            proc.terminationHandler = { p in continuation.resume(returning: p.terminationStatus) }
            do { try proc.run() } catch { continuation.resume(returning: -1) }
        }
        if status != 0 {
            throw ActionExecutionError.appNotFound(rawName)
        }
    }

    private static let appAliases: [String: String] = [
        "ayarlar": "System Settings",
        "sistem ayarları": "System Settings",
        "settings": "System Settings",
        "notlar": "Notes",
        "hesap makinesi": "Calculator",
        "chrome": "Google Chrome",
        "tarayıcı": "Safari",
        "müzik": "Music",
        "takvim": "Calendar",
        "mesajlar": "Messages",
        "posta": "Mail",
        "dosyalar": "Finder",
        "vs code": "Visual Studio Code",
        "vscode": "Visual Studio Code",
        "spotify": "Spotify"
    ]

    private func runShellCommand(_ command: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", command]
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe

            process.terminationHandler = { proc in
                let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                if proc.terminationStatus == 0 {
                    continuation.resume(returning: out.trimmingCharacters(in: .whitespacesAndNewlines))
                } else {
                    continuation.resume(throwing: ActionExecutionError.shellFailed(proc.terminationStatus, err))
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    private static let letterKeyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
        "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28,
        "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "k": 40, "n": 45, "m": 46
    ]
}
