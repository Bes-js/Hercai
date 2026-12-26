import Foundation
import HercaiCore

public struct ASRResult: Sendable {
    public let text: String
    public let detectedLanguage: String?
    public let durationMs: Int

    public init(text: String, detectedLanguage: String? = nil, durationMs: Int = 0) {
        self.text = text
        self.detectedLanguage = detectedLanguage
        self.durationMs = durationMs
    }
}

public struct OmniTurnResult: Sendable {
    public let thought: String?
    public let spokenReply: String?
    public let actions: [AgentAction]
    public let trace: AIExchangeTrace?

    public init(
        thought: String? = nil,
        spokenReply: String? = nil,
        actions: [AgentAction],
        trace: AIExchangeTrace? = nil
    ) {
        self.thought = thought
        self.spokenReply = spokenReply
        self.actions = actions
        self.trace = trace
    }

    public func withTrace(_ trace: AIExchangeTrace) -> OmniTurnResult {
        OmniTurnResult(thought: thought, spokenReply: spokenReply, actions: actions, trace: trace)
    }
}

public struct OmniEngineError: LocalizedError, Sendable {
    public let message: String
    public let trace: AIExchangeTrace

    public init(message: String, trace: AIExchangeTrace) {
        self.message = message
        self.trace = trace
    }

    public var errorDescription: String? { message }
}

public protocol ASREngineProtocol: Sendable {
    var engineName: String { get }
    func transcribe(pcm16kMono: [Float], languageHint: String?) async throws -> ASRResult
}

public protocol OmniEngineProtocol: Sendable {
    var engineName: String { get }
    func planNextStep(
        userPrompt: String,
        screenContext: ScreenContext,
        history: [AgentTurn]
    ) async throws -> OmniTurnResult
}

/// OpenAI-compatible local or remote Omni/VLM engine.
/// Works seamlessly with local `llama-server` (LFM3-Omni-2B-GGUF), `mlx_vlm.server`, Ollama, or BYOK endpoints.
public struct OpenAICompatibleOmniEngine: OmniEngineProtocol {
    public let engineName: String
    public let baseURL: URL
    public let modelName: String
    public let apiKey: String?
    public let extraHeaders: [String: String]
    public let reasoningEffort: String
    public let maxInputTokens: Int
    public let maxOutputTokens: Int

    public init(
        engineName: String = "LFM3-Omni Local Server",
        baseURL: URL = URL(string: "http://127.0.0.1:8080/v1")!,
        modelName: String = "LFM3-Omni-2B",
        apiKey: String? = nil,
        extraHeaders: [String: String] = [:],
        reasoningEffort: String = "low",
        maxInputTokens: Int = ProviderSettings.defaultMaxInputTokens,
        maxOutputTokens: Int = ProviderSettings.defaultMaxOutputTokens
    ) {
        self.engineName = engineName
        self.baseURL = baseURL
        self.modelName = modelName
        self.apiKey = apiKey
        self.extraHeaders = extraHeaders
        self.reasoningEffort = reasoningEffort
        self.maxInputTokens = max(1024, maxInputTokens)
        self.maxOutputTokens = max(256, maxOutputTokens)
    }

    public func planNextStep(
        userPrompt: String,
        screenContext: ScreenContext,
        history: [AgentTurn]
    ) async throws -> OmniTurnResult {
        let startedAt = Date()
        let endpoint = baseURL.appendingPathComponent("chat/completions")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 90
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        for (header, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }

        let systemPrompt = HercaiPromptBuilder.systemInstruction

        let promptText = HercaiPromptBuilder.buildUserPrompt(
            userPrompt: userPrompt,
            screenContext: screenContext,
            history: history,
            maxInputTokens: maxInputTokens
        )

        let host = baseURL.host?.lowercased() ?? ""
        let lowerModel = modelName.lowercased()
        let isKnownTextOnlyHost = host.contains("cerebras.ai")

        var userContent: [[String: Any]] = [
            ["type": "text", "text": promptText]
        ]

        let imageNote: String
        var hasAttachedImage = false
        if !isKnownTextOnlyHost, !screenContext.isPrivacyMasked, let jpegData = screenContext.jpegData {
            let b64 = jpegData.base64EncodedString()
            userContent.append([
                "type": "image_url",
                "image_url": ["url": "data:image/jpeg;base64,\(b64)"]
            ])
            imageNote = "\n\n[Ekran Görüntüsü Eki: JPEG \(jpegData.count / 1024) KB]"
            hasAttachedImage = true
        } else {
            imageNote = ""
        }

        let readableRequest = promptText + imageNote

        let messages: [[String: Any]] = [
            ["role": "system", "content": systemPrompt],
            ["role": "user", "content": hasAttachedImage ? userContent : promptText]
        ]

        var body: [String: Any] = [
            "model": modelName,
            "temperature": 0.1,
            "max_tokens": max(256, maxOutputTokens),
            "response_format": ["type": "json_object"],
            "messages": messages
        ]

        // Respect genuine model reasoning now that max_tokens defaults to 16384+.
        // Only disable thinking if output budget is tiny (< 2048); otherwise pass adaptive reasoning_effort
        // ("low" for fast UI clicks, "medium"/"high" for complex multi-step planning and visual drawing!).
        let wantsDeepThinking = reasoningEffort == "medium" || reasoningEffort == "high"
        if host.contains("cerebras.ai") {
            if lowerModel.contains("qwen") || lowerModel.contains("zai") || lowerModel.contains("glm") {
                if !wantsDeepThinking && maxOutputTokens < 2048 {
                    body["disable_reasoning"] = true
                }
            } else if lowerModel.contains("gpt-oss") {
                body["reasoning_effort"] = reasoningEffort
            }
        } else if host.contains("groq.com") {
            if lowerModel.contains("qwen") || lowerModel.contains("gpt-oss") || lowerModel.contains("deepseek") {
                body["reasoning_effort"] = wantsDeepThinking ? reasoningEffort : "low"
            }
        } else if host.contains("generativelanguage.googleapis.com") && lowerModel.contains("gemini") {
            body["reasoning_effort"] = wantsDeepThinking ? reasoningEffort : "low"
        } else if host.contains("api.openai.com") && (lowerModel.contains("gpt-5") || lowerModel.contains("gpt-6") || lowerModel.hasPrefix("o1") || lowerModel.hasPrefix("o3") || lowerModel.hasPrefix("o4")) {
            body["reasoning_effort"] = reasoningEffort
        }

        var lastCode = 0
        var lastMessage = "Bilinmeyen hata"

        for attempt in 1...5 {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await URLSession.shared.data(for: request)
            } catch {
                let nsErr = error as NSError
                if nsErr.domain == NSURLErrorDomain, nsErr.code == NSURLErrorTimedOut, attempt < 2 {
                    try? await Task.sleep(for: .milliseconds(500))
                    continue
                }
                let elapsed = Int(Date().timeIntervalSince(startedAt) * 1000)
                let shortHost = endpoint.host ?? engineName
                let msg = nsErr.code == NSURLErrorTimedOut
                    ? "\(shortHost) zaman aşımına uğradı (\(elapsed / 1000) sn)"
                    : "\(shortHost) bağlantı hatası: \(error.localizedDescription)"
                let trace = AIExchangeTrace(
                    providerName: engineName,
                    modelName: modelName,
                    endpointOrCommand: "POST \(endpoint.absoluteString)",
                    requestText: readableRequest,
                    responseText: error.localizedDescription,
                    statusCode: nil,
                    durationMs: elapsed,
                    isError: true
                )
                throw OmniEngineError(message: msg, trace: trace)
            }

            let httpCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            let rawBody = String(data: data, encoding: .utf8) ?? ""

            if (200...299).contains(httpCode) {
                let elapsed = Int(Date().timeIntervalSince(startedAt) * 1000)
                do {
                    let content = try Self.extractMessageContent(from: data)
                    let trace = AIExchangeTrace(
                        providerName: engineName,
                        modelName: modelName,
                        endpointOrCommand: "POST \(endpoint.absoluteString)",
                        requestText: readableRequest,
                        responseText: content,
                        statusCode: httpCode,
                        durationMs: elapsed,
                        isError: false
                    )
                    return Self.parseTurnResult(from: content).withTrace(trace)
                } catch {
                    // If a thinking model exhausted max_tokens inside reasoning without emitting JSON content,
                    // automatically boost max_tokens or dial down reasoning and retry cleanly!
                    if attempt < 4, Self.wasTruncatedInReasoning(data) {
                        if (body["max_tokens"] as? Int ?? 0) < 8192 {
                            body["max_tokens"] = 8192
                        } else if host.contains("cerebras.ai") && (lowerModel.contains("qwen") || lowerModel.contains("zai") || lowerModel.contains("glm")) && body["disable_reasoning"] == nil {
                            body["disable_reasoning"] = true
                        } else if (body["reasoning_effort"] as? String) != "low" {
                            body["reasoning_effort"] = "low"
                        }
                        continue
                    }
                    let trace = AIExchangeTrace(
                        providerName: engineName,
                        modelName: modelName,
                        endpointOrCommand: "POST \(endpoint.absoluteString)",
                        requestText: readableRequest,
                        responseText: rawBody.isEmpty ? error.localizedDescription : rawBody,
                        statusCode: httpCode,
                        durationMs: elapsed,
                        isError: true
                    )
                    throw OmniEngineError(message: error.localizedDescription, trace: trace)
                }
            }

            let msg = rawBody.isEmpty ? "Bilinmeyen hata" : rawBody
            lastCode = httpCode
            lastMessage = msg

            // If provider/model rejects multimodal image_url, max_tokens upper bound, or optional reasoning flags on 400/422, adapt and retry cleanly
            if httpCode == 400 || httpCode == 422 {
                let lowerErr = msg.lowercased()
                var adjusted = false
                if hasAttachedImage,
                   (lowerErr.contains("image") || lowerErr.contains("vision") || lowerErr.contains("multimodal") || lowerErr.contains("content") || lowerErr.contains("string") || lowerErr.contains("unsupported")) {
                    // Gracefully strip image_url and send plain text prompt for text-only models!
                    hasAttachedImage = false
                    body["messages"] = [
                        ["role": "system", "content": systemPrompt],
                        ["role": "user", "content": promptText]
                    ]
                    adjusted = true
                }
                if !adjusted,
                   let currentMax = body["max_tokens"] as? Int,
                   currentMax > 4096,
                   (lowerErr.contains("max_tokens") || lowerErr.contains("max_completion_tokens") || lowerErr.contains("output token") || lowerErr.contains("token") && (lowerErr.contains("maximum") || lowerErr.contains("exceed") || lowerErr.contains("limit") || lowerErr.contains("range"))) {
                    body["max_tokens"] = currentMax > 8192 ? 8192 : 4096
                    adjusted = true
                }
                if !adjusted && body["disable_reasoning"] != nil {
                    body.removeValue(forKey: "disable_reasoning")
                    adjusted = true
                }
                if !adjusted && body["reasoning_effort"] != nil {
                    body.removeValue(forKey: "reasoning_effort")
                    adjusted = true
                }
                if !adjusted && body["response_format"] != nil {
                    body.removeValue(forKey: "response_format")
                    adjusted = true
                }
                if adjusted {
                    continue
                }
            }

            // Transient upstream outage (502/503/504/429) -> short backoff retry
            if [429, 502, 503, 504].contains(httpCode), attempt < 5 {
                try? await Task.sleep(for: .milliseconds(700 * attempt))
                continue
            }
            break
        }

        let elapsed = Int(Date().timeIntervalSince(startedAt) * 1000)
        let friendlyHint: String = {
            if lastCode == 503 && lastMessage.lowercased().contains("safety screening") {
                return "Sağlayıcının (NVIDIA NIM) güvenlik tarama servisi bu modelde geçici olarak devre dışı (HTTP 503). Başka bir model seç (ör. meta/llama-3.2-11b-vision-instruct veya google/gemma-3-27b-it) ya da birazdan tekrar dene."
            }
            return "Model sunucusu yanıt vermedi (HTTP \(lastCode)): \(lastMessage)"
        }()

        let trace = AIExchangeTrace(
            providerName: engineName,
            modelName: modelName,
            endpointOrCommand: "POST \(endpoint.absoluteString)",
            requestText: readableRequest,
            responseText: lastMessage,
            statusCode: lastCode,
            durationMs: elapsed,
            isError: true
        )
        throw OmniEngineError(message: friendlyHint, trace: trace)
    }

    public static func wasTruncatedInReasoning(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            return false
        }
        let finishReason = first["finish_reason"] as? String ?? ""
        let content = (message["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasReasoning = (message["reasoning"] as? String)?.isEmpty == false
            || (message["reasoning_content"] as? String)?.isEmpty == false
        return content.isEmpty && (finishReason == "length" || hasReasoning)
    }

    public static func extractMessageContent(from data: Data) throws -> String {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            throw NSError(
                domain: "Hercai.OmniEngine",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Model yanıt formatı çözümlenemedi."]
            )
        }
        if let content = message["content"] as? String,
           !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return content
        }
        if (message["reasoning"] as? String)?.isEmpty == false
            || (message["reasoning_content"] as? String)?.isEmpty == false {
            throw NSError(
                domain: "Hercai.OmniEngine",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Model tüm token bütçesini düşünme (reasoning) adımında tüketti ve JSON yanıt döndüremedi. Daha hızlı/düşünmesiz bir model seçilebilir."]
            )
        }
        throw NSError(
            domain: "Hercai.OmniEngine",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "Model boş yanıt döndürdü."]
        )
    }

    public static func parseTurnResult(from rawText: String) -> OmniTurnResult {
        let cleaned = extractJSONObject(from: rawText)
        guard let data = cleaned.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return OmniTurnResult(
                thought: nil,
                spokenReply: rawText.trimmingCharacters(in: .whitespacesAndNewlines),
                actions: [.done(summary: rawText.trimmingCharacters(in: .whitespacesAndNewlines))]
            )
        }

        let thought = json["thought"] as? String
        let spoken = json["spokenReply"] as? String
        let rawActions = json["actions"] as? [[String: Any]] ?? []
        let parsedActions = rawActions.compactMap(parseAction)

        // Do NOT silently turn an explicit empty `"actions": []` or unparseable action list into `.done`,
        // because that makes multi-step tasks (e.g. search -> open video) terminate prematurely right after Step 1!
        return OmniTurnResult(
            thought: thought,
            spokenReply: spoken,
            actions: parsedActions
        )
    }

    private static func parseAction(_ dict: [String: Any]) -> AgentAction? {
        guard let type = dict["type"] as? String else { return nil }
        switch type {
        case "clickElement", "click_element":
            guard let id = Self.integer(dict["id"]) else { return nil }
            return .clickElement(id: id, label: dict["label"] as? String)
        case "clickPoint", "click_point":
            guard let x = Self.number(dict["x"]), let y = Self.number(dict["y"]) else { return nil }
            return .clickPoint(x: x, y: y)
        case "doubleClickPoint", "double_click_point":
            guard let x = Self.number(dict["x"]), let y = Self.number(dict["y"]) else { return nil }
            return .doubleClickPoint(x: x, y: y)
        case "hoverPoint", "hover_point", "hover", "moveMouse", "move_mouse":
            guard let x = Self.number(dict["x"]), let y = Self.number(dict["y"]) else { return nil }
            return .hoverPoint(x: x, y: y)
        case "drag":
            guard let fx = Self.number(dict["fromX"]) ?? Self.number(dict["from_x"]),
                  let fy = Self.number(dict["fromY"]) ?? Self.number(dict["from_y"]),
                  let tx = Self.number(dict["toX"]) ?? Self.number(dict["to_x"]),
                  let ty = Self.number(dict["toY"]) ?? Self.number(dict["to_y"]) else { return nil }
            return .drag(fromX: fx, fromY: fy, toX: tx, toY: ty)
        case "drawPath", "draw_path", "freehand", "draw":
            var parsed: [[Double]] = []
            if let arr = dict["points"] as? [[Any]] {
                for pair in arr {
                    if pair.count >= 2, let x = Self.number(pair[0]), let y = Self.number(pair[1]) {
                        parsed.append([x, y])
                    }
                }
            } else if let objs = dict["points"] as? [[String: Any]] {
                for obj in objs {
                    if let x = Self.number(obj["x"]), let y = Self.number(obj["y"]) {
                        parsed.append([x, y])
                    }
                }
            }
            guard parsed.count >= 2 else { return nil }
            let closePath = (dict["closePath"] as? Bool) ?? (dict["close_path"] as? Bool) ?? false
            return .drawPath(points: parsed, closePath: closePath)
        case "drawStrokes", "draw_strokes":
            var allStrokes: [[[Double]]] = []
            if let rawList = dict["strokes"] as? [[[Any]]] {
                for rawStroke in rawList {
                    var pts: [[Double]] = []
                    for pair in rawStroke {
                        if pair.count >= 2, let x = Self.number(pair[0]), let y = Self.number(pair[1]) {
                            pts.append([x, y])
                        }
                    }
                    if pts.count >= 2 {
                        allStrokes.append(pts)
                    }
                }
            }
            guard !allStrokes.isEmpty else { return nil }
            let closePaths = (dict["closePaths"] as? [Bool]) ?? (dict["close_paths"] as? [Bool]) ?? []
            return .drawStrokes(strokes: allStrokes, closePaths: closePaths)
        case "drawShape", "draw_shape":
            guard let shape = dict["shape"] as? String,
                  let cx = Self.number(dict["cx"]) ?? Self.number(dict["x"]),
                  let cy = Self.number(dict["cy"]) ?? Self.number(dict["y"]) else { return nil }
            let r = Self.number(dict["r"]) ?? Self.number(dict["radius"]) ?? 50
            let rx = Self.number(dict["rx"]) ?? (Self.number(dict["w"]).map { $0 / 2.0 }) ?? r
            let ry = Self.number(dict["ry"]) ?? (Self.number(dict["h"]).map { $0 / 2.0 }) ?? r
            let startDeg = Self.number(dict["startDeg"]) ?? 0
            let endDeg = Self.number(dict["endDeg"]) ?? 360
            return .drawShape(shape: shape, cx: cx, cy: cy, rx: rx, ry: ry, startDeg: startDeg, endDeg: endDeg)
        case "drawSVG", "draw_svg", "svg":
            guard let svg = (dict["svg"] as? String) ?? (dict["code"] as? String),
                  svg.lowercased().contains("<svg") else { return nil }
            let width = Self.number(dict["width"]) ?? Self.number(dict["w"])
            let height = Self.number(dict["height"]) ?? Self.number(dict["h"])
            return .drawSVG(svg: svg, width: width, height: height)
        case "seekVideo", "seek_video":
            guard let sec = (dict["seconds"] as? Int) ?? (dict["seconds"] as? Double).map({ Int($0.rounded()) }) else { return nil }
            return .seekVideo(seconds: max(0, sec))
        case "domClick", "dom_click":
            guard let q = (dict["query"] as? String) ?? (dict["label"] as? String) else { return nil }
            return .domClick(query: q)
        case "domType", "dom_type":
            guard let q = (dict["query"] as? String) ?? (dict["label"] as? String),
                  let text = dict["text"] as? String else { return nil }
            let submit = (dict["submit"] as? Bool) ?? false
            return .domType(query: q, text: text, submit: submit)
        case "typeText", "type_text":
            guard let text = dict["text"] as? String else { return nil }
            return .typeText(text: text)
        case "pressShortcut", "press_shortcut":
            guard let keys = dict["keys"] as? [String] else { return nil }
            return .pressShortcut(keys: keys)
        case "scroll":
            return .scroll(deltaX: Self.number(dict["deltaX"]) ?? 0, deltaY: Self.number(dict["deltaY"]) ?? -6)
        case "openApp", "open_app":
            guard let name = dict["name"] as? String else { return nil }
            return .openApp(name: name)
        case "openURL", "open_url":
            guard let url = dict["url"] as? String else { return nil }
            return .openURL(url: url, app: dict["app"] as? String)
        case "systemControl", "system_control":
            guard let cmd = (dict["command"] as? String) ?? (dict["name"] as? String) else { return nil }
            let val = dict["value"] as? Int
            return .systemControl(command: cmd, value: val)
        case "createNote", "create_note":
            guard let title = dict["title"] as? String else { return nil }
            let body = (dict["body"] as? String) ?? (dict["text"] as? String) ?? ""
            return .createNote(title: title, body: body)
        case "createReminder", "create_reminder":
            guard let title = dict["title"] as? String else { return nil }
            return .createReminder(title: title, due: dict["due"] as? String)
        case "runShortcut", "run_shortcut":
            guard let name = (dict["name"] as? String) ?? (dict["title"] as? String) else { return nil }
            return .runShortcut(name: name, input: dict["input"] as? String)
        case "draftMail", "draft_mail":
            let to = (dict["to"] as? String) ?? ""
            let subject = (dict["subject"] as? String) ?? (dict["title"] as? String) ?? ""
            let body = (dict["body"] as? String) ?? (dict["text"] as? String) ?? ""
            return .draftMail(to: to, subject: subject, body: body)
        case "createCalendarEvent", "create_calendar_event":
            guard let title = dict["title"] as? String else { return nil }
            let start = (dict["startText"] as? String) ?? (dict["start"] as? String) ?? (dict["due"] as? String) ?? ""
            let mins = (dict["durationMinutes"] as? Int) ?? (dict["duration"] as? Int) ?? 60
            return .createCalendarEvent(title: title, startText: start, durationMinutes: mins)
        case "findFiles", "find_files":
            guard let query = (dict["query"] as? String) ?? (dict["name"] as? String) else { return nil }
            let reveal = (dict["revealFirst"] as? Bool) ?? (dict["reveal"] as? Bool) ?? true
            return .findFiles(query: query, revealFirst: reveal)
        case "callMCPTool", "call_mcp_tool":
            guard let server = dict["server"] as? String,
                  let tool = dict["tool"] as? String else { return nil }
            let argsJSON: String = {
                if let str = dict["argumentsJSON"] as? String { return str }
                if let obj = dict["arguments"],
                   let data = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]),
                   let str = String(data: data, encoding: .utf8) {
                    return str
                }
                return "{}"
            }()
            return .callMCPTool(server: server, tool: tool, argumentsJSON: argsJSON)
        case "wait":
            let ms = (dict["milliseconds"] as? Int) ?? (dict["ms"] as? Int) ?? 600
            return .wait(milliseconds: max(100, min(5000, ms)))
        case "requestScreenshot", "request_screenshot":
            let reason = (dict["reason"] as? String) ?? "Görsel doğrulama"
            return .requestScreenshot(reason: reason)
        case "highlightElement", "highlight_element", "annotate":
            guard let id = Self.integer(dict["id"]) else { return nil }
            let note = (dict["note"] as? String) ?? (dict["text"] as? String) ?? ""
            return .highlightElement(id: id, note: note)
        case "speak":
            guard let text = dict["text"] as? String else { return nil }
            return .speak(text: text)
        case "runShell", "run_shell":
            guard let command = dict["command"] as? String else { return nil }
            return .runShell(command: command)
        case "done":
            return .done(summary: dict["summary"] as? String ?? "Tamamlandı")
        default:
            return nil
        }
    }

    private static func integer(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let d = raw as? Double { return Int(d.rounded()) }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "#[]"))
            return Int(trimmed)
        }
        return nil
    }

    private static func number(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func extractJSONObject(from text: String) -> String {
        // Strip <think>...</think> reasoning blocks (Qwen/DeepSeek/Cerebras) BEFORE scanning for `{ ... }`
        // so curly braces inside internal reasoning never corrupt JSON extraction!
        var cleaned = text
        if let regex = try? NSRegularExpression(pattern: #"(?s)<think>.*?</think>"#, options: [.caseInsensitive]) {
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
        }
        guard let start = cleaned.firstIndex(of: "{"),
              let end = cleaned.lastIndex(of: "}") else {
            return cleaned
        }
        return String(cleaned[start...end])
    }
}
