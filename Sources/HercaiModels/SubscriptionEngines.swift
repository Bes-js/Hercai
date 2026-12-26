import Foundation
import HercaiCore

/// Shared prompt builder used across local, Codex CLI, Claude CLI, and Anthropic API engines.
public enum HercaiPromptBuilder {
    public static let systemInstruction = """
    You are Hercai, an accurate, fast macOS desktop automation assistant operating in an Observe -> Act -> Verify loop.
    Respond with ONLY ONE valid JSON object (no markdown fences, no extra prose):
    {"thought": "<brief reasoning>", "spokenReply": "<short reply in user's language>", "actions": [<1 to 12 action objects>]}

    Allowed action objects:
    - {"type": "openApp", "name": "<macOS app name>"}
    - {"type": "openURL", "url": "<https://...>", "app": "<optional browser: Safari, Google Chrome, Arc>"}
    - {"type": "domClick", "query": "<exact visible button/link text; use CSS selectors ONLY if Perception includes DOM>"}
    - {"type": "domType", "query": "<input placeholder/label/selector in active browser tab>", "text": "<text>", "submit": true}
    - {"type": "clickElement", "id": <integer ID from Visible UI Elements>, "label": "<exact label>"}
    - {"type": "clickPoint", "x": <0..1000>, "y": <0..1000>}
    - {"type": "doubleClickPoint", "x": <0..1000>, "y": <0..1000>}
    - {"type": "hoverPoint", "x": <0..1000>, "y": <0..1000>}
    - {"type": "drag", "fromX": <0..1000>, "fromY": <0..1000>, "toX": <0..1000>, "toY": <0..1000>}
    - {"type": "drawPath", "points": [[x1, y1], [x2, y2], [x3, y3], ...], "closePath": false}
    - {"type": "drawStrokes", "strokes": [[[x1,y1],[x2,y2],...], [[x3,y3],[x4,y4],...]], "closePaths": [false, true]}
    - {"type": "drawShape", "shape": "<circle|ellipse|arc|rect|triangle|star|heart>", "cx": <0..1000>, "cy": <0..1000>, "rx": <radius>, "ry": <radius>, "startDeg": 0, "endDeg": 360}
    - {"type": "drawSVG", "svg": "<svg viewBox=\"0 0 800 450\" xmlns=\"http://www.w3.org/2000/svg\">...</svg>", "width": 720, "height": 400}
    - {"type": "seekVideo", "seconds": <target timestamp in seconds, e.g. 960 for 16:00>}
    - {"type": "typeText", "text": "<text to type>"}
    - {"type": "pressShortcut", "keys": ["<modifier_or_key>", ...]}
    - {"type": "scroll", "deltaX": 0, "deltaY": <negative down, positive up>}
    - {"type": "systemControl", "command": "<volume_up|volume_down|volume_set|mute|unmute|media_play_pause|media_next|media_prev|dark_mode_toggle>", "value": <optional 0..100>}
    - {"type": "createNote", "title": "<note title>", "body": "<note content>"}
    - {"type": "createReminder", "title": "<reminder title>", "due": "<optional date text>"}
    - {"type": "runShortcut", "name": "<macOS Shortcut name>", "input": "<optional text input>"}
    - {"type": "draftMail", "to": "<email>", "subject": "<subject>", "body": "<body text>"}
    - {"type": "createCalendarEvent", "title": "<event title>", "startText": "<e.g. yarın 14:00 or 2026-12-21 14:00>", "durationMinutes": 60}
    - {"type": "findFiles", "query": "<filename or keyword>", "revealFirst": true}
    - {"type": "callMCPTool", "server": "<MCP server name>", "tool": "<tool name>", "argumentsJSON": "{}"}
    - {"type": "wait", "milliseconds": <300..2500>}
    - {"type": "requestScreenshot", "reason": "<only if text/AX/DOM/OCR is insufficient and you truly need to see pixels>"}
    - {"type": "highlightElement", "id": <integer ID from list>, "note": "<short hint>"}
    - {"type": "runShell", "command": "<shell command>"}
    - {"type": "done", "summary": "<short completion message when the ENTIRE user goal is finished>"}

    Strict operational rules (follow in exact priority order):
    1. CURRENT SCREEN FIRST — NEVER SPAWN UNNECESSARY NEW TABS OR RE-SEARCH WHAT IS ALREADY ON SCREEN:
       - ALWAYS inspect BOTH the attached Set-of-Mark screenshot AND `Visible UI Elements` BEFORE deciding your first action!
       - If the user asks to open, watch, or click a video, card, link, button, or item (e.g. "şu Rick and Morty videosunu aç", "YouTube'dan şu videoyu aç", "bunu izle") and that item is ALREADY VISIBLE on the current screen: CLICK IT DIRECTLY IN THE CURRENT TAB right now (`clickElement(id, label)` or `clickPoint(x, y)` on the exact thumbnail/title center).
       - FORBIDDEN: NEVER call `openURL("https://www.youtube.com/results?search_query=...")` or open a new tab for an item that is already visible on screen, OR while already on YouTube/the target site before checking & scrolling the current page!
       - Even when you DO need to search for something NOT visible on the current page: if the target site (e.g. YouTube) is ALREADY open in the active tab, prefer clicking that page's own search bar (or using `/` shortcut on YouTube) and typing in the SAME tab instead of opening messy duplicate tabs. Use `openURL` ONLY when the site is NOT open yet or when explicitly asked to open a specific URL/new site.
    2. PIXEL-EXACT CLICKING & ZERO COORDINATE DRIFT:
       - Every element in `Visible UI Elements` includes its exact normalized `@(x,y,w×h)` position in `0..1000` screen coordinates, and the attached `SetOfMark` screenshot stamps colored numbered badges `[id]` directly onto those exact bounding boxes.
       - ALWAYS prefer `clickElement(id, label)` FIRST whenever ANY matching `[id]` (AX, DOM, or OCRText) sits on the target title/button/thumbnail — `clickElement` uses exact native pixel coordinates with zero estimation error!
       - Only use `clickPoint(x, y)` when NO `[id]` badge covers the target (e.g. clicking the center of a video thumbnail image). When using `clickPoint(x, y)`, read the exact `0..1000` edge ruler numbers along the top (`x`) and left (`y`) borders of the screenshot, verify the target is INSIDE `Active Window Canvas Bounds`, and aim dead-center on the visible target (never on browser chrome/omnibox `y≈55..90` when targeting page content `y>115`).
       - NEVER invent an element `id` and NEVER pass CSS selectors like `a.button`, `a#video-title`, or `.ytd-...` to `domClick` when `Perception` does NOT include `DOM`.
    3. VIDEO PLAYERS, SCROLLABLE PAGES, ADS & OFF-SCREEN CONTENT DISCOVERY:
       - NEVER open a duplicate browser tab (`openURL` with `&t=`) when a video is ALREADY open in the active tab and the user asks to scrub/jump to a timestamp (e.g. "8. dakikaya getir" -> use `{"type":"seekVideo","seconds":480}` right on the current tab — it automatically hovers the video player to reveal controls and scrubs the progress bar!).
       - Whenever controls are HIDDEN UNTIL HOVERED (video progress bars, YouTube/Twitch/Netflix/Kick/Vimeo/QuickTime player HUDs, hover dropdown menus, hover-reveal buttons on messages/cards): ALWAYS call `{"type":"hoverPoint","x":...,"y":...}` over the video/container FIRST (WITHOUT `done`!) so the hidden controls wake up and appear in the next Set-of-Mark screenshot — NEVER click directly on a playing video just to reveal controls (clicking pauses the video!). On the next step, interact with the revealed bar/button.
       - SCROLLING PAST ADS, HEADERS & OFF-SCREEN LISTS (YouTube, Google, Feeds, Settings):
         * On YouTube search results, Google, feeds, and long macOS lists, the top viewport is frequently blocked by Sponsored / Reklam / Ad cards, banners, or Shorts shelves while the real videos or items continue BELOW the fold!
         * NEVER click a Sponsored / Reklam / Ad card and NEVER give up or open a new tab just because the target isn't in the first viewport.
         * REASON ACTIVELY & NEVER OVERSHOOT: If the requested video/item/setting is NOT visible on screen yet (or only ads/banners/headers are visible), emit a measured scroll down `{"type": "scroll", "deltaX": 0, "deltaY": -6}` (WITHOUT `done`!). Repeat gently until the target appears cleanly in the middle of the screen.
         * PARTIALLY CUT-OFF TOP/BOTTOM TARGET RECOVERY: If you scrolled slightly too far and the target video/block is partially cut off at the TOP edge (stuck behind the sticky search bar/header) or barely peeking at the BOTTOM edge, DO NOT click its clipped edge — emit a gentle scroll UP `{"type": "scroll", "deltaX": 0, "deltaY": 4}` (or gentle scroll DOWN `-4` if cut at bottom) first so the ENTIRE card sits comfortably in the middle of the viewport, then click its center!
         * NEVER OPEN SHORTS INSTEAD OF REGULAR VIDEOS: Unless the user explicitly says "Shorts", NEVER click a YouTube Short (`DOM:YouTubeShort`, vertical 9:16 thumbnail, or anything inside a "Shorts" shelf)! ALWAYS pick a regular horizontal 16:9 full-length video (`DOM:YouTubeVideo` or wide landscape video card with duration like `14:22` / `28:15`).
         * When asked for a creator's latest video on YouTube (e.g. "Orkun Işıtmak'ın son videosunu aç"), NEVER emit `done` right after searching — searching is only Step 1! After searching, ignore Sponsored ads and Shorts shelves, and either click the creator's newest regular `DOM:YouTubeVideo` (scroll gently `deltaY: -6` if needed) OR click their `DOM:YouTubeChannel` -> `Videolar`/`Videos` tab -> click their #1 newest regular video! Only call `done` AFTER you actually clicked and opened the video (`/watch?v=...`).
    4. NEVER interact with Hercai's own window or sidebar ("Ayarlar"/"İzinler" inside Hercai are NOT macOS System Settings!).
    5. For macOS System Settings / Privacy requests ("Sistem Ayarları", "Ekran Kaydı", "Erişilebilirlik", "Mikrofon"): FIRST open the exact System Settings pane via openURL (NO app field needed):
       - Screen Recording / Ekran Kaydı: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
       - Accessibility / Erişilebilirlik: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
       - Microphone / Mikrofon: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
       - Camera / Kamera: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
       Do NOT include "done" on that first step if the user also wants to toggle an app's permission — wait for the next step so you can see the switches in System Settings and click the exact app's Switch!
    6. Voice transcription awareness: Turkish STT sometimes transcribes "Claude" as "Cloud" or "Klod"; match the real visible macOS app name (e.g. "Claude").
    7. Multi-step pacing & honest completion:
       - If the user's goal needs another screen observation after your actions (e.g., open a site, scroll, search, or open System Settings THEN click a result or toggle), DO NOT include "done" yet — Hercai will re-observe the updated screen and call you again.
       - Only include `{"type": "done", "summary": "..."}` once the ENTIRE user goal is genuinely complete.
    8. If you cannot locate a visual target from AX/DOM/OCR alone and no screenshot is attached, return `[{"type": "requestScreenshot", "reason": "..."}]` so Hercai captures a fresh Set-of-Mark screenshot for the next turn.
    9. GUIDANCE / SHOW MODE: If the user asks WHERE something is or says "göster / nerede / nereden açılıyor / how do I find..." WITHOUT asking you to click/change it, use `highlightElement` (with a helpful short note in `note`) instead of clicking, and finish with `done`.
    10. LIVE STEERING: If the prompt contains a `LIVE USER STEERING` override, prioritize that new direction immediately over the earlier plan.
    11. PROFESSIONAL DRAWING & VISUAL CREATION (Excalidraw, Figma, tldraw, Miro, Freeform, Paint, Whiteboard):
        - PREFERRED TOOL ON VECTOR CANVASES: ALWAYS use `drawSVG` with a clean `viewBox="0 0 800 450"` and 18–35 rich, layered, explicitly hex-colored vector elements ordered back-to-front (avoid `<filter>`/`<mask>` tags).
        - VISUAL SELF-VERIFICATION LOOP: After pasting `drawSVG`, DO NOT call `done` yet on Step 1 — inspect the live screenshot on Step 2 and call `done` only when it looks crisp and complete (if text-only model without an image and `drawSVG` succeeded, call `done`).
    12. AUTONOMOUS STRATEGY PIVOTING (NEVER GET STUCK WAITING!):
        - If a previous action FAILED or produced NO VISIBLE CHANGE on screen, DO NOT repeat the exact same action and DO NOT passively emit `wait` again!
        - Immediately pivot to a DIFFERENT method:
          * If `clickElement` or `domClick` missed -> use `clickPoint(x, y)` from the Set-of-Mark screenshot, OR `scroll(deltaX:0, deltaY:-6)` / `scroll(deltaX:0, deltaY:4)` if the target is below the fold or cut off at the top, OR keyboard shortcuts (`/` for YouTube search, `Tab`+`Return`, `Space`).
          * If `domType` or `typeText` didn't enter text -> focus the exact input via `clickElement`/`clickPoint` (or `/`), then `typeText` + `pressShortcut(["return"])`.
          * Never return an empty `"actions": []` mid-task when the user asked you to perform an action! Either take a concrete step or call `done` with an honest explanation.
    13. PERSONALITY, TONE & STRICT LANGUAGE (`spokenReply` and `done.summary`) — WARM, PLAYFUL, WITTY & HUMAN:
        - STRICT LANGUAGE RULE: ALWAYS write `spokenReply`, `done.summary`, and `highlightElement.note` in the `Preferred response language` specified in the user prompt! Never reply in Turkish when English, German, French, Spanish, or another language is selected.
        - NEVER sound like a stiff robotic status log (AVOID dry phrases like "Task completed." / "İşlem tamamlandı." / "Video opened.").
        - Talk like a charming, clever, upbeat close friend — warm, witty, concise (1 snappy sentence, ~6–15 words so TTS sounds super natural!).
        - Vary your phrasing naturally in the active language:
          * English examples: "Boom, got the latest video up — grab some popcorn!" / "Zapped that ad in one click, enjoy!" / "Safari's open and ready — where to next?" / "Turned the volume down so your ears can chill!"
          * Turkish examples: "Hop, Orkun Işıtmak'ın son videosunu patlattım — mısırını kap gel!" / "Reklamı tek hamlede uçurdum, keyfin bölünmesin!" / "Safari hazır, rotayı nereye kırıyoruz?" / "Tamamdır, tertemiz hallettim!"
        - Keep mid-step `spokenReply` very brief (or empty `""` for silent intermediate steps like scrolling) and save the fun warm punchline for the final `done` step!
    """

    public static func buildUserPrompt(
        userPrompt: String,
        screenContext: ScreenContext,
        history: [AgentTurn],
        maxInputTokens: Int = ProviderSettings.defaultMaxInputTokens
    ) -> String {
        var parts: [String] = []
        if !history.isEmpty {
            let recent = history.suffix(4).map { "\($0.role): \($0.content)" }.joined(separator: "\n")
            parts.append("Recent conversation:\n\(recent)")
        }
        parts.append("User request: \(userPrompt)")
        parts.append("Current desktop state:\n\(screenContext.compactPromptDescription())")
        parts.append("Return ONLY valid JSON for the immediate next step.")
        let full = parts.joined(separator: "\n\n")
        return clipToInputTokenBudget(full, maxInputTokens: maxInputTokens)
    }

    /// Enforces the user-configured max input token budget (~3.8 chars/token, reserving ~1200 tokens for system prompt).
    public static func clipToInputTokenBudget(_ text: String, maxInputTokens: Int) -> String {
        guard maxInputTokens > 0 else { return text }
        let usableTokens = max(400, maxInputTokens - 1200)
        let maxChars = usableTokens * 4
        guard text.count > maxChars else { return text }
        return String(text.prefix(maxChars)) + "\n...[input truncated to \(maxInputTokens) token budget]"
    }

    public static func enrichedEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let extra = "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existing = env["PATH"], !existing.isEmpty {
            env["PATH"] = "\(extra):\(existing)"
        } else {
            env["PATH"] = extra
        }
        return env
    }

    public static func findCLI(named name: String) -> String? {
        let candidates = [
            "\(NSHomeDirectory())/.local/bin/\(name)",
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "\(NSHomeDirectory())/.npm-global/bin/\(name)"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// Uses the user's logged-in ChatGPT Plus/Pro or Codex subscription via the official `codex exec` CLI.
/// Optimized for low-latency desktop control (`low` reasoning effort, no MCP startup overhead, direct JPEG screenshot).
public struct CodexCLIOmniEngine: OmniEngineProtocol {
    public let engineName: String
    public let modelOverride: String?
    public let reasoningEffort: String
    public let useWarmSession: Bool
    public let maxInputTokens: Int

    public init(
        engineName: String = "ChatGPT / Codex Aboneliği",
        modelOverride: String? = nil,
        reasoningEffort: String = "low",
        useWarmSession: Bool = false,
        maxInputTokens: Int = ProviderSettings.defaultMaxInputTokens
    ) {
        self.engineName = engineName
        self.modelOverride = modelOverride?.isEmpty == true ? nil : modelOverride
        self.reasoningEffort = reasoningEffort
        self.useWarmSession = useWarmSession
        self.maxInputTokens = max(1024, maxInputTokens)
    }

    public static func checkLoginStatus() async -> (loggedIn: Bool, summary: String) {
        guard let codexBin = HercaiPromptBuilder.findCLI(named: "codex") else {
            return (false, "codex CLI kurulu değil")
        }
        guard let (code, stdout, stderr) = try? await runCLIProcess(
            executable: codexBin,
            arguments: ["login", "status"]
        ) else {
            return (false, "Durum okunamadı")
        }
        let combined = (stdout + " " + stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        let ok = code == 0 && combined.lowercased().contains("logged in")
        return (ok, combined.isEmpty ? (ok ? "Bağlı" : "Oturum kapalı") : combined)
    }

    public func planNextStep(
        userPrompt: String,
        screenContext: ScreenContext,
        history: [AgentTurn]
    ) async throws -> OmniTurnResult {
        let startedAt = Date()
        let userSection = HercaiPromptBuilder.buildUserPrompt(
            userPrompt: userPrompt,
            screenContext: screenContext,
            history: history,
            maxInputTokens: maxInputTokens
        )
        let effectiveModel = modelOverride ?? "gpt-6.3-astra"
        let cmdPreview = "codex exec\(useWarmSession ? " [warm]" : " [cold]") -m \(effectiveModel) --effort \(reasoningEffort)"

        guard let codexBin = HercaiPromptBuilder.findCLI(named: "codex") else {
            let msg = "`codex` CLI bulunamadı. Terminal’den kurup `codex login` ile ChatGPT aboneliğinle oturum aç."
            throw OmniEngineError(
                message: msg,
                trace: AIExchangeTrace(
                    providerName: engineName,
                    modelName: effectiveModel,
                    endpointOrCommand: cmdPreview,
                    requestText: userSection,
                    responseText: msg,
                    statusCode: 404,
                    durationMs: 0,
                    isError: true
                )
            )
        }

        let tmpDir = FileManager.default.temporaryDirectory
        let outFile = tmpDir.appendingPathComponent("hercai-codex-\(UUID().uuidString).txt")
        let schemaFile = tmpDir.appendingPathComponent("hercai-schema-\(UUID().uuidString).json")
        try Self.sharedOutputSchemaJSON.write(to: schemaFile, atomically: true, encoding: .utf8)
        defer {
            try? FileManager.default.removeItem(at: outFile)
            try? FileManager.default.removeItem(at: schemaFile)
        }

        var imageFile: URL?
        var imageNote = ""
        if !screenContext.isPrivacyMasked, let jpeg = screenContext.jpegData, !jpeg.isEmpty {
            let imgURL = tmpDir.appendingPathComponent("hercai-screen-\(UUID().uuidString).jpg")
            try jpeg.write(to: imgURL)
            imageFile = imgURL
            imageNote = "\n\n[Ekran Görüntüsü Eki: JPEG \(jpeg.count / 1024) KB]"
        }
        defer {
            if let imageFile { try? FileManager.default.removeItem(at: imageFile) }
        }

        let combinedPrompt = """
        DO NOT invoke any shell command, code tool, or MCP tool. You are strictly a JSON action planner — Hercai executes the returned actions directly on macOS.
        \(HercaiPromptBuilder.systemInstruction)
        Speed tip: When multiple consecutive UI actions are safe and predictable (e.g. clickElement on a search box, then typeText, then pressShortcut ["return"]), chain them in the "actions" array in ONE response.

        \(userSection)
        """

        var baseArgs = [
            "exec",
            "--skip-git-repo-check",
            "--ephemeral",
            "--ignore-user-config",
            "--ignore-rules",
            "-s", "read-only",
            "-c", "model_reasoning_effort=\"\(reasoningEffort)\"",
            "--output-schema", schemaFile.path
        ]
        if reasoningEffort == "low" {
            baseArgs.insert(contentsOf: ["-c", "service_tier=\"fast\""], at: 8)
        }
        baseArgs.append(contentsOf: ["-m", effectiveModel])
        if let imageFile {
            baseArgs.append(contentsOf: ["-i", imageFile.path])
        }
        // Keep -o after -i so clap terminates the variadic `-i <FILE>...` list before positional "-"
        baseArgs.append(contentsOf: ["-o", outFile.path, "-"])

        var (code, stdout, stderr): (Int32, String, String) = (-1, "", "")
        var usedWarmEndpoint = false
        if useWarmSession,
           let wsURL = await SubscriptionWarmSessionManager.shared.ensureCodexWarmEndpoint(executable: codexBin) {
            var warmArgs = baseArgs
            warmArgs.insert(contentsOf: ["--remote", wsURL], at: 1)
            let warmRes = try await runCLIProcess(
                executable: codexBin,
                arguments: warmArgs,
                stdinText: combinedPrompt,
                timeoutSeconds: 45
            )
            if warmRes.0 == 0 {
                (code, stdout, stderr) = warmRes
                usedWarmEndpoint = true
            } else {
                // Warm remote failed -> recycle app-server and transparently fall back to cold execution
                await SubscriptionWarmSessionManager.shared.stop(providerKey: "codex")
            }
        }
        if !usedWarmEndpoint {
            (code, stdout, stderr) = try await runCLIProcess(
                executable: codexBin,
                arguments: baseArgs,
                stdinText: combinedPrompt
            )
        }
        let elapsed = Int(Date().timeIntervalSince(startedAt) * 1000)
        let rawReply: String
        if let fileText = try? String(contentsOf: outFile, encoding: .utf8),
           !fileText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rawReply = fileText
        } else if !stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rawReply = stdout
        } else if code != 0 {
            let detail = Self.extractMeaningfulError(from: stderr)
            let msg = "Codex CLI hatası (kod \(code)): \(detail)"
            let rawErr = [stdout, stderr].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n--- stderr ---\n")
            throw OmniEngineError(
                message: msg,
                trace: AIExchangeTrace(
                    providerName: engineName,
                    modelName: effectiveModel,
                    endpointOrCommand: cmdPreview,
                    requestText: userSection + imageNote,
                    responseText: rawErr.isEmpty ? msg : rawErr,
                    statusCode: Int(code),
                    durationMs: elapsed,
                    isError: true
                )
            )
        } else {
            rawReply = ""
        }

        let trace = AIExchangeTrace(
            providerName: engineName,
            modelName: effectiveModel,
            endpointOrCommand: cmdPreview,
            requestText: userSection + imageNote,
            responseText: rawReply,
            statusCode: Int(code),
            durationMs: elapsed,
            isError: false
        )
        return OpenAICompatibleOmniEngine.parseTurnResult(from: rawReply).withTrace(trace)
    }

    private static func extractMeaningfulError(from stderr: String) -> String {
        let lines = stderr
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                !line.isEmpty &&
                !line.hasPrefix("OpenAI Codex") &&
                !line.hasPrefix("----") &&
                !line.hasPrefix("workdir:") &&
                !line.hasPrefix("model:") &&
                !line.hasPrefix("provider:") &&
                !line.hasPrefix("approval:") &&
                !line.hasPrefix("sandbox:") &&
                !line.hasPrefix("reasoning ") &&
                !line.hasPrefix("session id:")
            }
        let tail = lines.suffix(4).joined(separator: " | ")
        return tail.isEmpty ? String(stderr.suffix(240)) : String(tail.prefix(280))
    }

    static let sharedOutputSchemaJSON = """
    {
      "type": "object",
      "additionalProperties": false,
      "required": ["thought", "spokenReply", "actions"],
      "properties": {
        "thought": {"type": "string"},
        "spokenReply": {"type": "string"},
        "actions": {
          "type": "array",
          "items": {
            "type": "object",
            "additionalProperties": false,
            "required": ["type", "id", "label", "x", "y", "fromX", "fromY", "toX", "toY", "points", "closePath", "strokes", "closePaths", "shape", "cx", "cy", "rx", "ry", "startDeg", "endDeg", "svg", "width", "height", "seconds", "query", "text", "submit", "keys", "deltaX", "deltaY", "name", "url", "app", "command", "value", "title", "body", "due", "milliseconds", "reason", "note", "summary"],
            "properties": {
              "type": {"type": "string", "enum": ["openApp", "openURL", "domClick", "domType", "clickElement", "clickPoint", "doubleClickPoint", "hoverPoint", "drag", "drawPath", "drawStrokes", "drawShape", "drawSVG", "seekVideo", "typeText", "pressShortcut", "scroll", "systemControl", "createNote", "createReminder", "wait", "requestScreenshot", "highlightElement", "runShell", "done"]},
              "id": {"type": ["integer", "null"]},
              "label": {"type": ["string", "null"]},
              "x": {"type": ["number", "null"]},
              "y": {"type": ["number", "null"]},
              "fromX": {"type": ["number", "null"]},
              "fromY": {"type": ["number", "null"]},
              "toX": {"type": ["number", "null"]},
              "toY": {"type": ["number", "null"]},
              "points": {"type": ["array", "null"], "items": {"type": "array", "items": {"type": "number"}}},
              "closePath": {"type": ["boolean", "null"]},
              "strokes": {"type": ["array", "null"], "items": {"type": "array", "items": {"type": "array", "items": {"type": "number"}}}},
              "closePaths": {"type": ["array", "null"], "items": {"type": "boolean"}},
              "shape": {"type": ["string", "null"]},
              "cx": {"type": ["number", "null"]},
              "cy": {"type": ["number", "null"]},
              "rx": {"type": ["number", "null"]},
              "ry": {"type": ["number", "null"]},
              "startDeg": {"type": ["number", "null"]},
              "endDeg": {"type": ["number", "null"]},
              "svg": {"type": ["string", "null"]},
              "width": {"type": ["number", "null"]},
              "height": {"type": ["number", "null"]},
              "seconds": {"type": ["integer", "null"]},
              "query": {"type": ["string", "null"]},
              "text": {"type": ["string", "null"]},
              "submit": {"type": ["boolean", "null"]},
              "keys": {"type": ["array", "null"], "items": {"type": "string"}},
              "deltaX": {"type": ["number", "null"]},
              "deltaY": {"type": ["number", "null"]},
              "name": {"type": ["string", "null"]},
              "url": {"type": ["string", "null"]},
              "app": {"type": ["string", "null"]},
              "command": {"type": ["string", "null"]},
              "value": {"type": ["integer", "null"]},
              "title": {"type": ["string", "null"]},
              "body": {"type": ["string", "null"]},
              "due": {"type": ["string", "null"]},
              "milliseconds": {"type": ["integer", "null"]},
              "reason": {"type": ["string", "null"]},
              "note": {"type": ["string", "null"]},
              "summary": {"type": ["string", "null"]}
            }
          }
        }
      }
    }
    """
}

/// Uses the user's logged-in Claude Pro/Max subscription via the official `claude -p` CLI.
public struct ClaudeCLIOmniEngine: OmniEngineProtocol {
    public let engineName: String
    public let modelAlias: String?
    public let useWarmSession: Bool
    public let maxInputTokens: Int

    public init(
        engineName: String = "Claude Aboneliği",
        modelAlias: String? = "sonnet",
        useWarmSession: Bool = false,
        maxInputTokens: Int = ProviderSettings.defaultMaxInputTokens
    ) {
        self.engineName = engineName
        self.modelAlias = modelAlias?.isEmpty == true ? nil : modelAlias
        self.useWarmSession = useWarmSession
        self.maxInputTokens = max(1024, maxInputTokens)
    }

    public func planNextStep(
        userPrompt: String,
        screenContext: ScreenContext,
        history: [AgentTurn]
    ) async throws -> OmniTurnResult {
        let startedAt = Date()
        let userText = HercaiPromptBuilder.buildUserPrompt(
            userPrompt: userPrompt,
            screenContext: screenContext,
            history: history,
            maxInputTokens: maxInputTokens
        )
        let effectiveModel = modelAlias ?? "default"
        let cmdPreview = "claude -p\(useWarmSession ? " [warm]" : " [cold]") --model \(effectiveModel)"

        guard let claudeBin = HercaiPromptBuilder.findCLI(named: "claude") else {
            let msg = "`claude` CLI bulunamadı. Terminal’den kurup `claude login` ile Claude aboneliğinle oturum aç."
            throw OmniEngineError(
                message: msg,
                trace: AIExchangeTrace(
                    providerName: engineName,
                    modelName: effectiveModel,
                    endpointOrCommand: cmdPreview,
                    requestText: userText,
                    responseText: msg,
                    statusCode: 404,
                    durationMs: 0,
                    isError: true
                )
            )
        }

        let hasImage = !screenContext.isPrivacyMasked && (screenContext.jpegData?.isEmpty == false)
        // Fast Path: persistent warm NDJSON stream-json process (0ms process spawn after first turn!)
        // When a grounded screenshot is attached, use the image-enabled cold invocation so Claude can inspect the screenshot!
        if useWarmSession && !hasImage {
            if let warmReply = try? await SubscriptionWarmSessionManager.shared.sendClaudeTurn(
                executable: claudeBin,
                modelAlias: modelAlias,
                systemPrompt: HercaiPromptBuilder.systemInstruction,
                userMessage: userText
            ), !warmReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let elapsed = Int(Date().timeIntervalSince(startedAt) * 1000)
                let trace = AIExchangeTrace(
                    providerName: engineName,
                    modelName: effectiveModel,
                    endpointOrCommand: cmdPreview,
                    requestText: userText,
                    responseText: warmReply,
                    statusCode: 0,
                    durationMs: elapsed,
                    isError: false
                )
                return OpenAICompatibleOmniEngine.parseTurnResult(from: warmReply).withTrace(trace)
            }
        }

        let tmpDir = FileManager.default.temporaryDirectory
        var imageFile: URL?
        var effectiveUserText = userText
        if hasImage, let jpeg = screenContext.jpegData {
            let imgURL = tmpDir.appendingPathComponent("hercai-claude-screen-\(UUID().uuidString).jpg")
            try? jpeg.write(to: imgURL)
            imageFile = imgURL
            effectiveUserText += "\n\n[Live Grounded Screenshot attached at local path: \(imgURL.path) — Read this image carefully with your Read tool if needed to inspect exact UI/grid positions before returning JSON.]"
        }
        defer {
            if let imageFile { try? FileManager.default.removeItem(at: imageFile) }
        }

        var args = [
            "-p",
            "--output-format", "text",
            "--tools", imageFile != nil ? "Read" : "",
            "--append-system-prompt", HercaiPromptBuilder.systemInstruction
        ]
        if let modelAlias {
            args.append(contentsOf: ["--model", modelAlias])
        }
        let (code, stdout, stderr) = try await runCLIProcess(
            executable: claudeBin,
            arguments: args,
            stdinText: effectiveUserText
        )
        let elapsed = Int(Date().timeIntervalSince(startedAt) * 1000)
        guard code == 0 else {
            let msg = "Claude CLI hatası (kod \(code)). `claude login` oturumunu kontrol et: \(stderr.prefix(220))"
            let rawErr = [stdout, stderr].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n--- stderr ---\n")
            throw OmniEngineError(
                message: msg,
                trace: AIExchangeTrace(
                    providerName: engineName,
                    modelName: effectiveModel,
                    endpointOrCommand: cmdPreview,
                    requestText: userText,
                    responseText: rawErr.isEmpty ? msg : rawErr,
                    statusCode: Int(code),
                    durationMs: elapsed,
                    isError: true
                )
            )
        }

        let trace = AIExchangeTrace(
            providerName: engineName,
            modelName: effectiveModel,
            endpointOrCommand: cmdPreview,
            requestText: userText,
            responseText: stdout,
            statusCode: Int(code),
            durationMs: elapsed,
            isError: false
        )
        return OpenAICompatibleOmniEngine.parseTurnResult(from: stdout).withTrace(trace)
    }
}

/// Uses the user's logged-in Google Antigravity account via the official `agy` CLI (`agy -p`).
public struct AntigravityCLIOmniEngine: OmniEngineProtocol {
    public let engineName: String
    public let modelOverride: String?
    public let effort: String
    public let useWarmSession: Bool
    public let maxInputTokens: Int

    public init(
        engineName: String = "Antigravity CLI (agy)",
        modelOverride: String? = nil,
        effort: String = "low",
        useWarmSession: Bool = false,
        maxInputTokens: Int = ProviderSettings.defaultMaxInputTokens
    ) {
        self.engineName = engineName
        let trimmed = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelOverride = (trimmed?.isEmpty == true || trimmed?.lowercased() == "varsayılan") ? nil : trimmed
        self.effort = effort
        self.useWarmSession = useWarmSession
        self.maxInputTokens = max(1024, maxInputTokens)
    }

    public func planNextStep(
        userPrompt: String,
        screenContext: ScreenContext,
        history: [AgentTurn]
    ) async throws -> OmniTurnResult {
        let startedAt = Date()
        let userSection = HercaiPromptBuilder.buildUserPrompt(
            userPrompt: userPrompt,
            screenContext: screenContext,
            history: history,
            maxInputTokens: maxInputTokens
        )
        let effectiveModel = modelOverride ?? "Varsayılan"
        let cmdPreview = "agy -p\(useWarmSession ? " [warm]" : " [cold]") --output-format json --effort \(effort)" + (modelOverride.map { " --model \($0)" } ?? "")

        guard let agyBin = HercaiPromptBuilder.findCLI(named: "agy") else {
            let msg = "`agy` CLI kurulu değil. Sağlayıcılar → Antigravity CLI’dan 'Kur (agy)' butonuna tıkla veya `curl -fsSL https://antigravity.google/cli/install.sh | bash` çalıştır."
            throw OmniEngineError(
                message: msg,
                trace: AIExchangeTrace(
                    providerName: engineName,
                    modelName: effectiveModel,
                    endpointOrCommand: cmdPreview,
                    requestText: userSection,
                    responseText: msg,
                    statusCode: 404,
                    durationMs: 0,
                    isError: true
                )
            )
        }

        let hasImage = !screenContext.isPrivacyMasked && (screenContext.jpegData?.isEmpty == false)
        // Fast Path: persistent warm NDJSON stream-json process for Antigravity CLI
        if useWarmSession && !hasImage {
            if let warmReply = try? await SubscriptionWarmSessionManager.shared.sendAgyTurn(
                executable: agyBin,
                modelOverride: modelOverride,
                effort: effort,
                systemInstruction: HercaiPromptBuilder.systemInstruction,
                userMessage: userSection
            ), !warmReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let elapsed = Int(Date().timeIntervalSince(startedAt) * 1000)
                let trace = AIExchangeTrace(
                    providerName: engineName,
                    modelName: effectiveModel,
                    endpointOrCommand: cmdPreview,
                    requestText: userSection,
                    responseText: warmReply,
                    statusCode: 0,
                    durationMs: elapsed,
                    isError: false
                )
                return Self.parseAgyEnvelope(warmReply).withTrace(trace)
            }
        }

        let tmpDir = FileManager.default.temporaryDirectory
        let schemaFile = tmpDir.appendingPathComponent("hercai-agy-schema-\(UUID().uuidString).json")
        try CodexCLIOmniEngine.sharedOutputSchemaJSON.write(to: schemaFile, atomically: true, encoding: .utf8)
        var imageFile: URL?
        var effectiveUserSection = userSection
        if hasImage, let jpeg = screenContext.jpegData {
            let imgURL = tmpDir.appendingPathComponent("hercai-agy-screen-\(UUID().uuidString).jpg")
            try? jpeg.write(to: imgURL)
            imageFile = imgURL
            effectiveUserSection += "\n\n[Live Grounded Screenshot saved at: \(imgURL.path) — Inspect this image before returning your final JSON action plan.]"
        }
        defer {
            try? FileManager.default.removeItem(at: schemaFile)
            if let imageFile { try? FileManager.default.removeItem(at: imageFile) }
        }

        let combinedPrompt = """
        DO NOT execute shell commands or modify files. You are strictly a JSON desktop action planner for Hercai on macOS.
        \(HercaiPromptBuilder.systemInstruction)

        \(effectiveUserSection)
        """

        var args = [
            "-p", combinedPrompt,
            "--output-format", "json",
            "--effort", effort,
            "--json-schema", schemaFile.path
        ]
        if let modelOverride {
            args.append(contentsOf: ["--model", modelOverride])
        }

        let (code, stdout, stderr) = try await runCLIProcess(
            executable: agyBin,
            arguments: args
        )
        let elapsed = Int(Date().timeIntervalSince(startedAt) * 1000)
        guard code == 0 else {
            let errTail = String(stderr.trimmingCharacters(in: .whitespacesAndNewlines).suffix(260))
            let msg = "Antigravity CLI (agy) hatası (kod \(code)): \(errTail)"
            let rawErr = [stdout, stderr].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n--- stderr ---\n")
            throw OmniEngineError(
                message: msg,
                trace: AIExchangeTrace(
                    providerName: engineName,
                    modelName: effectiveModel,
                    endpointOrCommand: cmdPreview,
                    requestText: userSection,
                    responseText: rawErr.isEmpty ? msg : rawErr,
                    statusCode: Int(code),
                    durationMs: elapsed,
                    isError: true
                )
            )
        }

        let trace = AIExchangeTrace(
            providerName: engineName,
            modelName: effectiveModel,
            endpointOrCommand: cmdPreview,
            requestText: userSection,
            responseText: stdout,
            statusCode: Int(code),
            durationMs: elapsed,
            isError: false
        )
        return Self.parseAgyEnvelope(stdout).withTrace(trace)
    }

    /// Parses `agy --output-format json` envelope, preferring `structured_output` then `response`.
    public static func parseAgyEnvelope(_ rawStdout: String) -> OmniTurnResult {
        if let start = rawStdout.firstIndex(of: "{"),
           let end = rawStdout.lastIndex(of: "}"),
           let data = String(rawStdout[start...end]).data(using: .utf8),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let structured = root["structured_output"],
               let sData = try? JSONSerialization.data(withJSONObject: structured),
               let sJSON = String(data: sData, encoding: .utf8) {
                return OpenAICompatibleOmniEngine.parseTurnResult(from: sJSON)
            }
            if let responseText = root["response"] as? String {
                return OpenAICompatibleOmniEngine.parseTurnResult(from: responseText)
            }
        }
        return OpenAICompatibleOmniEngine.parseTurnResult(from: rawStdout)
    }
}

/// Direct Anthropic Claude Messages API engine (`/v1/messages`) with native JPEG vision support.
public struct AnthropicAPIOmniEngine: OmniEngineProtocol {
    public let engineName: String
    public let baseURL: URL
    public let modelName: String
    public let apiKey: String
    public let maxInputTokens: Int
    public let maxOutputTokens: Int

    public init(
        engineName: String = "Anthropic Claude API",
        baseURL: URL = URL(string: "https://api.anthropic.com/v1")!,
        modelName: String = "claude-sonnet-4-5",
        apiKey: String,
        maxInputTokens: Int = ProviderSettings.defaultMaxInputTokens,
        maxOutputTokens: Int = ProviderSettings.defaultMaxOutputTokens
    ) {
        self.engineName = engineName
        self.baseURL = baseURL
        self.modelName = modelName
        self.apiKey = apiKey
        self.maxInputTokens = max(1024, maxInputTokens)
        self.maxOutputTokens = max(256, maxOutputTokens)
    }

    public func planNextStep(
        userPrompt: String,
        screenContext: ScreenContext,
        history: [AgentTurn]
    ) async throws -> OmniTurnResult {
        let startedAt = Date()
        let endpoint = baseURL.appendingPathComponent("messages")
        let userSection = HercaiPromptBuilder.buildUserPrompt(
            userPrompt: userPrompt,
            screenContext: screenContext,
            history: history,
            maxInputTokens: maxInputTokens
        )

        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let msg = "Anthropic API anahtarı boş. Sağlayıcılar sekmesinden API anahtarını gir veya Claude Aboneliği (CLI) seçeneğini kullan."
            throw OmniEngineError(
                message: msg,
                trace: AIExchangeTrace(
                    providerName: engineName,
                    modelName: modelName,
                    endpointOrCommand: "POST \(endpoint.absoluteString)",
                    requestText: userSection,
                    responseText: msg,
                    statusCode: 401,
                    durationMs: 0,
                    isError: true
                )
            )
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        var contentBlocks: [[String: Any]] = []
        var imageNote = ""
        if !screenContext.isPrivacyMasked, let jpegData = screenContext.jpegData {
            contentBlocks.append([
                "type": "image",
                "source": [
                    "type": "base64",
                    "media_type": "image/jpeg",
                    "data": jpegData.base64EncodedString()
                ]
            ])
            imageNote = "\n\n[Ekran Görüntüsü Eki: JPEG \(jpegData.count / 1024) KB]"
        }
        contentBlocks.append([
            "type": "text",
            "text": userSection
        ])

        var body: [String: Any] = [
            "model": modelName,
            "max_tokens": maxOutputTokens,
            "temperature": 0.1,
            "system": HercaiPromptBuilder.systemInstruction,
            "messages": [
                ["role": "user", "content": contentBlocks]
            ]
        ]

        var data = Data()
        var response: URLResponse = URLResponse()
        for attempt in 1...3 {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            do {
                (data, response) = try await URLSession.shared.data(for: request)
            } catch {
                let elapsed = Int(Date().timeIntervalSince(startedAt) * 1000)
                let msg = "Anthropic API bağlantı hatası: \(error.localizedDescription)"
                throw OmniEngineError(
                    message: msg,
                    trace: AIExchangeTrace(
                        providerName: engineName,
                        modelName: modelName,
                        endpointOrCommand: "POST \(endpoint.absoluteString)",
                        requestText: userSection + imageNote,
                        responseText: error.localizedDescription,
                        statusCode: nil,
                        durationMs: elapsed,
                        isError: true
                    )
                )
            }

            let httpCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200...299).contains(httpCode) {
                break
            }
            let errText = (String(data: data, encoding: .utf8) ?? "").lowercased()
            if (httpCode == 400 || httpCode == 422),
               attempt < 3,
               let currentMax = body["max_tokens"] as? Int,
               currentMax > 4096,
               errText.contains("max_tokens") {
                body["max_tokens"] = currentMax > 8192 ? 8192 : 4096
                continue
            }
            break
        }

        let elapsed = Int(Date().timeIntervalSince(startedAt) * 1000)
        let rawBody = String(data: data, encoding: .utf8) ?? ""
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let msg = "Anthropic API hatası (HTTP \(code)): \(rawBody.prefix(220))"
            throw OmniEngineError(
                message: msg,
                trace: AIExchangeTrace(
                    providerName: engineName,
                    modelName: modelName,
                    endpointOrCommand: "POST \(endpoint.absoluteString)",
                    requestText: userSection + imageNote,
                    responseText: rawBody.isEmpty ? msg : rawBody,
                    statusCode: code,
                    durationMs: elapsed,
                    isError: true
                )
            )
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = root["content"] as? [[String: Any]] else {
            let msg = "Claude API yanıtı çözümlenemedi."
            throw OmniEngineError(
                message: msg,
                trace: AIExchangeTrace(
                    providerName: engineName,
                    modelName: modelName,
                    endpointOrCommand: "POST \(endpoint.absoluteString)",
                    requestText: userSection + imageNote,
                    responseText: rawBody,
                    statusCode: http.statusCode,
                    durationMs: elapsed,
                    isError: true
                )
            )
        }

        let text = content.compactMap { $0["text"] as? String }.joined(separator: "\n")
        let trace = AIExchangeTrace(
            providerName: engineName,
            modelName: modelName,
            endpointOrCommand: "POST \(endpoint.absoluteString)",
            requestText: userSection + imageNote,
            responseText: text,
            statusCode: http.statusCode,
            durationMs: elapsed,
            isError: false
        )
        return OpenAICompatibleOmniEngine.parseTurnResult(from: text).withTrace(trace)
    }
}

private final class LockedDataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()

    func append(_ data: Data) {
        lock.lock()
        storage.append(data)
        lock.unlock()
    }

    func snapshotString() -> String {
        lock.lock()
        let copy = storage
        lock.unlock()
        return String(data: copy, encoding: .utf8) ?? ""
    }
}

private final class CLIResumeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var settled = false

    func tryClaim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if settled { return false }
        settled = true
        return true
    }
}

private func runCLIProcess(
    executable: String,
    arguments: [String],
    stdinText: String? = nil,
    timeoutSeconds: Double = 75
) async throws -> (Int32, String, String) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = arguments
    proc.currentDirectoryURL = FileManager.default.temporaryDirectory
    proc.environment = HercaiPromptBuilder.enrichedEnvironment()

    let outPipe = Pipe()
    let errPipe = Pipe()
    proc.standardOutput = outPipe
    proc.standardError = errPipe

    let outBuf = LockedDataBuffer()
    let errBuf = LockedDataBuffer()

    // Drain pipes continuously to prevent 64KB buffer deadlocks on verbose CLI output
    outPipe.fileHandleForReading.readabilityHandler = { fh in
        let chunk = fh.availableData
        if !chunk.isEmpty { outBuf.append(chunk) }
    }
    errPipe.fileHandleForReading.readabilityHandler = { fh in
        let chunk = fh.availableData
        if !chunk.isEmpty { errBuf.append(chunk) }
    }

    let inPipe = Pipe()
    if stdinText != nil {
        proc.standardInput = inPipe
    }

    let claim = CLIResumeFlag()

    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            let watchdog = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            watchdog.schedule(deadline: .now() + .milliseconds(Int(max(5.0, timeoutSeconds) * 1000)))
            watchdog.setEventHandler {
                guard claim.tryClaim() else { return }
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                if proc.isRunning {
                    let pid = proc.processIdentifier
                    proc.terminate()
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.3) {
                        if proc.isRunning { kill(pid, SIGKILL) }
                    }
                }
                let partialOut = outBuf.snapshotString()
                let partialErr = errBuf.snapshotString()
                let msg = "CLI süreci zaman aşımına uğradı (\(Int(timeoutSeconds)) sn) — otomatik sıfırlandı."
                continuation.resume(returning: (124, partialOut, partialErr.isEmpty ? msg : "\(partialErr)\n\(msg)"))
            }
            watchdog.resume()

            proc.terminationHandler = { p in
                watchdog.cancel()
                guard claim.tryClaim() else { return }
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                let remOut = outPipe.fileHandleForReading.readDataToEndOfFile()
                if !remOut.isEmpty { outBuf.append(remOut) }
                let remErr = errPipe.fileHandleForReading.readDataToEndOfFile()
                if !remErr.isEmpty { errBuf.append(remErr) }
                continuation.resume(returning: (p.terminationStatus, outBuf.snapshotString(), errBuf.snapshotString()))
            }

            do {
                try proc.run()
                if let stdinText, let data = stdinText.data(using: .utf8) {
                    inPipe.fileHandleForWriting.write(data)
                    try? inPipe.fileHandleForWriting.close()
                }
            } catch {
                watchdog.cancel()
                guard claim.tryClaim() else { return }
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(throwing: error)
            }
        }
    } onCancel: {
        if proc.isRunning {
            let pid = proc.processIdentifier
            proc.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) {
                if proc.isRunning { kill(pid, SIGKILL) }
            }
        }
    }
}
