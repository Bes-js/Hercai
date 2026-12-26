import Foundation
import AppKit
import ApplicationServices
import CoreGraphics
import HercaiCore

public final class AccessibilityTreeReader: @unchecked Sendable {
    public var privacyBlockedBundleIDs: Set<String>

    public init(privacyBlockedBundleIDs: Set<String> = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.bitwarden.desktop"
    ]) {
        self.privacyBlockedBundleIDs = privacyBlockedBundleIDs
    }

    /// Reads the target user application's Accessibility tree.
    /// If Hercai itself is currently frontmost (e.g. user clicked Run in Studio or Menu Bar),
    /// automatically resolves the topmost non-Hercai application window behind Hercai.
    public func readFrontmostContext(maxElements: Int = 110) -> ScreenContext {
        let screenSize = NSScreen.screens.first?.frame.size ?? CGSize(width: 1440, height: 900)
        guard let app = resolveTargetApplication() else {
            return ScreenContext(
                appName: "Desktop",
                bundleIdentifier: nil,
                windowTitle: "",
                screenSize: screenSize,
                isPrivacyMasked: false,
                elements: []
            )
        }

        let appName = app.localizedName ?? "App"
        let bundleID = app.bundleIdentifier

        if let bundleID, privacyBlockedBundleIDs.contains(bundleID) {
            return ScreenContext(
                appName: appName,
                bundleIdentifier: bundleID,
                windowTitle: "[Privacy Shield Aktif]",
                screenSize: screenSize,
                isPrivacyMasked: true,
                elements: []
            )
        }

        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        guard AXIsProcessTrustedWithOptions([promptKey: false] as CFDictionary) else {
            return ScreenContext(
                appName: appName,
                bundleIdentifier: bundleID,
                windowTitle: "(Accessibility izni bekleniyor)",
                screenSize: screenSize,
                isPrivacyMasked: false,
                elements: []
            )
        }

        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        Self.enableEnhancedAccessibilityIfNeeded(axApp: axApp, bundleID: bundleID)
        var focusedWindowRef: CFTypeRef?
        var hasWindow = AXUIElementCopyAttributeValue(
            axApp,
            kAXFocusedWindowAttribute as CFString,
            &focusedWindowRef
        ) == .success

        // Fallback to first window in kAXWindowsAttribute if target app isn't currently key
        if !hasWindow {
            var windowsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
               let windows = windowsRef as? [AXUIElement],
               let firstWin = windows.first {
                focusedWindowRef = firstWin
                hasWindow = true
            }
        }

        var windowTitle = ""
        var windowFrame: CGRect? = nil
        var webAreaFrame: CGRect? = nil
        var elements: [UIElementNode] = []
        var seenKeys = Set<String>()
        var foundSecureFocus = false

        var focusedElemRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focusedElemRef) == .success,
           let focusedElem = focusedElemRef {
            let axFocused = focusedElem as! AXUIElement
            if stringAttribute(axFocused, kAXRoleAttribute) == "AXSecureTextField" ||
                stringAttribute(axFocused, kAXSubroleAttribute) == "AXSecureTextField" {
                foundSecureFocus = true
            }
        }

        if hasWindow, let winRef = focusedWindowRef {
            let winElement = winRef as! AXUIElement
            windowTitle = stringAttribute(winElement, kAXTitleAttribute) ?? ""
            windowFrame = rectAttribute(winElement)
            let clipBounds = windowFrame ?? CGRect(origin: .zero, size: screenSize)
            var nextID = 1
            var visitedCount = 0
            // Hard 320ms wall-clock budget prevents heavy WebKit/YouTube DOMs from ever stalling the UI
            let deadline = CFAbsoluteTimeGetCurrent() + 0.32
            collectElements(
                from: winElement,
                parentElement: nil,
                clipBounds: clipBounds,
                depth: 0,
                maxDepth: 22,
                maxElements: maxElements,
                maxVisited: 950,
                deadline: deadline,
                visitedCount: &visitedCount,
                nextID: &nextID,
                seenKeys: &seenKeys,
                into: &elements,
                webAreaFrame: &webAreaFrame,
                foundSecure: &foundSecureFocus
            )
        }

        let resolvedDisplayFrame = Self.displayFrame(containing: windowFrame)
        return ScreenContext(
            appName: appName,
            bundleIdentifier: bundleID,
            windowTitle: windowTitle,
            screenSize: resolvedDisplayFrame?.size ?? screenSize,
            windowFrame: windowFrame,
            webAreaFrame: webAreaFrame,
            displayFrame: resolvedDisplayFrame,
            isPrivacyMasked: foundSecureFocus,
            elements: foundSecureFocus ? [] : elements
        )
    }

    private static func displayFrame(containing windowFrame: CGRect?) -> CGRect? {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        guard count > 0 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &displays, &count)
        let boundsList = displays.map { CGDisplayBounds($0) }
        guard let windowFrame else { return boundsList.first }
        let center = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
        if let hit = boundsList.first(where: { $0.contains(center) }) {
            return hit
        }
        return boundsList.max(by: {
            let a = $0.intersection(windowFrame)
            let b = $1.intersection(windowFrame)
            let areaA = a.isNull ? 0 : a.width * a.height
            let areaB = b.isNull ? 0 : b.width * b.height
            return areaA < areaB
        }) ?? boundsList.first
    }

    private func resolveTargetApplication() -> NSRunningApplication? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundle = Bundle.main.bundleIdentifier

        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ownPID,
           front.bundleIdentifier != ownBundle {
            return front
        }

        // Hercai itself is focused — find the topmost REAL desktop window behind Hercai.
        // Stage Manager left-strip thumbnails sit at layer 0 with small rects (~130x130) alongside
        // WindowManager previews; require real window dimensions (>= 280x220) so thumbnails are never picked!
        if let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            var fallbackCandidate: NSRunningApplication?
            for info in infoList {
                guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                      let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                      pid != ownPID,
                      let bounds = info[kCGWindowBounds as String] as? [String: Any],
                      let w = bounds["Width"] as? Double,
                      let h = bounds["Height"] as? Double else {
                    continue
                }
                let ownerName = info[kCGWindowOwnerName as String] as? String ?? ""
                if ownerName == "WindowManager" || ownerName == "Dock" || ownerName == "Control Center" {
                    continue
                }
                guard let candidate = NSRunningApplication(processIdentifier: pid),
                      candidate.activationPolicy == .regular,
                      candidate.bundleIdentifier != ownBundle else {
                    continue
                }
                // Main Stage Manager / desktop windows are always >= 280x220; thumbnails are ~120-180px
                if w >= 280 && h >= 220 {
                    return candidate
                }
                if fallbackCandidate == nil && w >= 180 && h >= 140 {
                    fallbackCandidate = candidate
                }
            }
            if let fallbackCandidate {
                return fallbackCandidate
            }
        }

        // NEVER fall back to Hercai itself — returning nil cleanly reports "Desktop"
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ownPID,
           front.bundleIdentifier != ownBundle {
            return front
        }
        return nil
    }

    private func collectElements(
        from element: AXUIElement,
        parentElement: AXUIElement?,
        clipBounds: CGRect,
        depth: Int,
        maxDepth: Int,
        maxElements: Int,
        maxVisited: Int,
        deadline: CFAbsoluteTime,
        visitedCount: inout Int,
        nextID: inout Int,
        seenKeys: inout Set<String>,
        into results: inout [UIElementNode],
        webAreaFrame: inout CGRect?,
        foundSecure: inout Bool
    ) {
        if depth > maxDepth || results.count >= maxElements || visitedCount >= maxVisited { return }
        visitedCount += 1
        if visitedCount % 24 == 0 && CFAbsoluteTimeGetCurrent() >= deadline { return }

        let role = stringAttribute(element, kAXRoleAttribute) ?? ""
        let subrole = stringAttribute(element, kAXSubroleAttribute) ?? ""
        let isSecure = role == "AXSecureTextField" || subrole == "AXSecureTextField"
        if isSecure {
            foundSecure = true
        }

        if role == "AXWebArea", let rawWeb = rectAttribute(element) {
            let clippedWeb = rawWeb.intersection(clipBounds)
            if !clippedWeb.isNull && clippedWeb.width >= 160 && clippedWeb.height >= 120 {
                let curArea = (webAreaFrame?.width ?? 0) * (webAreaFrame?.height ?? 0)
                if clippedWeb.width * clippedWeb.height > curArea {
                    webAreaFrame = clippedWeb
                }
            }
        }

        if Self.interactiveRoles.contains(role),
           let rawFrame = rectAttribute(element),
           rawFrame.width >= 10, rawFrame.height >= 10 {

            // Strictly intersect with the focused window's visible rect so scrolled/offscreen web elements
            // (and Stage Manager empty side margins) are NEVER included or clicked!
            let visibleFrame = rawFrame.intersection(clipBounds)
            if !visibleFrame.isNull && visibleFrame.width >= 8 && visibleFrame.height >= 8 {
                var rawLabel = [
                    stringAttribute(element, kAXTitleAttribute),
                    stringAttribute(element, kAXDescriptionAttribute),
                    stringAttribute(element, kAXHelpAttribute),
                    stringAttribute(element, kAXPlaceholderValueAttribute)
                ]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty } ?? ""

                let isToggle = role == "AXCheckBox" || role == "AXSwitch" || role == "AXToggle" || subrole == "AXSwitch"
                // In macOS System Settings (SwiftUI), switches inside list rows often inherit their app name from a sibling AXStaticText
                if rawLabel.isEmpty && isToggle, let parent = parentElement {
                    rawLabel = siblingStaticTextLabel(in: parent, nearY: visibleFrame.midY) ?? ""
                }
                // In Safari WebKit (e.g. YouTube <button class="ytp-skip-ad-button"><div>Skip</div></button>),
                // buttons frequently expose their visible text only on a descendant AXStaticText node!
                if rawLabel.isEmpty && (role == "AXButton" || role == "AXLink" || role == "AXTab") {
                    rawLabel = descendantStaticTextLabel(in: element, maxDepth: 3) ?? ""
                }

                // Filter out garbled/obfuscated tracking or base64-like web strings (e.g. "K81tt¥iVOSve...")
                if !rawLabel.isEmpty && Self.isLikelyGarbageLabel(rawLabel) {
                    rawLabel = ""
                }

                let rawValue: String?
                if isSecure {
                    rawValue = nil
                } else if isToggle, let boolState = toggleStateString(element) {
                    rawValue = boolState
                } else {
                    rawValue = stringAttribute(element, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let clippedValue = rawValue.flatMap { $0.isEmpty ? nil : ($0.count > 40 ? String($0.prefix(40)) + "…" : $0) }
                let cleanRole = subrole == "AXSwitch" ? "Switch" : role.replacingOccurrences(of: "AX", with: "")

                let isInput = role == "AXTextField" || role == "AXTextArea" || role == "AXSearchField" || role == "AXComboBox"
                if !rawLabel.isEmpty || isInput || isToggle {
                    let finalLabel = rawLabel.isEmpty ? cleanRole : String(rawLabel.prefix(60))
                    let dedupKey = "\(cleanRole)|\(finalLabel)|\(Int(visibleFrame.midX / 12))|\(Int(visibleFrame.midY / 12))"
                    if seenKeys.insert(dedupKey).inserted {
                        results.append(UIElementNode(
                            id: nextID,
                            role: cleanRole,
                            label: finalLabel,
                            value: clippedValue,
                            x: visibleFrame.origin.x.rounded(),
                            y: visibleFrame.origin.y.rounded(),
                            width: visibleFrame.width.rounded(),
                            height: visibleFrame.height.rounded(),
                            isSecure: isSecure
                        ))
                        nextID += 1
                    }
                }
            }
        }

        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
           let children = childrenRef as? [AXUIElement] {
            for child in children.prefix(80) {
                if results.count >= maxElements || visitedCount >= maxVisited { break }
                if visitedCount % 24 == 0 && CFAbsoluteTimeGetCurrent() >= deadline { break }
                collectElements(
                    from: child,
                    parentElement: element,
                    clipBounds: clipBounds,
                    depth: depth + 1,
                    maxDepth: maxDepth,
                    maxElements: maxElements,
                    maxVisited: maxVisited,
                    deadline: deadline,
                    visitedCount: &visitedCount,
                    nextID: &nextID,
                    seenKeys: &seenKeys,
                    into: &results,
                    webAreaFrame: &webAreaFrame,
                    foundSecure: &foundSecure
                )
            }
        }
    }

    private func siblingStaticTextLabel(in parent: AXUIElement, nearY targetY: CGFloat) -> String? {
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let siblings = childrenRef as? [AXUIElement] else {
            return nil
        }
        var bestText: String?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for sib in siblings.prefix(20) {
            let r = stringAttribute(sib, kAXRoleAttribute) ?? ""
            guard r == "AXStaticText" || r == "AXGroup" else { continue }
            let text = (stringAttribute(sib, kAXValueAttribute) ?? stringAttribute(sib, kAXTitleAttribute) ?? stringAttribute(sib, kAXDescriptionAttribute) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if let rect = rectAttribute(sib) {
                let dist = abs(rect.midY - targetY)
                if dist < 28 && dist < bestDist {
                    bestDist = dist
                    bestText = text
                }
            } else if bestText == nil {
                bestText = text
            }
        }
        return bestText
    }

    private func toggleStateString(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
              let num = value as? NSNumber else {
            return nil
        }
        return num.intValue != 0 ? "ON" : "OFF"
    }

    private func descendantStaticTextLabel(in element: AXUIElement, maxDepth: Int) -> String? {
        guard maxDepth > 0 else { return nil }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return nil
        }
        for child in children.prefix(10) {
            let role = stringAttribute(child, kAXRoleAttribute) ?? ""
            if role == "AXStaticText" {
                let text = (stringAttribute(child, kAXValueAttribute)
                            ?? stringAttribute(child, kAXTitleAttribute)
                            ?? stringAttribute(child, kAXDescriptionAttribute)
                            ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty && !Self.isLikelyGarbageLabel(text) {
                    return text
                }
            } else if role == "AXGroup" || role == "AXGenericElement" {
                if let nested = descendantStaticTextLabel(in: child, maxDepth: maxDepth - 1) {
                    return nested
                }
            }
        }
        return nil
    }

    /// Rejects obfuscated tracking tokens, encrypted/base64 strings, or corrupted OCR-like gibberish
    /// (e.g. `"K81tt¥iVOSveVPSsabn alnWy trletVedTrYIztyaMedin+ httP8Jl"`).
    public static func isLikelyGarbageLabel(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let chars = Array(trimmed)
        if chars.count >= 16 {
            var switches = 0
            var weirdSymbols = 0
            for i in 1..<chars.count {
                let prev = chars[i - 1]
                let cur = chars[i]
                if (prev.isLowercase && cur.isUppercase) || (prev.isNumber && cur.isLetter) || (prev.isLetter && cur.isNumber) {
                    switches += 1
                }
                if "¥§¤¦¬±µ¶¿¡~`^".contains(cur) {
                    weirdSymbols += 1
                }
            }
            if weirdSymbols >= 1 && switches >= 3 { return true }
            if Double(switches) / Double(chars.count) > 0.22 { return true }
        }
        return false
    }

    /// Runs `findDeepElement` on a background thread so `@MainActor` (UI, Dynamic Island, ESC) never stalls.
    public func findDeepElementAsync(
        matchingQueries queries: [String],
        preferredRoles: Set<String>? = nil,
        bundleIdentifier: String? = nil,
        maxDepth: Int = 28,
        rejectSubstrings: [String] = []
    ) async -> UIElementNode? {
        await Task.detached(priority: .userInitiated) {
            self.findDeepElement(
                matchingQueries: queries,
                preferredRoles: preferredRoles,
                bundleIdentifier: bundleIdentifier,
                maxDepth: maxDepth,
                rejectSubstrings: rejectSubstrings
            )
        }.value
    }

    /// Deep targeted AX search (up to depth 28, no 70-element truncation!) to locate buttons/controls
    /// nested deeply inside WebKit (like YouTube's "Skip" button) or Electron apps.
    public func findDeepElement(
        matchingQueries queries: [String],
        preferredRoles: Set<String>? = nil,
        bundleIdentifier: String? = nil,
        maxDepth: Int = 28,
        rejectSubstrings: [String] = []
    ) -> UIElementNode? {
        guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt" as CFString: false] as CFDictionary) else {
            return nil
        }
        let cleanQueries = queries
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(with: Locale(identifier: "tr_TR")) }
            .filter { !$0.isEmpty }
        guard !cleanQueries.isEmpty else { return nil }

        let app: NSRunningApplication?
        if let bundleIdentifier {
            app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first
        } else {
            app = resolveTargetApplication()
        }
        guard let app else { return nil }

        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        Self.enableEnhancedAccessibilityIfNeeded(axApp: axApp, bundleID: app.bundleIdentifier)
        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winRef) != .success {
            var winsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef) == .success,
               let wins = winsRef as? [AXUIElement], let first = wins.first {
                winRef = first
            }
        }
        guard let winRef else { return nil }
        let winEl = winRef as! AXUIElement
        let clip = rectAttribute(winEl) ?? CGRect(x: 0, y: 0, width: 4000, height: 3000)

        var bestNode: UIElementNode?
        var bestScore = 0
        var visitedCount = 0
        let maxVisited = 900
        // Hard 420ms wall-clock budget so deep WebKit AX scans can NEVER freeze or hang Hercai!
        let deadline = CFAbsoluteTimeGetCurrent() + 0.42
        let rejectLower = rejectSubstrings.map { $0.lowercased(with: Locale(identifier: "tr_TR")) }

        func dfs(_ el: AXUIElement, depth: Int) {
            if depth > maxDepth || visitedCount >= maxVisited || bestScore >= 130 { return }
            visitedCount += 1
            if visitedCount % 20 == 0 && CFAbsoluteTimeGetCurrent() >= deadline { return }

            let role = stringAttribute(el, kAXRoleAttribute) ?? ""
            let subrole = stringAttribute(el, kAXSubroleAttribute) ?? ""
            let isCandidateRole: Bool
            if let preferredRoles {
                isCandidateRole = preferredRoles.contains(role) || preferredRoles.contains(subrole)
            } else {
                isCandidateRole = Self.interactiveRoles.contains(role) || role == "AXGroup"
            }

            if isCandidateRole,
               let rawRect = rectAttribute(el),
               rawRect.width >= 10, rawRect.height >= 10 {
                let visible = rawRect.intersection(clip)
                if !visible.isNull && visible.width >= 10 && visible.height >= 10 {
                    var label = [
                        stringAttribute(el, kAXTitleAttribute),
                        stringAttribute(el, kAXDescriptionAttribute),
                        stringAttribute(el, kAXHelpAttribute)
                    ]
                        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .first { !$0.isEmpty } ?? ""

                    if label.isEmpty && (role == "AXButton" || role == "AXLink" || role == "AXGroup") {
                        label = descendantStaticTextLabel(in: el, maxDepth: 3) ?? ""
                    }

                    if !label.isEmpty && !Self.isLikelyGarbageLabel(label) {
                        let lowerLabel = label.lowercased(with: Locale(identifier: "tr_TR"))
                        if !rejectLower.contains(where: { lowerLabel.contains($0) }) {
                            let isButtonBonus = (role == "AXButton" || role == "AXSwitch" || role == "AXCheckBox") ? 18 : 0
                            for q in cleanQueries {
                                var score = 0
                                if lowerLabel == q {
                                    score = 115 + isButtonBonus
                                } else if Self.containsWholeWord(lowerLabel, word: q), lowerLabel.count <= q.count + 14 {
                                    score = 92 + isButtonBonus
                                } else if lowerLabel.hasPrefix(q), lowerLabel.count <= q.count + 12 {
                                    score = 78 + isButtonBonus
                                } else if q.count >= 4, lowerLabel.contains(q), lowerLabel.count <= q.count + 24 {
                                    score = 60 + isButtonBonus
                                }
                                if score > bestScore {
                                    bestScore = score
                                    let cleanRole = subrole == "AXSwitch" ? "Switch" : role.replacingOccurrences(of: "AX", with: "")
                                    bestNode = UIElementNode(
                                        id: -3,
                                        role: cleanRole,
                                        label: String(label.prefix(60)),
                                        value: nil,
                                        x: visible.origin.x.rounded(),
                                        y: visible.origin.y.rounded(),
                                        width: visible.width.rounded(),
                                        height: visible.height.rounded(),
                                        isSecure: false
                                    )
                                }
                            }
                        }
                    }
                }
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children.prefix(75) {
                    if visitedCount >= maxVisited || bestScore >= 130 { break }
                    if visitedCount % 20 == 0 && CFAbsoluteTimeGetCurrent() >= deadline { break }
                    dfs(child, depth: depth + 1)
                }
            }
        }

        dfs(winEl, depth: 0)
        return bestNode
    }

    private static func containsWholeWord(_ haystack: String, word: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: word)
        return haystack.range(of: "(?:^|\\s|[^\\p{L}\\p{N}])\(escaped)(?:$|\\s|[^\\p{L}\\p{N}])", options: .regularExpression) != nil
    }

    public struct SliderInfo: Sendable {
        public let frame: CGRect
        public let currentValue: Double
        public let maxValue: Double
    }

    /// Finds an active video timeline `AXSlider` (e.g. YouTube Seek Slider in Safari/Chrome)
    /// along with its current timestamp and total video duration in seconds.
    public func findVideoSeekSlider(bundleIdentifier: String?) -> SliderInfo? {
        guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt" as CFString: false] as CFDictionary) else {
            return nil
        }
        let app: NSRunningApplication?
        if let bundleIdentifier {
            app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first
        } else {
            app = resolveTargetApplication()
        }
        guard let app else { return nil }

        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        Self.enableEnhancedAccessibilityIfNeeded(axApp: axApp, bundleID: app.bundleIdentifier)
        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winRef) != .success {
            var winsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef) == .success,
               let wins = winsRef as? [AXUIElement], let first = wins.first {
                winRef = first
            }
        }
        guard let winRef else { return nil }
        let winEl = winRef as! AXUIElement
        let clip = rectAttribute(winEl) ?? CGRect(x: 0, y: 0, width: 4000, height: 3000)
        // YouTube/Netflix/Twitch web progress sliders live at depth 16-26 inside Safari/Chrome AXWebArea!
        var visited = 0
        let deadline = CFAbsoluteTimeGetCurrent() + 0.45
        return searchSlider(in: winEl, clipBounds: clip, depth: 0, maxDepth: 28, visited: &visited, deadline: deadline)
    }

    private func searchSlider(
        in element: AXUIElement,
        clipBounds: CGRect,
        depth: Int,
        maxDepth: Int,
        visited: inout Int,
        deadline: CFAbsoluteTime
    ) -> SliderInfo? {
        if depth > maxDepth || visited >= 900 { return nil }
        visited += 1
        if visited % 24 == 0 && CFAbsoluteTimeGetCurrent() >= deadline { return nil }

        let role = stringAttribute(element, kAXRoleAttribute) ?? ""
        if role == "AXSlider", let rawRect = rectAttribute(element) {
            let visible = rawRect.intersection(clipBounds)
            let label = ((stringAttribute(element, kAXTitleAttribute) ?? "") + " " +
                         (stringAttribute(element, kAXDescriptionAttribute) ?? "") + " " +
                         (stringAttribute(element, kAXValueDescriptionAttribute) ?? "")).lowercased()
            let isVolume = label.contains("volume") || label.contains("ses düzeyi") || label.contains("ses seviye")
            let looksLikeVideoBar = !isVolume && (visible.width >= 160 || label.contains("seek") || label.contains("timeline") || label.contains("zaman") || label.contains("progress") || label.contains("ilerleme"))
            if !visible.isNull && visible.width >= 120 && looksLikeVideoBar {
                var maxRef: CFTypeRef?
                var valRef: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(element, kAXMaxValueAttribute as CFString, &maxRef)
                _ = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valRef)
                var maxVal = (maxRef as? NSNumber)?.doubleValue ?? 0
                var curVal = (valRef as? NSNumber)?.doubleValue ?? 0

                // Fallback: parse duration from AXValueDescription (e.g. "2:15 of 18:40" or "2 Minutes 15 Seconds of 18 Minutes 40 Seconds")
                if maxVal <= 10, let desc = stringAttribute(element, kAXValueDescriptionAttribute) {
                    let parsed = Self.parseSliderTimeRange(from: desc)
                    if parsed.maxSeconds > 10 {
                        maxVal = parsed.maxSeconds
                        if parsed.currentSeconds >= 0 {
                            curVal = parsed.currentSeconds
                        }
                    }
                }
                if maxVal > 10 {
                    return SliderInfo(frame: visible, currentValue: curVal, maxValue: maxVal)
                }
            }
        }
        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
           let children = childrenRef as? [AXUIElement] {
            for child in children.prefix(75) {
                if visited >= 900 { break }
                if visited % 24 == 0 && CFAbsoluteTimeGetCurrent() >= deadline { break }
                if let found = searchSlider(in: child, clipBounds: clipBounds, depth: depth + 1, maxDepth: maxDepth, visited: &visited, deadline: deadline) {
                    return found
                }
            }
        }
        return nil
    }

    /// Parses current/total seconds from browser AXSlider `AXValueDescription` strings like
    /// `"2:15 of 18:40"`, `"02:15 / 18:40"`, or `"1 Hour 2 Minutes 5 Seconds of 1 Hour 30 Minutes"`.
    public static func parseSliderTimeRange(from text: String) -> (currentSeconds: Double, maxSeconds: Double) {
        let lower = text.lowercased()
        // Pattern 1: colon-separated timestamps e.g. "2:15 / 18:40" or "1:02:15 of 1:30:00"
        if let regex = try? NSRegularExpression(pattern: #"\b(?:(\d{1,2}):)?(\d{1,2}):(\d{2})\b"#) {
            let ns = lower as NSString
            let matches = regex.matches(in: lower, range: NSRange(location: 0, length: ns.length))
            let secs: [Double] = matches.map { m in
                let h = m.range(at: 1).location != NSNotFound ? (Double(ns.substring(with: m.range(at: 1))) ?? 0) : 0
                let min = Double(ns.substring(with: m.range(at: 2))) ?? 0
                let sec = Double(ns.substring(with: m.range(at: 3))) ?? 0
                return h * 3600 + min * 60 + sec
            }
            if secs.count >= 2 {
                return (secs[0], secs[1])
            } else if secs.count == 1 {
                return (0, secs[0])
            }
        }
        // Pattern 2: YouTube ARIA words ("2 Minutes 15 Seconds of 18 Minutes 40 Seconds" or Turkish "18 dakika 40 saniye")
        let sepParts = lower.components(separatedBy: " of ")
        if sepParts.count == 2 {
            return (parseNaturalDurationSeconds(sepParts[0]), parseNaturalDurationSeconds(sepParts[1]))
        }
        let trParts = lower.components(separatedBy: " / ")
        if trParts.count == 2 {
            return (parseNaturalDurationSeconds(trParts[0]), parseNaturalDurationSeconds(trParts[1]))
        }
        return (0, 0)
    }

    private static func parseNaturalDurationSeconds(_ part: String) -> Double {
        var total = 0.0
        let patterns: [(String, Double)] = [
            (#"(\d+)\s*(?:hours?|hr|saat)"#, 3600),
            (#"(\d+)\s*(?:minutes?|mins?|dakika|dk)"#, 60),
            (#"(\d+)\s*(?:seconds?|secs?|saniye|sn)"#, 1)
        ]
        for (pat, mult) in patterns {
            if let regex = try? NSRegularExpression(pattern: pat) {
                let ns = part as NSString
                if let m = regex.firstMatch(in: part, range: NSRange(location: 0, length: ns.length)),
                   let val = Double(ns.substring(with: m.range(at: 1))) {
                    total += val * mult
                }
            }
        }
        return total
    }

    private func stringAttribute(_ element: AXUIElement, _ attr: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private func rectAttribute(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, let sizeVal = sizeRef else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posVal as! AXValue, .cgPoint, &point)
        AXValueGetValue(sizeVal as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    /// Chromium browsers (Google Chrome, Arc, Brave, Edge) and Electron apps do NOT expose their
    /// internal web-page Accessibility tree (search inputs, buttons, links) until `AXEnhancedUserInterface` is enabled.
    private static let chromiumOrElectronBundlePrefixes: [String] = [
        "com.google.Chrome",
        "company.thebrowser.Browser",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "com.operasoftware",
        "com.vivaldi",
        "com.microsoft.VSCode",
        "com.todesktop",
        "com.hnc.Discord",
        "com.tinyspeck.slackmacgap",
        "com.spotify.client",
        "md.obsidian",
        "notion.id",
        "com.figma.Desktop"
    ]

    private static func enableEnhancedAccessibilityIfNeeded(axApp: AXUIElement, bundleID: String?) {
        guard let bundleID else { return }
        if chromiumOrElectronBundlePrefixes.contains(where: { bundleID.hasPrefix($0) }) {
            AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXTextField", "AXTextArea", "AXSearchField", "AXSecureTextField",
        "AXCheckBox", "AXSwitch", "AXToggle", "AXRadioButton", "AXPopUpButton", "AXMenuItem",
        "AXLink", "AXTab", "AXComboBox", "AXSlider", "AXDisclosureTriangle"
    ]
}
