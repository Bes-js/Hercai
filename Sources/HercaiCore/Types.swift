import Foundation
import CoreGraphics

/// Where Hercai's primary menu anchor lives: classic macOS Menu Bar Tray icon or fused Dynamic Island notch wings.
public enum HercaiPresentationMode: String, CaseIterable, Codable, Equatable, Sendable {
    case trayMenu
    case dynamicIsland

    public var displayTitle: String {
        switch self {
        case .trayMenu: return "Tray Menü"
        case .dynamicIsland: return "Dinamik Ada"
        }
    }

    public func localizedTitle(language: String) -> String {
        HercaiL10n.t(displayTitle, lang: language)
    }
}

public enum AgentState: Equatable, Sendable {
    case idle
    case listening
    case thinking
    case acting(String)
    case awaitingApproval(AgentAction)
    case paused
    case error(String)

    public var displayTitle: String {
        switch self {
        case .idle: return "Hazır"
        case .listening: return "Dinliyor..."
        case .thinking: return "Düşünüyor..."
        case .acting(let label): return label
        case .awaitingApproval: return "Onay Bekleniyor"
        case .paused: return "Duraklatıldı"
        case .error(let msg): return "Hata: \(msg)"
        }
    }

    public func localizedTitle(language: String) -> String {
        switch self {
        case .idle: return HercaiL10n.t("Hazır", lang: language)
        case .listening: return HercaiL10n.t("Dinliyor...", lang: language)
        case .thinking: return HercaiL10n.t("Düşünüyor...", lang: language)
        case .acting(let label): return label
        case .awaitingApproval: return HercaiL10n.t("Onay Bekleniyor", lang: language)
        case .paused: return HercaiL10n.t("Duraklatıldı", lang: language)
        case .error(let msg): return "\(HercaiL10n.t("Hata", lang: language)): \(msg)"
        }
    }

    public var isBusy: Bool {
        switch self {
        case .thinking, .acting, .awaitingApproval: return true
        default: return false
        }
    }
}

public struct UIElementNode: Codable, Identifiable, Equatable, Sendable {
    public let id: Int
    public let role: String
    public let label: String
    public let value: String?
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let isSecure: Bool

    public init(
        id: Int,
        role: String,
        label: String,
        value: String? = nil,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        isSecure: Bool = false
    ) {
        self.id = id
        self.role = role
        self.label = label
        self.value = value
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.isSecure = isSecure
    }

    public var center: CGPoint {
        CGPoint(x: x + width / 2.0, y: y + height / 2.0)
    }

    public var rect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

public struct ScreenContext: Sendable {
    public let appName: String
    public let bundleIdentifier: String?
    public let windowTitle: String
    public let browserURL: String?
    public let screenSize: CGSize
    public let windowFrame: CGRect?
    public let webAreaFrame: CGRect?
    public let displayFrame: CGRect?
    public let isPrivacyMasked: Bool
    public let elements: [UIElementNode]
    public let perceptionSources: [String]
    public let scrollHint: String?
    public let jpegData: Data?
    public let capturedAt: Date

    public init(
        appName: String,
        bundleIdentifier: String?,
        windowTitle: String,
        browserURL: String? = nil,
        screenSize: CGSize,
        windowFrame: CGRect? = nil,
        webAreaFrame: CGRect? = nil,
        displayFrame: CGRect? = nil,
        isPrivacyMasked: Bool,
        elements: [UIElementNode],
        perceptionSources: [String] = ["AX"],
        scrollHint: String? = nil,
        jpegData: Data? = nil,
        capturedAt: Date = Date()
    ) {
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.windowTitle = windowTitle
        self.browserURL = browserURL
        self.screenSize = screenSize
        self.windowFrame = windowFrame
        self.webAreaFrame = webAreaFrame
        self.displayFrame = displayFrame
        self.isPrivacyMasked = isPrivacyMasked
        self.elements = elements
        self.perceptionSources = perceptionSources
        self.scrollHint = scrollHint
        self.jpegData = jpegData
        self.capturedAt = capturedAt
    }

    public func compactSummaryJSON() -> String {
        struct CompactPayload: Encodable {
            let app: String
            let window: String
            let privacyMasked: Bool
            let elements: [UIElementNode]
        }
        let payload = CompactPayload(
            app: appName,
            window: windowTitle,
            privacyMasked: isPrivacyMasked,
            elements: isPrivacyMasked ? [] : Array(elements.prefix(60))
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }

    /// Ultra-compact, spatially grounded representation of the desktop (AX + Browser DOM + Local OCR)
    /// with normalized `0..1000` element center coordinates & dimensions so the AI always knows WHERE every control sits.
    public func compactPromptDescription(maxElements: Int = 65) -> String {
        if isPrivacyMasked {
            return """
            Active App: \(appName)
            Window: [PRIVACY SHIELD ACTIVE - sensitive password/security view hidden]
            Visible UI Elements: (none - hidden for privacy)
            """
        }

        var lines: [String] = [
            "Active App: \(appName)",
            "Window: \(windowTitle.isEmpty ? "(untitled)" : windowTitle)"
        ]
        if let browserURL, !browserURL.isEmpty {
            lines.append("Browser URL: \(browserURL)")
        }
        let disp = displayFrame ?? CGRect(origin: .zero, size: screenSize)
        let dispW = max(1.0, disp.width)
        let dispH = max(1.0, disp.height)
        lines.append("Perception: \(perceptionSources.joined(separator: " + ")) (screen \(Int(dispW))x\(Int(dispH)), aspect \(String(format: "%.2f", dispW / dispH)):1)")
        if let win = windowFrame {
            let minX = Int(max(0, min(1000, ((win.minX - disp.minX) / dispW) * 1000.0)).rounded())
            let maxX = Int(max(0, min(1000, ((win.maxX - disp.minX) / dispW) * 1000.0)).rounded())
            let minY = Int(max(0, min(1000, ((win.minY - disp.minY) / dispH) * 1000.0)).rounded())
            let maxY = Int(max(0, min(1000, ((win.maxY - disp.minY) / dispH) * 1000.0)).rounded())
            lines.append("Active Window Canvas Bounds (0..1000): x=\(minX)..\(maxX), y=\(minY)..\(maxY)")
        }

        if let scrollHint, !scrollHint.isEmpty {
            lines.append("Scroll State: \(scrollHint)")
        }

        let visible = Array(elements.prefix(maxElements))
        if visible.isEmpty {
            lines.append("Visible UI Elements: (none)")
        } else {
            lines.append("Visible UI Elements — @(x,y,w×h) in 0..1000 screen coords (use ONLY these integer IDs for clickElement):")
            for el in visible {
                let cx = Int(max(0, min(1000, ((el.center.x - disp.minX) / dispW) * 1000.0)).rounded())
                let cy = Int(max(0, min(1000, ((el.center.y - disp.minY) / dispH) * 1000.0)).rounded())
                let nw = Int(max(1, min(1000, (el.width / dispW) * 1000.0)).rounded())
                let nh = Int(max(1, min(1000, (el.height / dispH) * 1000.0)).rounded())
                if let val = el.value, !val.isEmpty, val != el.label {
                    lines.append("  id=\(el.id) | \(el.role) | \"\(el.label)\" @(\(cx),\(cy),\(nw)x\(nh)) (value: \"\(val)\")")
                } else {
                    lines.append("  id=\(el.id) | \(el.role) | \"\(el.label)\" @(\(cx),\(cy),\(nw)x\(nh))")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Lightweight deterministic fingerprint of the current desktop state so Hercai can immediately detect
    /// when a click, shortcut, or wait produced ZERO visible change and automatically pivot to another strategy!
    public var stateFingerprint: String {
        let topElements = elements.prefix(18).map { el in
            "\(el.role)|\(el.label)|\(el.value ?? "")|\(Int(el.x / 12))|\(Int(el.y / 12))"
        }.joined(separator: ";")
        return [
            bundleIdentifier ?? appName,
            windowTitle,
            browserURL ?? "",
            scrollHint ?? "",
            String(elements.count),
            topElements
        ].joined(separator: "||")
    }
}

public enum ActionRiskLevel: String, Codable, Sendable {
    case low
    case medium
    case high

    public var localizedLabel: String {
        switch self {
        case .low: return "Düşük Risk"
        case .medium: return "Orta Risk"
        case .high: return "Yüksek Risk (Onay Gerekli)"
        }
    }
}

/// 3-tier execution approval policy controlling when Hercai asks for confirmation beside the AI cursor.
public enum ExecutionPermissionMode: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case requestReview
    case auto
    case turbo

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .requestReview: return "Onay İste"
        case .auto: return "Otomatik"
        case .turbo: return "Turbo"
        }
    }

    public var subtitle: String {
        switch self {
        case .requestReview: return "Hassas işlemlerden ve tıklamalardan önce onay ister."
        case .auto: return "Normal işlemleri yapar; riskli komutlarda onay ister."
        case .turbo: return "Tüm komutları kısıtlama olmadan doğrudan çalıştırır."
        }
    }

    public var symbolName: String {
        switch self {
        case .requestReview: return "lock"
        case .auto: return "shield"
        case .turbo: return "exclamationmark.shield"
        }
    }

    public func requiresApproval(for risk: ActionRiskLevel) -> Bool {
        switch self {
        case .requestReview:
            return risk == .medium || risk == .high
        case .auto:
            return risk == .high
        case .turbo:
            return false
        }
    }
}

public enum AgentAction: Codable, Equatable, Sendable {
    case clickElement(id: Int, label: String?)
    case clickPoint(x: Double, y: Double)
    case doubleClickPoint(x: Double, y: Double)
    case hoverPoint(x: Double, y: Double)
    case drag(fromX: Double, fromY: Double, toX: Double, toY: Double)
    case drawPath(points: [[Double]], closePath: Bool)
    case drawStrokes(strokes: [[[Double]]], closePaths: [Bool])
    case drawShape(shape: String, cx: Double, cy: Double, rx: Double, ry: Double, startDeg: Double, endDeg: Double)
    case drawSVG(svg: String, width: Double?, height: Double?)
    case seekVideo(seconds: Int)
    case domClick(query: String)
    case domType(query: String, text: String, submit: Bool)
    case typeText(text: String)
    case pressShortcut(keys: [String])
    case scroll(deltaX: Double, deltaY: Double)
    case openApp(name: String)
    case openURL(url: String, app: String?)
    case systemControl(command: String, value: Int?)
    case createNote(title: String, body: String)
    case createReminder(title: String, due: String?)
    case runShortcut(name: String, input: String?)
    case draftMail(to: String, subject: String, body: String)
    case createCalendarEvent(title: String, startText: String, durationMinutes: Int)
    case findFiles(query: String, revealFirst: Bool)
    case callMCPTool(server: String, tool: String, argumentsJSON: String)
    case wait(milliseconds: Int)
    case requestScreenshot(reason: String)
    case highlightElement(id: Int, note: String)
    case speak(text: String)
    case runShell(command: String)
    case done(summary: String)

    public var summary: String {
        localizedSummary(language: "en-US")
    }

    public func localizedSummary(language: String) -> String {
        func L(_ tr: String) -> String { HercaiL10n.t(tr, lang: language) }
        switch self {
        case .clickElement(let id, let label):
            return "\(L("Öğeye tıkla")): \(label ?? "#\(id)")"
        case .clickPoint(let x, let y):
            return "\(L("Noktaya tıkla")) (\(Int(x)), \(Int(y)))"
        case .doubleClickPoint(let x, let y):
            return "\(L("Çift tıkla")) (\(Int(x)), \(Int(y)))"
        case .hoverPoint(let x, let y):
            return "\(L("Üzerine gel")) (\(Int(x)), \(Int(y)))"
        case .drag(let fx, let fy, let tx, let ty):
            return "\(L("Sürükle")) (\(Int(fx)), \(Int(fy))) → (\(Int(tx)), \(Int(ty)))"
        case .drawPath(let pts, _):
            return "\(L("Çiz")) (\(pts.count))"
        case .drawStrokes(let strokes, _):
            return "\(L("Çizim")) (\(strokes.count))"
        case .drawShape(let shape, let cx, let cy, _, _, _, _):
            return "\(L("Şekil çiz")): \(shape) (\(Int(cx)),\(Int(cy)))"
        case .drawSVG:
            return L("Profesyonel vektör çizim yerleştiriliyor")
        case .seekVideo(let seconds):
            let m = max(0, seconds) / 60
            let s = max(0, seconds) % 60
            return String(format: "%@: %d:%02d", L("Videoyu sar"), m, s)
        case .domClick(let query):
            if query == "__skip_ad__" { return L("Reklamı atla") }
            return "\(L("Sayfada tıkla")): \(query)"
        case .domType(let query, let text, _):
            let preview = text.count > 30 ? String(text.prefix(30)) + "…" : text
            return "\(L("Sayfada yaz")) (\(query)): \"\(preview)\""
        case .typeText(let text):
            let preview = text.count > 40 ? String(text.prefix(40)) + "…" : text
            return "\(L("Metin yaz")): \"\(preview)\""
        case .pressShortcut(let keys):
            return "\(L("Kısayol")): \(keys.joined(separator: "+"))"
        case .scroll(_, let dy):
            return dy >= 0 ? L("Yukarı kaydır") : L("Aşağı kaydır")
        case .openApp(let name):
            return "\(L("Uygulama aç")): \(name)"
        case .openURL(let url, let app):
            if let app, !app.isEmpty {
                return "\(app): \(url)"
            }
            return "\(L("Bağlantıyı aç")): \(url)"
        case .systemControl(let cmd, let val):
            if let val { return "\(L("Sistem")): \(cmd) (\(val))" }
            return "\(L("Sistem")): \(cmd)"
        case .createNote(let title, _):
            return "\(L("Not oluştur")): \(title)"
        case .createReminder(let title, _):
            return "\(L("Hatırlatıcı ekle")): \(title)"
        case .runShortcut(let name, _):
            return "\(L("Kestirme çalıştır")): \(name)"
        case .draftMail(let to, let subject, _):
            return "\(L("Mail taslağı")): \(to.isEmpty ? subject : to)"
        case .createCalendarEvent(let title, _, _):
            return "\(L("Takvim etkinliği")): \(title)"
        case .findFiles(let query, _):
            return "\(L("Dosya ara")): \(query)"
        case .callMCPTool(let server, let tool, _):
            return "MCP: \(server).\(tool)"
        case .wait(let ms):
            return "\(L("Bekle")) (\(ms) ms)"
        case .requestScreenshot(let reason):
            return "\(L("Ekran görüntüsü isteniyor")): \(reason)"
        case .highlightElement(_, let note):
            return "\(L("Göster")): \(note)"
        case .speak(let text):
            return "\(L("Yanıt")): \(text)"
        case .runShell(let cmd):
            return "\(L("Terminal komutu")): \(cmd)"
        case .done(let summary):
            return "\(L("Tamamlandı")): \(summary)"
        }
    }

    public var riskLevel: ActionRiskLevel {
        switch self {
        case .scroll, .hoverPoint, .highlightElement, .speak, .wait, .requestScreenshot, .findFiles, .done:
            return .low
        case .runShell:
            return .high
        case .systemControl(let cmd, _):
            let lower = cmd.lowercased()
            if lower.contains("trash") || lower.contains("shutdown") || lower.contains("restart") {
                return .high
            }
            return .low
        case .clickElement(_, let label):
            if let lower = label?.lowercased(), Self.highRiskKeywords.contains(where: { lower.contains($0) }) {
                return .high
            }
            return .medium
        case .domClick(let query):
            let lower = query.lowercased()
            if Self.highRiskKeywords.contains(where: { lower.contains($0) }) {
                return .high
            }
            return .medium
        case .clickPoint, .doubleClickPoint, .drag, .drawPath, .drawStrokes, .drawShape, .drawSVG, .seekVideo, .domType, .typeText, .pressShortcut, .openApp, .openURL, .createNote, .createReminder, .runShortcut, .draftMail, .createCalendarEvent, .callMCPTool:
            return .medium
        }
    }

    private static let highRiskKeywords = [
        "delete", "remove", "trash", "sil", "kaldır", "satın al", "öde", "pay", "purchase",
        "buy", "send", "gönder", "submit", "confirm", "onayla", "erase", "format"
    ]
}

public struct AgentTurn: Codable, Identifiable, Sendable {
    public let id: UUID
    public let role: String
    public let content: String
    public let timestamp: Date

    public init(id: UUID = UUID(), role: String, content: String, timestamp: Date = Date()) {
        self.id = id
        self.role = role
        self.content = content
        self.timestamp = timestamp
    }
}

public struct AgentLogEntry: Identifiable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let category: String
    public let message: String

    public init(id: UUID = UUID(), timestamp: Date = Date(), category: String, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.category = category
        self.message = message
    }
}

/// Complete record of a single request sent to an AI model and the raw response (or error) received.
public struct AIExchangeTrace: Identifiable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let providerName: String
    public let modelName: String
    public let endpointOrCommand: String
    public let requestText: String
    public let responseText: String
    public let statusCode: Int?
    public let durationMs: Int
    public let isError: Bool

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        providerName: String,
        modelName: String,
        endpointOrCommand: String,
        requestText: String,
        responseText: String,
        statusCode: Int? = nil,
        durationMs: Int = 0,
        isError: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.providerName = providerName
        self.modelName = modelName
        self.endpointOrCommand = endpointOrCommand
        self.requestText = requestText
        self.responseText = responseText
        self.statusCode = statusCode
        self.durationMs = durationMs
        self.isError = isError
    }
}

public struct HardwareProfile: Sendable {
    public let chipName: String
    public let totalRAMGB: Int
    public let safeModelRAMBudgetGB: Double

    public init(chipName: String, totalRAMGB: Int, safeModelRAMBudgetGB: Double) {
        self.chipName = chipName
        self.totalRAMGB = totalRAMGB
        self.safeModelRAMBudgetGB = safeModelRAMBudgetGB
    }

    public static func current() -> HardwareProfile {
        let bytes = ProcessInfo.processInfo.physicalMemory
        let totalGB = max(1, Int((Double(bytes) / 1_073_741_824.0).rounded()))
        let safeBudget = max(2.0, Double(totalGB) * 0.55)
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var chip = "Apple Silicon"
        if size > 0 {
            var buffer = [CChar](repeating: 0, count: size)
            if sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 {
                let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                if let decoded = String(bytes: bytes, encoding: .utf8), !decoded.isEmpty {
                    chip = decoded
                }
            }
        }
        return HardwareProfile(
            chipName: chip,
            totalRAMGB: totalGB,
            safeModelRAMBudgetGB: safeBudget
        )
    }
}

/// On-screen Skydive-style guidance annotation (glowing frame + curved arrow + floating note).
public struct ScreenAnnotation: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let targetRect: CGRect
    public let note: String
    public let stepNumber: Int?
    public let createdAt: Date
    public let duration: Double

    public init(
        id: UUID = UUID(),
        targetRect: CGRect,
        note: String,
        stepNumber: Int? = nil,
        createdAt: Date = Date(),
        duration: Double = 7.0
    ) {
        self.id = id
        self.targetRect = targetRect
        self.note = note
        self.stepNumber = stepNumber
        self.createdAt = createdAt
        self.duration = duration
    }
}

/// User-customizable single-phrase automation routine (e.g. "Toplantı modu", "Çalışma modu").
public struct HercaiRoutine: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var triggerPhrase: String
    public var steps: [String]
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        triggerPhrase: String,
        steps: [String],
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.triggerPhrase = triggerPhrase
        self.steps = steps
        self.isEnabled = isEnabled
    }

    public func matches(command: String) -> Bool {
        guard isEnabled else { return false }
        let normalizedCmd = command
            .lowercased(with: Locale(identifier: "tr_TR"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTrigger = triggerPhrase
            .lowercased(with: Locale(identifier: "tr_TR"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedTrigger.isEmpty else { return false }
        return normalizedCmd == normalizedTrigger || normalizedCmd.contains(normalizedTrigger)
    }

    public static let defaults: [HercaiRoutine] = [
        HercaiRoutine(
            name: "Toplantı Modu",
            triggerPhrase: "toplantı modu",
            steps: ["system:mute", "openApp:Calendar"]
        ),
        HercaiRoutine(
            name: "Çalışma Modu",
            triggerPhrase: "çalışma modu",
            steps: ["system:volume_set:30", "openApp:Safari"]
        ),
        HercaiRoutine(
            name: "Mola Modu",
            triggerPhrase: "mola modu",
            steps: ["system:media_play_pause", "url:https://www.youtube.com"]
        )
    ]
}

/// Matches active macOS apps against the user's Privacy Shield blacklist so sensitive screens are never captured or sent to AI.
public enum PrivacyBlacklistMatcher {
    public static let defaultBlockedApps: [String] = [
        "1Password",
        "Bitwarden",
        "Keychain Access",
        "Anahtar Zinciri Erişimi",
        "Passwords",
        "Parolalar"
    ]

    public static func isBlocked(appName: String, bundleID: String?, blockedApps: [String]) -> Bool {
        let appLower = appName.lowercased(with: Locale(identifier: "tr_TR"))
        let bundleLower = (bundleID ?? "").lowercased()
        for entry in blockedApps {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let token = trimmed.lowercased(with: Locale(identifier: "tr_TR"))
            if appLower.contains(token) || (!bundleLower.isEmpty && bundleLower.contains(token)) {
                return true
            }
        }
        return false
    }
}

/// Dual-Model Router tier: fast sub-second provider for everyday UI ops vs smart provider for reasoning/vision.
public enum ModelRoutingTier: String, Codable, Equatable, Sendable {
    case fast
    case smart

    public var displayBadge: String {
        switch self {
        case .fast: return "Hızlı"
        case .smart: return "Akıllı"
        }
    }
}

/// Local stdio MCP (Model Context Protocol) server configuration.
public struct MCPServerConfig: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var command: String
    public var args: [String]
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        command: String,
        args: [String] = [],
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.args = args
        self.isEnabled = isEnabled
    }
}

/// Discovered tool exposed by a connected local MCP server.
public struct MCPToolDescriptor: Identifiable, Equatable, Sendable {
    public var id: String { "\(serverName)::\(toolName)" }
    public let serverName: String
    public let toolName: String
    public let description: String

    public init(serverName: String, toolName: String, description: String) {
        self.serverName = serverName
        self.toolName = toolName
        self.description = description
    }
}

/// Open-source shareable `.hercai` Skill / Plugin pack (JSON format stored in Application Support/Hercai/Skills).
public struct HercaiSkill: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var author: String
    public var version: String
    public var description: String
    public var triggers: [String]
    public var instructions: String
    public var routines: [HercaiRoutine]
    public var isEnabled: Bool

    public init(
        id: String,
        name: String,
        author: String = "Hercai",
        version: String = "1.0",
        description: String,
        triggers: [String] = [],
        instructions: String,
        routines: [HercaiRoutine] = [],
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.author = author
        self.version = version
        self.description = description
        self.triggers = triggers
        self.instructions = instructions
        self.routines = routines
        self.isEnabled = isEnabled
    }

    public func isRelevant(for prompt: String) -> Bool {
        guard isEnabled else { return false }
        if triggers.isEmpty { return true }
        let lower = prompt.lowercased(with: Locale(identifier: "tr_TR"))
        return triggers.contains { trigger in
            let t = trigger.lowercased(with: Locale(identifier: "tr_TR")).trimmingCharacters(in: .whitespacesAndNewlines)
            return !t.isEmpty && lower.contains(t)
        }
    }

    public static let starterSkills: [HercaiSkill] = [
        HercaiSkill(
            id: "spotify-dj",
            name: "Spotify & Müzik",
            author: "Hercai",
            version: "1.0",
            description: "Müzik çalma, duraklatma, şarkı geçişi ve ses ayarı",
            triggers: ["spotify", "şarkı", "müzik", "sıradaki", "önceki", "duraklat", "çal"],
            instructions: "For music playback commands, prefer `systemControl` (media_play_pause, media_next, media_prev, volume_set) or opening Spotify directly.",
            routines: [
                HercaiRoutine(name: "Müzik Başlat", triggerPhrase: "müzik aç", steps: ["openApp:Spotify", "system:media_play_pause"])
            ]
        ),
        HercaiSkill(
            id: "dev-workflow",
            name: "Geliştirici & Terminal",
            author: "Hercai",
            version: "1.0",
            description: "Xcode, Terminal, VS Code ve yerel proje dosya arama",
            triggers: ["xcode", "terminal", "kod", "proje", "derle", "github", "dosya bul", "finder"],
            instructions: "For finding local project files, prefer `findFiles` (Spotlight mdfind) instead of manually browsing Finder windows.",
            routines: []
        ),
        HercaiSkill(
            id: "comms-bridge",
            name: "Mail, Takvim & Kestirmeler",
            author: "Hercai",
            version: "1.0",
            description: "Mail taslağı, Takvim etkinliği ve macOS Kestirmeler",
            triggers: ["mail", "e-posta", "eposta", "takvim", "toplantı", "etkinlik", "kestirme", "shortcut"],
            instructions: "For email drafting use `draftMail`, for calendar events use `createCalendarEvent`, and for macOS Shortcuts use `runShortcut` directly instead of clicking menus.",
            routines: []
        )
    ]
}

/// Fast local Turkish/English filler-word cleaner & punctuation polisher for Push-to-Talk Smart Dictation.
public enum SmartDictationCleaner {
    private static let fillerPatterns: [String] = [
        #"(?i)\b(ı+h*|e+h*|a+h*|ö+h*|ş+ey+|ya+ni+|hani|işte|um+|uh+|like,)\b"#,
        #"\s+([.,!?;:])"#
    ]

    public static func cleanLocal(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // Remove common spoken filler words cleanly while keeping real sentences intact
        if let regex = try? NSRegularExpression(pattern: #"(?i)(?:^|\s)(?:ıı+|eee+|şey|hani|um+|uh+)(?=\s|[.,!?]|$)"#) {
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
        }
        // Collapse repeated adjacent words (e.g. "ben ben gidiyorum")
        if let dupRegex = try? NSRegularExpression(pattern: #"(?i)\b(\p{L}+)\s+\1\b"#) {
            let range = NSRange(text.startIndex..., in: text)
            text = dupRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "$1")
        }
        // Collapse whitespace and fix spacing before punctuation
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+([.,!?;:])"#, with: "$1", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // Capitalize first letter (Turkish-aware)
        let first = String(text.prefix(1)).uppercased(with: Locale(identifier: "tr_TR"))
        text = first + text.dropFirst()
        return text
    }
}

/// Supported Text-to-Speech engines: zero-RAM macOS system voices, lightweight local AI models,
/// and 3rd-party neural/cloud TTS services.
public enum TTSEngineID: String, CaseIterable, Codable, Identifiable, Equatable, Sendable {
    case appleSystem
    case edgeNeural
    case supertonicLocal
    case kokoroLocal
    case piperLocal
    case openAITTS
    case elevenLabs

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleSystem: return "macOS Sistem"
        case .edgeNeural: return "Edge Neural (Ücretsiz)"
        case .supertonicLocal: return "Supertonic 3"
        case .kokoroLocal: return "Kokoro-82M"
        case .piperLocal: return "Piper Offline"
        case .openAITTS: return "OpenAI TTS"
        case .elevenLabs: return "ElevenLabs"
        }
    }

    public var shortName: String {
        switch self {
        case .appleSystem: return "macOS"
        case .edgeNeural: return "Edge Neural"
        case .supertonicLocal: return "Supertonic 3"
        case .kokoroLocal: return "Kokoro-82M"
        case .piperLocal: return "Piper"
        case .openAITTS: return "OpenAI TTS"
        case .elevenLabs: return "ElevenLabs"
        }
    }

    public var footprintBadge: String {
        switch self {
        case .appleSystem: return "0 MB"
        case .edgeNeural: return "0 MB · Bulut"
        case .supertonicLocal: return "~300 MB · 31 Dil"
        case .kokoroLocal: return "~350 MB · MLX"
        case .piperLocal: return "~65 MB · Offline"
        case .openAITTS: return "API"
        case .elevenLabs: return "API · Flash"
        }
    }

    public var groupTitle: String {
        switch self {
        case .appleSystem: return "SİSTEM (YERLEŞİK)"
        case .supertonicLocal, .kokoroLocal, .piperLocal: return "YEREL HAFİF AI (M2)"
        case .edgeNeural, .openAITTS, .elevenLabs: return "3. PARTİ & BULUT"
        }
    }

    public var requiresAPIKey: Bool {
        self == .openAITTS || self == .elevenLabs
    }

    public var requiresLocalToolInstall: Bool {
        switch self {
        case .edgeNeural, .supertonicLocal, .kokoroLocal, .piperLocal: return true
        default: return false
        }
    }
}

public struct TTSVoiceOption: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let tag: String

    public init(id: String, name: String, tag: String) {
        self.id = id
        self.name = name
        self.tag = tag
    }
}

public struct TTSSettings: Codable, Equatable, Sendable {
    public var engine: TTSEngineID
    public var voiceIDs: [String: String]
    public var apiKeys: [String: String]
    public var speechRate: Double

    public init(
        engine: TTSEngineID = .appleSystem,
        voiceIDs: [String: String] = [:],
        apiKeys: [String: String] = [:],
        speechRate: Double = 1.0
    ) {
        self.engine = engine
        self.voiceIDs = voiceIDs
        self.apiKeys = apiKeys
        self.speechRate = speechRate
    }

    public func selectedVoiceID(for engine: TTSEngineID, language: String) -> String {
        if let saved = voiceIDs[engine.rawValue], !saved.isEmpty {
            return saved
        }
        return Self.presetVoices(for: engine, language: language).first?.id ?? "auto"
    }

    public mutating func setVoiceID(_ voiceID: String, for engine: TTSEngineID) {
        voiceIDs[engine.rawValue] = voiceID
    }

    public func apiKey(for engine: TTSEngineID) -> String {
        apiKeys[engine.rawValue] ?? ""
    }

    public mutating func setAPIKey(_ key: String, for engine: TTSEngineID) {
        apiKeys[engine.rawValue] = key
    }

    /// Language-aware curated female & male voices for each TTS engine across all 22 supported languages.
    public static func presetVoices(for engine: TTSEngineID, language: String) -> [TTSVoiceOption] {
        let langPrefix = HercaiL10n.resolvedCode(for: language)
        switch engine {
        case .appleSystem:
            return [TTSVoiceOption(id: "auto", name: HercaiL10n.t("Otomatik En İyi", lang: language), tag: HercaiL10n.t("Sistem", lang: language))]

        case .edgeNeural:
            switch langPrefix {
            case "tr":
                return [
                    TTSVoiceOption(id: "tr-TR-EmelNeural", name: "Emel Neural", tag: "F · TR"),
                    TTSVoiceOption(id: "tr-TR-AhmetNeural", name: "Ahmet Neural", tag: "M · TR"),
                    TTSVoiceOption(id: "en-US-AvaMultilingualNeural", name: "Ava Multilingual", tag: "F · Multi")
                ]
            case "de":
                return [
                    TTSVoiceOption(id: "de-DE-KatjaNeural", name: "Katja Neural", tag: "F · DE"),
                    TTSVoiceOption(id: "de-DE-AmalaNeural", name: "Amala Neural", tag: "F · DE"),
                    TTSVoiceOption(id: "de-DE-ConradNeural", name: "Conrad Neural", tag: "M · DE")
                ]
            case "fr":
                return [
                    TTSVoiceOption(id: "fr-FR-DeniseNeural", name: "Denise Neural", tag: "F · FR"),
                    TTSVoiceOption(id: "fr-FR-EloiseNeural", name: "Eloise Neural", tag: "F · FR"),
                    TTSVoiceOption(id: "fr-FR-HenriNeural", name: "Henri Neural", tag: "M · FR")
                ]
            case "es":
                return [
                    TTSVoiceOption(id: "es-ES-ElviraNeural", name: "Elvira Neural", tag: "F · ES"),
                    TTSVoiceOption(id: "es-MX-DaliaNeural", name: "Dalia Neural", tag: "F · MX"),
                    TTSVoiceOption(id: "es-ES-AlvaroNeural", name: "Alvaro Neural", tag: "M · ES")
                ]
            case "it":
                return [
                    TTSVoiceOption(id: "it-IT-ElsaNeural", name: "Elsa Neural", tag: "F · IT"),
                    TTSVoiceOption(id: "it-IT-IsabellaNeural", name: "Isabella Neural", tag: "F · IT"),
                    TTSVoiceOption(id: "it-IT-DiegoNeural", name: "Diego Neural", tag: "M · IT")
                ]
            case "pt":
                return [
                    TTSVoiceOption(id: "pt-BR-FranciscaNeural", name: "Francisca Neural", tag: "F · BR"),
                    TTSVoiceOption(id: "pt-PT-RaquelNeural", name: "Raquel Neural", tag: "F · PT"),
                    TTSVoiceOption(id: "pt-BR-AntonioNeural", name: "Antonio Neural", tag: "M · BR")
                ]
            case "nl":
                return [
                    TTSVoiceOption(id: "nl-NL-ColetteNeural", name: "Colette Neural", tag: "F · NL"),
                    TTSVoiceOption(id: "nl-NL-FennaNeural", name: "Fenna Neural", tag: "F · NL"),
                    TTSVoiceOption(id: "nl-NL-MaartenNeural", name: "Maarten Neural", tag: "M · NL")
                ]
            case "pl":
                return [
                    TTSVoiceOption(id: "pl-PL-ZofiaNeural", name: "Zofia Neural", tag: "F · PL"),
                    TTSVoiceOption(id: "pl-PL-MarekNeural", name: "Marek Neural", tag: "M · PL")
                ]
            case "ru":
                return [
                    TTSVoiceOption(id: "ru-RU-SvetlanaNeural", name: "Svetlana Neural", tag: "F · RU"),
                    TTSVoiceOption(id: "ru-RU-DariyaNeural", name: "Dariya Neural", tag: "F · RU"),
                    TTSVoiceOption(id: "ru-RU-DmitryNeural", name: "Dmitry Neural", tag: "M · RU")
                ]
            case "uk":
                return [
                    TTSVoiceOption(id: "uk-UA-PolinaNeural", name: "Polina Neural", tag: "F · UA"),
                    TTSVoiceOption(id: "uk-UA-OstapNeural", name: "Ostap Neural", tag: "M · UA")
                ]
            case "ar":
                return [
                    TTSVoiceOption(id: "ar-SA-ZariyahNeural", name: "Zariyah Neural", tag: "F · AR"),
                    TTSVoiceOption(id: "ar-SA-HamedNeural", name: "Hamed Neural", tag: "M · AR")
                ]
            case "hi":
                return [
                    TTSVoiceOption(id: "hi-IN-SwaraNeural", name: "Swara Neural", tag: "F · HI"),
                    TTSVoiceOption(id: "hi-IN-MadhurNeural", name: "Madhur Neural", tag: "M · HI")
                ]
            case "zh":
                return [
                    TTSVoiceOption(id: "zh-CN-XiaoxiaoNeural", name: "Xiaoxiao Neural", tag: "F · ZH"),
                    TTSVoiceOption(id: "zh-CN-XiaoyiNeural", name: "Xiaoyi Neural", tag: "F · ZH"),
                    TTSVoiceOption(id: "zh-CN-YunxiNeural", name: "Yunxi Neural", tag: "M · ZH")
                ]
            case "ja":
                return [
                    TTSVoiceOption(id: "ja-JP-NanamiNeural", name: "Nanami Neural", tag: "F · JP"),
                    TTSVoiceOption(id: "ja-JP-KeitaNeural", name: "Keita Neural", tag: "M · JP")
                ]
            case "ko":
                return [
                    TTSVoiceOption(id: "ko-KR-SunHiNeural", name: "Sun-Hi Neural", tag: "F · KR"),
                    TTSVoiceOption(id: "ko-KR-InJoonNeural", name: "InJoon Neural", tag: "M · KR")
                ]
            case "sv":
                return [
                    TTSVoiceOption(id: "sv-SE-SofieNeural", name: "Sofie Neural", tag: "F · SE"),
                    TTSVoiceOption(id: "sv-SE-MattiasNeural", name: "Mattias Neural", tag: "M · SE")
                ]
            case "da":
                return [
                    TTSVoiceOption(id: "da-DK-ChristelNeural", name: "Christel Neural", tag: "F · DK"),
                    TTSVoiceOption(id: "da-DK-JeppeNeural", name: "Jeppe Neural", tag: "M · DK")
                ]
            case "no":
                return [
                    TTSVoiceOption(id: "nb-NO-PernilleNeural", name: "Pernille Neural", tag: "F · NO"),
                    TTSVoiceOption(id: "nb-NO-FinnNeural", name: "Finn Neural", tag: "M · NO")
                ]
            case "vi":
                return [
                    TTSVoiceOption(id: "vi-VN-HoaiMyNeural", name: "HoaiMy Neural", tag: "F · VN"),
                    TTSVoiceOption(id: "vi-VN-NamMinhNeural", name: "NamMinh Neural", tag: "M · VN")
                ]
            case "id":
                return [
                    TTSVoiceOption(id: "id-ID-GadisNeural", name: "Gadis Neural", tag: "F · ID"),
                    TTSVoiceOption(id: "id-ID-ArdiNeural", name: "Ardi Neural", tag: "M · ID")
                ]
            default:
                return [
                    TTSVoiceOption(id: "en-US-AvaMultilingualNeural", name: "Ava Neural", tag: "F · EN"),
                    TTSVoiceOption(id: "en-US-JennyNeural", name: "Jenny Neural", tag: "F · EN"),
                    TTSVoiceOption(id: "en-US-AriaNeural", name: "Aria Neural", tag: "F · EN"),
                    TTSVoiceOption(id: "en-GB-SoniaNeural", name: "Sonia Neural", tag: "F · UK"),
                    TTSVoiceOption(id: "en-US-GuyNeural", name: "Guy Neural", tag: "M · EN")
                ]
            }

        case .supertonicLocal:
            return [
                TTSVoiceOption(id: "F1", name: "Supertonic F1", tag: "F · Warm"),
                TTSVoiceOption(id: "F2", name: "Supertonic F2", tag: "F · Clear"),
                TTSVoiceOption(id: "F3", name: "Supertonic F3", tag: "F · Soft"),
                TTSVoiceOption(id: "F4", name: "Supertonic F4", tag: "F · Bright"),
                TTSVoiceOption(id: "F5", name: "Supertonic F5", tag: "F · Natural"),
                TTSVoiceOption(id: "M1", name: "Supertonic M1", tag: "M")
            ]

        case .kokoroLocal:
            return [
                TTSVoiceOption(id: "af_heart", name: "Heart", tag: "F · Warm"),
                TTSVoiceOption(id: "af_bella", name: "Bella", tag: "F · Natural"),
                TTSVoiceOption(id: "af_nova", name: "Nova", tag: "F · Clear"),
                TTSVoiceOption(id: "af_sky", name: "Sky", tag: "F · Soft"),
                TTSVoiceOption(id: "am_adam", name: "Adam", tag: "M")
            ]

        case .piperLocal:
            switch langPrefix {
            case "tr":
                return [
                    TTSVoiceOption(id: "tr_TR-dfki-medium", name: "DFKI Türkçe", tag: "Offline · TR"),
                    TTSVoiceOption(id: "tr_TR-fahrettin-medium", name: "Fahrettin", tag: "M · TR")
                ]
            case "de":
                return [
                    TTSVoiceOption(id: "de_DE-eva_k-x_low", name: "Eva", tag: "F · DE"),
                    TTSVoiceOption(id: "de_DE-thorsten-medium", name: "Thorsten", tag: "M · DE")
                ]
            case "fr":
                return [
                    TTSVoiceOption(id: "fr_FR-siwis-medium", name: "Siwis", tag: "F · FR"),
                    TTSVoiceOption(id: "fr_FR-upmc-medium", name: "UPMC", tag: "F · FR")
                ]
            case "es":
                return [
                    TTSVoiceOption(id: "es_ES-sharvard-medium", name: "Sharvard", tag: "F · ES"),
                    TTSVoiceOption(id: "es_ES-davefx-medium", name: "DaveFX", tag: "M · ES")
                ]
            case "it":
                return [TTSVoiceOption(id: "it_IT-paola-medium", name: "Paola", tag: "F · IT")]
            case "pt":
                return [TTSVoiceOption(id: "pt_BR-faber-medium", name: "Faber", tag: "M · BR")]
            case "nl":
                return [TTSVoiceOption(id: "nl_NL-mls-medium", name: "MLS Dutch", tag: "Offline · NL")]
            case "pl":
                return [TTSVoiceOption(id: "pl_PL-gosia-medium", name: "Gosia", tag: "F · PL")]
            case "ru":
                return [TTSVoiceOption(id: "ru_RU-irina-medium", name: "Irina", tag: "F · RU")]
            case "uk":
                return [TTSVoiceOption(id: "uk_UA-lada-x_low", name: "Lada", tag: "F · UA")]
            case "ar":
                return [TTSVoiceOption(id: "ar_JO-kareem-medium", name: "Kareem", tag: "M · AR")]
            case "zh":
                return [TTSVoiceOption(id: "zh_CN-huayan-medium", name: "Huayan", tag: "F · ZH")]
            case "sv":
                return [TTSVoiceOption(id: "sv_SE-nst-medium", name: "NST", tag: "Offline · SE")]
            case "da":
                return [TTSVoiceOption(id: "da_DK-talesyntese-medium", name: "Talesyntese", tag: "Offline · DK")]
            case "no":
                return [TTSVoiceOption(id: "no_NO-talesyntese-medium", name: "Talesyntese", tag: "Offline · NO")]
            case "vi":
                return [TTSVoiceOption(id: "vi_VN-vais1000-medium", name: "VAIS1000", tag: "F · VN")]
            default:
                return [
                    TTSVoiceOption(id: "en_US-amy-medium", name: "Amy", tag: "F · EN"),
                    TTSVoiceOption(id: "en_US-jenny_dioco-medium", name: "Jenny", tag: "F · EN"),
                    TTSVoiceOption(id: "en_US-lessac-medium", name: "Lessac", tag: "Neutral · EN")
                ]
            }

        case .openAITTS:
            return [
                TTSVoiceOption(id: "nova", name: "Nova", tag: "F · Warm"),
                TTSVoiceOption(id: "shimmer", name: "Shimmer", tag: "F · Soft"),
                TTSVoiceOption(id: "coral", name: "Coral", tag: "F · Bright"),
                TTSVoiceOption(id: "sage", name: "Sage", tag: "F · Calm"),
                TTSVoiceOption(id: "alloy", name: "Alloy", tag: "Neutral"),
                TTSVoiceOption(id: "onyx", name: "Onyx", tag: "M")
            ]

        case .elevenLabs:
            return [
                TTSVoiceOption(id: "21m00Tcm4TlvDq8ikWAM", name: "Rachel", tag: "F · Natural"),
                TTSVoiceOption(id: "EXAVITQu4vr4xnSDxMaL", name: "Sarah", tag: "F · Soft"),
                TTSVoiceOption(id: "9BWtsMINqrJLrRacOk9x", name: "Aria", tag: "F · AI"),
                TTSVoiceOption(id: "XB0fDUnXU5powFXDhCwa", name: "Charlotte", tag: "F · Warm"),
                TTSVoiceOption(id: "pNInz6obpgDQGcFmaJgB", name: "Adam", tag: "M")
            ]
        }
    }
}

// MARK: - Two-Stage Wake-Word Detection ("Hercai" gated on lightweight macOS System STT)

public enum WakeWordMatchResult: Equatable, Sendable {
    /// Utterance did not contain the wake word ("Hercai").
    case noWakeWord
    /// User said only the wake word ("Hercai" / "Hey Hercai") — arm the active command window for the selected STT model!
    case wakeWordOnly
    /// User spoke the wake word followed immediately by a command (e.g. "Hercai Safari'yi aç").
    case command(String)
}

public enum WakeWordMatcher {
    public static let patterns: [String] = [
        "hey hercai", "hey herçay", "hey hercay",
        "hercaiye", "hercaiyi", "hercai", "herçay", "hercay",
        "herca", "erçay", "ercai", "herkai", "her kai", "her cay", "fercai", "her chai"
    ]

    /// Evaluates a transcript produced by macOS System STT to decide whether the wake word was spoken.
    public static func evaluate(_ raw: String) -> WakeWordMatchResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .noWakeWord }
        let lower = trimmed.lowercased(with: Locale(identifier: "tr_TR"))
        for wake in patterns {
            if let range = lower.range(of: wake) {
                let after = String(trimmed[range.upperBound...])
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                if after.isEmpty {
                    return .wakeWordOnly
                }
                return .command(after)
            }
        }
        return .noWakeWord
    }

    /// Strips any optional leading wake word if present, returning the cleaned command text.
    public static func stripLeadingWakeWord(_ raw: String) -> String {
        switch evaluate(raw) {
        case .command(let cmd): return cmd
        case .wakeWordOnly: return ""
        case .noWakeWord: return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

// MARK: - Customizable Global & App Keyboard Shortcuts

public struct KeyCombo: Codable, Equatable, Hashable, Sendable {
    /// Carbon modifier bit flags (`cmdKey = 256`, `shiftKey = 512`, `optionKey = 2048`, `controlKey = 4096`).
    public static let cmdMask: UInt32 = 256
    public static let shiftMask: UInt32 = 512
    public static let optionMask: UInt32 = 2048
    public static let controlMask: UInt32 = 4096

    public var keyCode: UInt32
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public var hasCommand: Bool { (modifiers & Self.cmdMask) != 0 }
    public var hasShift: Bool { (modifiers & Self.shiftMask) != 0 }
    public var hasOption: Bool { (modifiers & Self.optionMask) != 0 }
    public var hasControl: Bool { (modifiers & Self.controlMask) != 0 }

    /// Default shortcuts
    public static let defaultAskHercai = KeyCombo(keyCode: 49, modifiers: Self.controlMask)                        // ⌃ Space
    public static let defaultToggleListening = KeyCombo(keyCode: 49, modifiers: Self.controlMask | Self.shiftMask) // ⌃ ⇧ Space
    public static let defaultOpenSettings = KeyCombo(keyCode: 43, modifiers: Self.cmdMask)                         // ⌘ ,
    public static let defaultEmergencyStop = KeyCombo(keyCode: 53, modifiers: 0)                                   // ESC

    public func matches(keyCode: UInt16, control: Bool, option: Bool, shift: Bool, command: Bool) -> Bool {
        UInt32(keyCode) == self.keyCode &&
        control == hasControl &&
        option == hasOption &&
        shift == hasShift &&
        command == hasCommand
    }

    public var displayString: String {
        var parts: [String] = []
        if hasControl { parts.append("⌃") }
        if hasOption { parts.append("⌥") }
        if hasShift { parts.append("⇧") }
        if hasCommand { parts.append("⌘") }
        parts.append(Self.keyName(for: keyCode))
        return parts.joined(separator: " ")
    }

    public static func keyName(for keyCode: UInt32) -> String {
        switch keyCode {
        case 49: return "Space"
        case 53: return "ESC"
        case 36: return "↩"
        case 48: return "Tab"
        case 51: return "⌫"
        case 43: return ","
        case 47: return "."
        case 44: return "/"
        case 41: return ";"
        case 39: return "'"
        case 33: return "["
        case 30: return "]"
        case 27: return "-"
        case 24: return "="
        case 50: return "`"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 122: return "F1"
        case 120: return "F2"
        case 99: return "F3"
        case 118: return "F4"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        case 0: return "A"
        case 11: return "B"
        case 8: return "C"
        case 2: return "D"
        case 14: return "E"
        case 3: return "F"
        case 5: return "G"
        case 4: return "H"
        case 34: return "I"
        case 38: return "J"
        case 40: return "K"
        case 37: return "L"
        case 46: return "M"
        case 45: return "N"
        case 31: return "O"
        case 35: return "P"
        case 12: return "Q"
        case 15: return "R"
        case 1: return "S"
        case 17: return "T"
        case 32: return "U"
        case 9: return "V"
        case 13: return "W"
        case 7: return "X"
        case 16: return "Y"
        case 6: return "Z"
        case 29: return "0"
        case 18: return "1"
        case 19: return "2"
        case 20: return "3"
        case 21: return "4"
        case 23: return "5"
        case 22: return "6"
        case 26: return "7"
        case 28: return "8"
        case 25: return "9"
        default: return "#\(keyCode)"
        }
    }
}

public enum PushToTalkModifier: String, CaseIterable, Codable, Identifiable, Equatable, Sendable {
    case option
    case control
    case rightCommand
    case shift

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .option: return "⌥"
        case .control: return "⌃"
        case .rightCommand: return "Sağ ⌘"
        case .shift: return "⇧"
        }
    }

    public var displayName: String {
        switch self {
        case .option: return "Option ⌥"
        case .control: return "Control ⌃"
        case .rightCommand: return "Sağ ⌘"
        case .shift: return "Shift ⇧"
        }
    }

    public var keyCodes: [Int64] {
        switch self {
        case .option: return [58, 61]
        case .control: return [59, 62]
        case .rightCommand: return [54]
        case .shift: return [56, 60]
        }
    }
}

public struct HercaiShortcutSettings: Codable, Equatable, Sendable {
    public var askHercai: KeyCombo
    public var toggleListening: KeyCombo
    public var openSettings: KeyCombo
    public var emergencyStop: KeyCombo
    public var pushToTalkModifier: PushToTalkModifier

    public init(
        askHercai: KeyCombo = .defaultAskHercai,
        toggleListening: KeyCombo = .defaultToggleListening,
        openSettings: KeyCombo = .defaultOpenSettings,
        emergencyStop: KeyCombo = .defaultEmergencyStop,
        pushToTalkModifier: PushToTalkModifier = .option
    ) {
        self.askHercai = askHercai
        self.toggleListening = toggleListening
        self.openSettings = openSettings
        self.emergencyStop = emergencyStop
        self.pushToTalkModifier = pushToTalkModifier
    }

    public static let defaults = HercaiShortcutSettings()
}

// MARK: - Real-Time Speech Lip-Sync Telemetry

/// Real-time articulated mouth parameters synchronized 1:1 with live TTS output.
public struct SpeechLipSyncState: Equatable, Sendable {
    /// Vertical mouth aperture (`0.0` closed lips ... `1.0` wide open vowel).
    public var openness: Float
    /// Horizontal mouth spread (`0.0` pursed O/U ... `0.5` neutral ... `1.0` wide E/I).
    public var width: Float
    /// Lip rounding factor (`0.0` flat/wide ... `1.0` circular O/U aperture).
    public var roundness: Float
    /// Instantaneous vocal energy (`0.0` silent ... `1.0` peak speech).
    public var energy: Float
    /// True only while actual audio/phonemes are actively emitting from speakers.
    public var isSpeaking: Bool

    public init(
        openness: Float = 0,
        width: Float = 0.5,
        roundness: Float = 0,
        energy: Float = 0,
        isSpeaking: Bool = false
    ) {
        self.openness = min(1, max(0, openness))
        self.width = min(1, max(0, width))
        self.roundness = min(1, max(0, roundness))
        self.energy = min(1, max(0, energy))
        self.isSpeaking = isSpeaking
    }

    public static let silent = SpeechLipSyncState(
        openness: 0,
        width: 0.5,
        roundness: 0,
        energy: 0,
        isSpeaking: false
    )
}

public struct SpeechVisemeFrame: Equatable, Sendable {
    public let openness: Float
    public let width: Float
    public let roundness: Float
    public let weight: Double

    public init(openness: Float, width: Float, roundness: Float, weight: Double) {
        self.openness = openness
        self.width = width
        self.roundness = roundness
        self.weight = weight
    }
}

/// Deterministic phoneme-to-viseme and audio-meter-to-viseme analyzer supporting Turkish and English speech.
public enum SpeechVisemeAnalyzer {
    /// Extracts an ordered sequence of articulated viseme frames for a spoken word.
    public static func visemes(forWord rawWord: String) -> [SpeechVisemeFrame] {
        let lower = rawWord
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(with: Locale(identifier: "tr_TR"))
        guard !lower.isEmpty else { return [] }

        var frames: [SpeechVisemeFrame] = []
        var lastWasClosed = false

        for ch in lower {
            switch ch {
            case "a", "â", "á", "à":
                frames.append(SpeechVisemeFrame(openness: 0.94, width: 0.62, roundness: 0.24, weight: 1.35))
                lastWasClosed = false
            case "e", "é", "è", "ä":
                frames.append(SpeechVisemeFrame(openness: 0.68, width: 0.88, roundness: 0.12, weight: 1.2))
                lastWasClosed = false
            case "i", "ı", "î", "í", "y":
                frames.append(SpeechVisemeFrame(openness: 0.44, width: 0.95, roundness: 0.08, weight: 1.05))
                lastWasClosed = false
            case "o", "ö", "ó", "ô":
                frames.append(SpeechVisemeFrame(openness: 0.74, width: 0.26, roundness: 0.92, weight: 1.3))
                lastWasClosed = false
            case "u", "ü", "û", "ú", "w":
                frames.append(SpeechVisemeFrame(openness: 0.48, width: 0.18, roundness: 0.96, weight: 1.15))
                lastWasClosed = false
            case "b", "p", "m":
                if !lastWasClosed {
                    frames.append(SpeechVisemeFrame(openness: 0.04, width: 0.52, roundness: 0.05, weight: 0.55))
                    lastWasClosed = true
                }
            case "f", "v", "s", "ş", "z", "c", "ç", "j", "x":
                frames.append(SpeechVisemeFrame(openness: 0.22, width: 0.72, roundness: 0.12, weight: 0.55))
                lastWasClosed = false
            case "t", "d", "n", "l", "r", "k", "g", "ğ", "h", "q":
                // Collapse consecutive neutral consonants so vowels drive smooth syllable rhythm
                if frames.last == nil || (frames.last?.openness ?? 0) > 0.38 {
                    frames.append(SpeechVisemeFrame(openness: 0.24, width: 0.56, roundness: 0.14, weight: 0.48))
                }
                lastWasClosed = false
            default:
                continue
            }
        }

        if frames.isEmpty {
            frames.append(SpeechVisemeFrame(openness: 0.45, width: 0.60, roundness: 0.20, weight: 1.0))
        }
        return frames
    }

    /// Maps live `AVAudioPlayer` decibel metering (`averagePowerDB`, `peakPowerDB`) into smooth,
    /// noise-gated lip-sync geometry locked 1:1 with the outgoing audio waveform.
    public static func fromAudioMeter(
        averagePowerDB: Float,
        peakPowerDB: Float,
        previous: SpeechLipSyncState,
        sampleTime: Double
    ) -> SpeechLipSyncState {
        // Gate out silence & inter-word breaths cleanly so mouth closes during pauses
        let floorDB: Float = -46.0
        let ceilDB: Float = -5.0
        let rawNorm = max(0, min(1, (averagePowerDB - floorDB) / (ceilDB - floorDB)))
        let peakNorm = max(0, min(1, (peakPowerDB - (floorDB + 4)) / (ceilDB - floorDB)))

        // Non-linear speech curve: crisp mouth opening for audible syllables, instant rest on silence
        let targetEnergy: Float = rawNorm < 0.06 ? 0.0 : pow(rawNorm, 0.78)
        let targetOpen: Float = targetEnergy < 0.04 ? 0.0 : min(1.0, targetEnergy * 0.84 + peakNorm * 0.26)

        // Asymmetric smoothing: snappy attack (~30ms) to catch consonants/vowels, natural release (~55ms)
        let openAlpha: Float = targetOpen > previous.openness ? 0.58 : 0.34
        let nextOpen = previous.openness + (targetOpen - previous.openness) * openAlpha
        let nextEnergy = previous.energy + (targetEnergy - previous.energy) * (targetEnergy > previous.energy ? 0.55 : 0.32)

        // Crest factor (peak vs RMS) differentiates sustained round vowels vs crisp wide fricatives/plosives
        let crest = max(0, min(1, peakNorm - rawNorm + 0.35))
        let modulation = Float(sin(sampleTime * 11.5) * 0.5 + 0.5)
        let targetRoundness: Float = nextOpen > 0.12
            ? max(0.08, min(0.88, (1.0 - crest) * 0.65 + modulation * 0.28))
            : 0.08
        let targetWidth: Float = nextOpen > 0.12
            ? max(0.24, min(0.92, 0.44 + crest * 0.42 + (1.0 - modulation) * 0.14))
            : 0.52

        let shapeAlpha: Float = 0.28
        let nextRound = previous.roundness + (targetRoundness - previous.roundness) * shapeAlpha
        let nextWidth = previous.width + (targetWidth - previous.width) * shapeAlpha

        return SpeechLipSyncState(
            openness: nextOpen < 0.025 ? 0 : nextOpen,
            width: nextWidth,
            roundness: nextRound,
            energy: nextEnergy < 0.02 ? 0 : nextEnergy,
            isSpeaking: true
        )
    }
}
