import XCTest
import SwiftUI
import AppKit
import HercaiCore
import HercaiModels
import HercaiActions
import HercaiCapture
import HercaiOverlay

final class HercaiTests: XCTestCase {
    @MainActor
    func testCatalogLoadsDefaultsAndChecksM2RAMCompatibility() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hercai-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let m2_8GB = HardwareProfile(chipName: "Apple M2", totalRAMGB: 8, safeModelRAMBudgetGB: 4.4)
        let hub = ModelHubManager(modelsRootURL: tempDir, hardware: m2_8GB)

        XCTAssertFalse(hub.models.isEmpty, "Yerleşik models-catalog.json yüklenmeli")
        XCTAssertEqual(hub.activeASRModel?.id, "qwen3-asr-0.6b-mlx")
        XCTAssertTrue(
            ["codex-subscription-default", "lfm3-omni-2b-gguf"].contains(hub.activeOmniModel?.id ?? ""),
            "Varsayılan beyin codex CLI kuruluysa codex-subscription-default, değilse lfm3-omni-2b-gguf olmalı"
        )

        if let qwenASR = hub.models.first(where: { $0.id == "qwen3-asr-0.6b-mlx" }) {
            XCTAssertEqual(hub.compatibility(for: qwenASR), .recommended)
        }
        if let lfm = hub.models.first(where: { $0.id == "lfm3-omni-2b-gguf" }) {
            XCTAssertEqual(hub.compatibility(for: lfm), .recommended)
        }
        if let qwen30B = hub.models.first(where: { $0.id == "qwen3-omni-30b-a3b-mlx" }) {
            XCTAssertEqual(hub.compatibility(for: qwen30B), .insufficientRAM(requiredGB: 32))
        }
    }

    func testActionRiskClassification() {
        XCTAssertEqual(AgentAction.scroll(deltaX: 0, deltaY: -3).riskLevel, .low)
        XCTAssertEqual(AgentAction.highlightElement(id: 1, note: "Burada").riskLevel, .low)
        XCTAssertEqual(AgentAction.typeText(text: "merhaba").riskLevel, .medium)
        XCTAssertEqual(AgentAction.clickElement(id: 4, label: "Ara").riskLevel, .medium)
        XCTAssertEqual(AgentAction.clickElement(id: 5, label: "Hesabı Sil").riskLevel, .high)
        XCTAssertEqual(AgentAction.runShell(command: "rm -rf /tmp/foo").riskLevel, .high)
    }

    func testOmniJSONActionParsing() {
        let fencedResponse = """
        ```json
        {
          "thought": "Safari'de arama butonuna tıklayacağım",
          "spokenReply": "Arama çubuğuna tıklıyorum.",
          "actions": [
            {"type": "clickElement", "id": 3, "label": "Ara"},
            {"type": "typeText", "text": "Hercai"},
            {"type": "pressShortcut", "keys": ["return"]}
          ]
        }
        ```
        """
        let result = OpenAICompatibleOmniEngine.parseTurnResult(from: fencedResponse)
        XCTAssertEqual(result.spokenReply, "Arama çubuğuna tıklıyorum.")
        XCTAssertEqual(result.actions.count, 3)
        XCTAssertEqual(result.actions[0], .clickElement(id: 3, label: "Ara"))
        XCTAssertEqual(result.actions[1], .typeText(text: "Hercai"))
        XCTAssertEqual(result.actions[2], .pressShortcut(keys: ["return"]))
    }

    func testPrivacyShieldMasksElementsInSummaryJSON() {
        let ctx = ScreenContext(
            appName: "1Password",
            bundleIdentifier: "com.1password.1password",
            windowTitle: "[Privacy Shield Aktif]",
            screenSize: CGSize(width: 1440, height: 900),
            isPrivacyMasked: true,
            elements: [
                UIElementNode(id: 1, role: "TextField", label: "Secret", x: 10, y: 10, width: 100, height: 24, isSecure: true)
            ]
        )
        let json = ctx.compactSummaryJSON()
        XCTAssertTrue(json.contains("\"privacyMasked\":true"))
        XCTAssertFalse(json.contains("Secret"))
    }

    func testPCM16WAVEncoderProducesValidHeader() {
        let samples: [Float] = [0.0, 0.5, -0.5, 1.0, -1.0]
        let wav = PCM16WAVEncoder.encode(samples: samples, sampleRate: 16_000)
        XCTAssertEqual(wav.count, 44 + samples.count * 2)
        XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav[8..<12], encoding: .ascii), "WAVE")
    }

    @MainActor
    func testElementResolutionPrefersMatchingLabelWhenIDDrifts() {
        let elements = [
            UIElementNode(id: 1, role: "Button", label: "Close", x: 10, y: 10, width: 24, height: 24),
            UIElementNode(id: 2, role: "SearchField", label: "Search", x: 100, y: 10, width: 200, height: 28),
            UIElementNode(id: 3, role: "Button", label: "Download", x: 320, y: 10, width: 80, height: 28)
        ]
        let executor = ActionExecutor()
        // Model drifted ID to 12, but gave accurate label "Search"
        let resolved = executor.resolveElement(id: 12, label: "Search", in: elements)
        XCTAssertEqual(resolved?.id, 2)
        XCTAssertEqual(resolved?.label, "Search")
    }

    func testCompactPromptDescriptionIncludesExactIDs() {
        let ctx = ScreenContext(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            windowTitle: "GitHub",
            browserURL: "https://github.com",
            screenSize: CGSize(width: 1440, height: 900),
            isPrivacyMasked: false,
            elements: [
                UIElementNode(id: 4, role: "Button", label: "Sign in", x: 100, y: 50, width: 80, height: 30)
            ],
            perceptionSources: ["AX", "DOM"]
        )
        let desc = ctx.compactPromptDescription()
        XCTAssertTrue(desc.contains("id=4 | Button | \"Sign in\""))
        XCTAssertTrue(desc.contains("Browser URL: https://github.com"))
        XCTAssertTrue(desc.contains("AX + DOM"))
        XCTAssertFalse(desc.contains("id=12"))
    }

    @MainActor
    func testProviderManagerIsolatesKeysAndModelsPerProvider() {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("hercai-providers-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let pm = ProviderManager(storageURL: tmp)
        pm.update(.openRouter) {
            $0.apiKey = "sk-or-test-key"
            $0.modelID = "google/gemini-2.5-flash"
        }
        pm.update(.gemini) {
            $0.apiKey = "AIza-test-key"
            $0.modelID = "gemini-2.5-flash"
        }
        pm.update(.anthropic) {
            $0.apiKey = "sk-ant-test-key"
            $0.modelID = "claude-sonnet-4-5"
        }
        pm.update(.nvidiaNIM) {
            $0.apiKey = "nvapi-test-key"
            $0.modelID = "meta/llama-3.2-11b-vision-instruct"
        }
        pm.update(.groq) {
            $0.apiKey = "gsk-test-key"
            $0.modelID = "llama-3.3-70b-versatile"
        }
        pm.update(.cerebras) {
            $0.apiKey = "csk-test-key"
            $0.modelID = "qwen-3-32b"
        }
        pm.activeProviderID = .nvidiaNIM

        let reloaded = ProviderManager(storageURL: tmp)
        XCTAssertEqual(reloaded.activeProviderID, .nvidiaNIM)
        XCTAssertEqual(reloaded.settings(for: .openRouter).apiKey, "sk-or-test-key")
        XCTAssertEqual(reloaded.settings(for: .groq).apiKey, "gsk-test-key")
        XCTAssertEqual(reloaded.settings(for: .groq).baseURL, "https://api.groq.com/openai/v1")
        XCTAssertEqual(reloaded.settings(for: .cerebras).apiKey, "csk-test-key")
        XCTAssertEqual(reloaded.settings(for: .cerebras).baseURL, "https://api.cerebras.ai/v1")
        XCTAssertEqual(reloaded.settings(for: .nvidiaNIM).apiKey, "nvapi-test-key")
        XCTAssertEqual(reloaded.settings(for: .nvidiaNIM).baseURL, "https://integrate.api.nvidia.com/v1")
        XCTAssertEqual(reloaded.settings(for: .gemini).apiKey, "AIza-test-key")
        XCTAssertEqual(reloaded.settings(for: .anthropic).apiKey, "sk-ant-test-key")
        XCTAssertEqual(reloaded.settings(for: .openAI).apiKey, "")
    }

    func testNewDOMSystemAndOnDemandScreenshotActionParsing() {
        let json = """
        {
          "thought": "Multi-step DOM + macOS tools",
          "spokenReply": "İşlemleri sırayla yapıyorum.",
          "actions": [
            {"type": "domClick", "query": "Abone Ol"},
            {"type": "domType", "query": "search", "text": "Swift 6", "submit": true},
            {"type": "systemControl", "command": "volume_set", "value": 45},
            {"type": "createNote", "title": "Alışveriş", "body": "Süt, kahve"},
            {"type": "createReminder", "title": "Toplantı", "due": "15:00"},
            {"type": "wait", "milliseconds": 600},
            {"type": "requestScreenshot", "reason": "Canvas grafiği incelemek için"},
            {"type": "seekVideo", "seconds": 960},
            {"type": "drag", "fromX": 100, "fromY": 500, "toX": 600, "toY": 500}
          ]
        }
        """
        let result = OpenAICompatibleOmniEngine.parseTurnResult(from: json)
        XCTAssertEqual(result.actions.count, 9)
        XCTAssertEqual(result.actions[0], .domClick(query: "Abone Ol"))
        XCTAssertEqual(result.actions[1], .domType(query: "search", text: "Swift 6", submit: true))
        XCTAssertEqual(result.actions[2], .systemControl(command: "volume_set", value: 45))
        XCTAssertEqual(result.actions[3], .createNote(title: "Alışveriş", body: "Süt, kahve"))
        XCTAssertEqual(result.actions[4], .createReminder(title: "Toplantı", due: "15:00"))
        XCTAssertEqual(result.actions[5], .wait(milliseconds: 600))
        XCTAssertEqual(result.actions[6], .requestScreenshot(reason: "Canvas grafiği incelemek için"))
        XCTAssertEqual(result.actions[7], .seekVideo(seconds: 960))
        XCTAssertEqual(result.actions[8], .drag(fromX: 100, fromY: 500, toX: 600, toY: 500))

        XCTAssertEqual(AgentAction.requestScreenshot(reason: "test").riskLevel, .low)
        XCTAssertEqual(AgentAction.wait(milliseconds: 300).riskLevel, .low)
        XCTAssertEqual(AgentAction.systemControl(command: "mute", value: nil).riskLevel, .low)
        XCTAssertEqual(AgentAction.domClick(query: "Hesabı Sil").riskLevel, .high)
        XCTAssertEqual(AgentAction.domClick(query: "Oynat").riskLevel, .medium)
    }

    func testAgyEnvelopeExtractsStructuredOutput() {
        let envelope = """
        {
          "session_id": "abc-123",
          "response": "",
          "structured_output": {
            "thought": "Not ekliyorum",
            "spokenReply": "Notunuzu oluşturdum.",
            "actions": [
              {"type": "createNote", "title": "Test", "body": "İçerik"}
            ]
          }
        }
        """
        let parsed = AntigravityCLIOmniEngine.parseAgyEnvelope(envelope)
        XCTAssertEqual(parsed.spokenReply, "Notunuzu oluşturdum.")
        XCTAssertEqual(parsed.actions, [.createNote(title: "Test", body: "İçerik")])
    }

    func testOmniEngineErrorPreservesRequestAndResponseTrace() {
        let trace = AIExchangeTrace(
            providerName: "NVIDIA NIM",
            modelName: "meta/llama-3.2-11b-vision-instruct",
            endpointOrCommand: "POST https://integrate.api.nvidia.com/v1/chat/completions",
            requestText: "User request: Safari aç",
            responseText: "{\"error\":{\"message\":\"service unavailable\"}}",
            statusCode: 503,
            durationMs: 1240,
            isError: true
        )
        let err = OmniEngineError(message: "Model sunucusu yanıt vermedi (HTTP 503)", trace: trace)
        XCTAssertEqual(err.errorDescription, "Model sunucusu yanıt vermedi (HTTP 503)")
        XCTAssertTrue(err.trace.isError)
        XCTAssertEqual(err.trace.statusCode, 503)
        XCTAssertEqual(err.trace.requestText, "User request: Safari aç")
        XCTAssertTrue(err.trace.responseText.contains("service unavailable"))

        let turn = OmniTurnResult(spokenReply: "Tamam", actions: [.done(summary: "Bitti")]).withTrace(trace)
        XCTAssertEqual(turn.trace?.durationMs, 1240)
    }

    func testReasoningTruncationDetectionOnThinkingModels() {
        let truncatedPayload = """
        {
          "choices": [{
            "finish_reason": "length",
            "message": {
              "role": "assistant",
              "reasoning": "Thinking about YouTube search..."
            }
          }]
        }
        """.data(using: .utf8)!
        XCTAssertTrue(OpenAICompatibleOmniEngine.wasTruncatedInReasoning(truncatedPayload))
        XCTAssertThrowsError(try OpenAICompatibleOmniEngine.extractMessageContent(from: truncatedPayload)) { err in
            XCTAssertTrue(err.localizedDescription.contains("reasoning"))
        }
    }

    func testAnnotateAliasParsesAsLowRiskHighlightGuidance() {
        let json = """
        {
          "thought": "User wants to see where Dark Mode is",
          "spokenReply": "Koyu mod burada bulunuyor.",
          "actions": [
            {"type": "annotate", "id": 7, "note": "Koyu mod anahtarı burası"},
            {"type": "done", "summary": "Gösterildi"}
          ]
        }
        """
        let result = OpenAICompatibleOmniEngine.parseTurnResult(from: json)
        XCTAssertEqual(result.actions.count, 2)
        if case .highlightElement(let id, let note) = result.actions[0] {
            XCTAssertEqual(id, 7)
            XCTAssertEqual(note, "Koyu mod anahtarı burası")
            XCTAssertEqual(result.actions[0].riskLevel, .low)
        } else {
            XCTFail("Expected highlightElement from annotate alias")
        }
    }

    func testRoutineMatchingAndPrivacyBlacklistEnforcement() {
        let routine = HercaiRoutine(
            name: "Toplantı Modu",
            triggerPhrase: "toplantı modu",
            steps: ["system:mute", "openApp:Calendar"]
        )
        XCTAssertTrue(routine.matches(command: "Toplantı modu açar mısın"))
        XCTAssertFalse(routine.matches(command: "Safariyi aç"))

        let blocked = PrivacyBlacklistMatcher.defaultBlockedApps
        XCTAssertTrue(PrivacyBlacklistMatcher.isBlocked(appName: "1Password", bundleID: "com.1password.1password", blockedApps: blocked))
        XCTAssertTrue(PrivacyBlacklistMatcher.isBlocked(appName: "Parolalar", bundleID: "com.apple.Passwords", blockedApps: blocked))
        XCTAssertFalse(PrivacyBlacklistMatcher.isBlocked(appName: "Safari", bundleID: "com.apple.Safari", blockedApps: blocked))
    }

    func testDualModelRouterClassifiesFastVsSmartTiers() {
        XCTAssertEqual(
            DualModelRouter.classify(prompt: "Safari aç", step: 1, hasScreenshot: false, previousStepFailed: false),
            .fast
        )
        XCTAssertEqual(
            DualModelRouter.classify(prompt: "Bu ekrandaki kodu analiz edip hatayı düzelt", step: 1, hasScreenshot: false, previousStepFailed: false),
            .smart
        )
        XCTAssertEqual(
            DualModelRouter.classify(prompt: "Şuna tıkla", step: 1, hasScreenshot: true, previousStepFailed: false),
            .smart
        )
        XCTAssertEqual(
            DualModelRouter.classify(prompt: "Şuna tıkla", step: 2, hasScreenshot: false, previousStepFailed: true),
            .smart
        )
    }

    func testShortcutsMailCalendarFindFilesAndMCPActionParsing() {
        let json = """
        {
          "thought": "Use native macOS bridges and MCP",
          "spokenReply": "Hemen yapıyorum.",
          "actions": [
            {"type": "runShortcut", "name": "Sabah Özeti", "input": "Bugün"},
            {"type": "draftMail", "to": "ali@example.com", "subject": "Toplantı", "body": "Merhaba"},
            {"type": "createCalendarEvent", "title": "Demo", "startText": "yarın 14:00", "durationMinutes": 45},
            {"type": "findFiles", "query": "fatura.pdf", "revealFirst": true},
            {"type": "callMCPTool", "server": "filesystem", "tool": "read_file", "arguments": {"path": "/tmp/a.txt"}}
          ]
        }
        """
        let result = OpenAICompatibleOmniEngine.parseTurnResult(from: json)
        XCTAssertEqual(result.actions.count, 5)
        XCTAssertEqual(result.actions[0], .runShortcut(name: "Sabah Özeti", input: "Bugün"))
        XCTAssertEqual(result.actions[1], .draftMail(to: "ali@example.com", subject: "Toplantı", body: "Merhaba"))
        XCTAssertEqual(result.actions[2], .createCalendarEvent(title: "Demo", startText: "yarın 14:00", durationMinutes: 45))
        XCTAssertEqual(result.actions[3], .findFiles(query: "fatura.pdf", revealFirst: true))
        if case .callMCPTool(let server, let tool, let args) = result.actions[4] {
            XCTAssertEqual(server, "filesystem")
            XCTAssertEqual(tool, "read_file")
            XCTAssertTrue(args.contains("/tmp/a.txt"))
        } else {
            XCTFail("Expected callMCPTool action")
        }
    }

    func testSmartDictationCleanerAndSkillPackMatching() throws {
        let cleaned = SmartDictationCleaner.cleanLocal("ııı şey merhaba merhaba yarın hani toplantı yapalım .")
        XCTAssertEqual(cleaned, "Merhaba yarın toplantı yapalım.")

        let skill = HercaiSkill.starterSkills[0]
        XCTAssertTrue(skill.isRelevant(for: "Spotify'da sıradaki şarkıya geç"))
        XCTAssertFalse(skill.isRelevant(for: "Finder'da fatura ara"))

        let encoded = try JSONEncoder().encode(skill)
        let decoded = try JSONDecoder().decode(HercaiSkill.self, from: encoded)
        XCTAssertEqual(decoded, skill)
    }

    func testTTSSettingsLanguageAwareVoiceSelectionAndPersistence() throws {
        let trEdge = TTSSettings.presetVoices(for: .edgeNeural, language: "tr-TR")
        XCTAssertEqual(trEdge.first?.id, "tr-TR-EmelNeural")

        let enEdge = TTSSettings.presetVoices(for: .edgeNeural, language: "en-US")
        XCTAssertEqual(enEdge.first?.id, "en-US-AvaMultilingualNeural")

        let supertonic = TTSSettings.presetVoices(for: .supertonicLocal, language: "tr-TR")
        XCTAssertEqual(supertonic.first?.id, "F1")

        var settings = TTSSettings(engine: .openAITTS, speechRate: 1.15)
        settings.setVoiceID("nova", for: .openAITTS)
        settings.setAPIKey("sk-test-tts", for: .openAITTS)

        let data = try JSONEncoder().encode(settings)
        let reloaded = try JSONDecoder().decode(TTSSettings.self, from: data)
        XCTAssertEqual(reloaded.engine, .openAITTS)
        XCTAssertEqual(reloaded.selectedVoiceID(for: .openAITTS, language: "tr-TR"), "nova")
        XCTAssertEqual(reloaded.apiKey(for: .openAITTS), "sk-test-tts")
        XCTAssertEqual(reloaded.speechRate, 1.15)
    }

    @MainActor
    func testSkipAdDetectionGarbageFilterAndStrictElementResolution() {
        // 1. Garbled web/OCR strings like the real screenshot bug must be rejected
        XCTAssertTrue(AccessibilityTreeReader.isLikelyGarbageLabel("K81tt¥iVOSveVPSsabn alnWy trletVedTrYIztyaMedin+ httP8Jl"))
        XCTAssertTrue(LocalScreenOCR.isLikelyGarbageOCR("K81tt¥iVOSveVPSsabn alnWy trletVedTrYIztyaMedin+ httP8Jl"))
        XCTAssertFalse(AccessibilityTreeReader.isLikelyGarbageLabel("Skip"))
        XCTAssertFalse(AccessibilityTreeReader.isLikelyGarbageLabel("Reklamı Atla"))
        XCTAssertEqual(LocalScreenOCR.normalizeOCRToken("Skip >|"), "skip")

        // 2. Skip-ad query recognition
        XCTAssertTrue(ActionExecutor.isSkipAdQuery("__skip_ad__"))
        XCTAssertTrue(ActionExecutor.isSkipAdQuery("Reklamı geç"))
        XCTAssertTrue(ActionExecutor.isSkipAdQuery("Skip Ad"))
        XCTAssertTrue(ActionExecutor.isSkipAdQuery(".ytp-skip-ad-button"))
        XCTAssertFalse(ActionExecutor.isSkipAdQuery("Subscribe"))

        // 3. Strict resolveElement must NEVER click a garbage or mismatched ID when label is "Skip"
        let executor = ActionExecutor()
        let elements = [
            UIElementNode(id: 1, role: "Link", label: "#reklam", x: 100, y: 920, width: 80, height: 20),
            UIElementNode(id: 23, role: "Link", label: "K81tt¥iVOSveVPSsabn alnWy trletVedTrYIztyaMedin+ httP8Jl", x: 350, y: 950, width: 120, height: 20),
            UIElementNode(id: 24, role: "Button", label: "Subscribe", x: 250, y: 880, width: 90, height: 32)
        ]
        XCTAssertNil(executor.resolveElement(id: 23, label: "Skip", in: elements))
        XCTAssertNil(executor.resolveElement(id: 24, label: "Skip", in: elements))

        // When the actual Skip button IS present, it resolves cleanly even if the model slipped the ID
        let withSkip = elements + [
            UIElementNode(id: 42, role: "Button", label: "Skip", x: 880, y: 650, width: 92, height: 38)
        ]
        XCTAssertEqual(executor.resolveElement(id: 23, label: "Skip", in: withSkip)?.id, 42)
    }

    func testMultilingualLocalizationAndTTSVoicesCoverAllSupportedLanguages() {
        XCTAssertGreaterThanOrEqual(HercaiL10n.supportedLanguages.count, 22)
        XCTAssertEqual(HercaiL10n.t("Sağlayıcılar", lang: "tr-TR"), "Sağlayıcılar")
        XCTAssertEqual(HercaiL10n.t("Sağlayıcılar", lang: "en-US"), "Providers")
        XCTAssertEqual(HercaiL10n.t("Sağlayıcılar", lang: "de-DE"), "Anbieter")
        XCTAssertEqual(HercaiL10n.t("Sağlayıcılar", lang: "fr-FR"), "Fournisseurs")
        XCTAssertEqual(HercaiL10n.t("Sağlayıcılar", lang: "ja-JP"), "プロバイダー")
        XCTAssertEqual(HercaiL10n.t("Sağlayıcılar", lang: "ko-KR"), "제공자")
        XCTAssertEqual(HercaiL10n.t("Sağlayıcılar", lang: "zh-CN"), "模型提供商")
        XCTAssertEqual(HercaiL10n.t("Sağlayıcılar", lang: "ru-RU"), "Провайдеры")
        XCTAssertEqual(HercaiL10n.t("Sağlayıcılar", lang: "ar-SA"), "المزودون")

        for opt in HercaiL10n.supportedLanguages {
            XCTAssertFalse(HercaiL10n.ttsPreviewSentence(for: opt.code).isEmpty, "Missing TTS preview for \(opt.code)")
            XCTAssertFalse(TTSSettings.presetVoices(for: .edgeNeural, language: opt.code).isEmpty, "Missing Edge TTS voices for \(opt.code)")
        }
    }

    @MainActor
    func testWarmSubscriptionSessionProtocolAndTogglePropagation() throws {
        // 1. NDJSON user turn encoding ends with newline and preserves content
        let ndjsonData = try SubscriptionWarmSessionManager.encodeUserTurnNDJSON("Safari aç")
        let ndjsonStr = try XCTUnwrap(String(data: ndjsonData, encoding: .utf8))
        XCTAssertTrue(ndjsonStr.hasSuffix("\n"))
        XCTAssertTrue(ndjsonStr.contains("\"type\":\"user\""))
        XCTAssertTrue(ndjsonStr.contains("Safari aç"))

        // 2. stream-json assistant & result parsing
        let assist = SubscriptionWarmSessionManager.parseStreamJSONLine(#"{"type":"assistant","message":{"content":[{"type":"text","text":"{\"actions\":[]}"}]}}"#)
        XCTAssertEqual(assist.assistantText, #"{"actions":[]}"#)
        XCTAssertNil(assist.finalResult)

        let res = SubscriptionWarmSessionManager.parseStreamJSONLine(#"{"type":"result","is_error":false,"result":"{\"thought\":\"ok\",\"spokenReply\":\"Tamam\",\"actions\":[{\"type\":\"done\",\"summary\":\"Tamam\"}]}"}"#)
        XCTAssertNotNil(res.finalResult)
        XCTAssertNil(res.errorMessage)

        let errRes = SubscriptionWarmSessionManager.parseStreamJSONLine(#"{"type":"result","is_error":true,"result":"Unauthorized"}"#)
        XCTAssertEqual(errRes.errorMessage, "Unauthorized")

        // 3. ProviderManager propagates warm vs cold setting to all 3 subscription CLIs
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("providers-warm-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let pm = ProviderManager(storageURL: tmp)

        pm.useWarmSubscriptionSessions = true
        XCTAssertEqual((pm.makeEngine(for: .codexCLI) as? CodexCLIOmniEngine)?.useWarmSession, true)
        XCTAssertEqual((pm.makeEngine(for: .claudeCLI) as? ClaudeCLIOmniEngine)?.useWarmSession, true)
        XCTAssertEqual((pm.makeEngine(for: .antigravityCLI) as? AntigravityCLIOmniEngine)?.useWarmSession, true)

        pm.useWarmSubscriptionSessions = false
        XCTAssertEqual((pm.makeEngine(for: .codexCLI) as? CodexCLIOmniEngine)?.useWarmSession, false)
        XCTAssertEqual((pm.makeEngine(for: .claudeCLI) as? ClaudeCLIOmniEngine)?.useWarmSession, false)
        XCTAssertEqual((pm.makeEngine(for: .antigravityCLI) as? AntigravityCLIOmniEngine)?.useWarmSession, false)
    }

    @MainActor
    func testDrawPathParsingAndContinuousInterpolation() {
        let json = """
        {
          "thought": "Select Excalidraw pencil and draw a car",
          "spokenReply": "Araba çiziyorum.",
          "actions": [
            {"type": "pressShortcut", "keys": ["7"]},
            {"type": "drawPath", "points": [[300, 600], [700, 600], [650, 500], [380, 500]], "closePath": true},
            {"type": "drawPath", "points": [{"x": 380, "y": 620}, {"x": 420, "y": 620}], "closePath": false}
          ]
        }
        """
        let parsed = OpenAICompatibleOmniEngine.parseTurnResult(from: json)
        XCTAssertEqual(parsed.actions.count, 3)
        XCTAssertEqual(parsed.actions[1], .drawPath(points: [[300, 600], [700, 600], [650, 500], [380, 500]], closePath: true))
        XCTAssertEqual(parsed.actions[2], .drawPath(points: [[380, 620], [420, 620]], closePath: false))

        // Verify dense smooth interpolation closes loop cleanly
        let dense = ActionExecutor.interpolateDrawingPoints(
            [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100)],
            closePath: true,
            maxSegmentLength: 10
        )
        XCTAssertGreaterThan(dense.count, 30)
        XCTAssertEqual(dense.first, CGPoint(x: 0, y: 0))
        XCTAssertEqual(dense.last, CGPoint(x: 0, y: 0))
    }

    @MainActor
    func testCSSSelectorDetectionAndYouTubeVideoRecovery() {
        XCTAssertTrue(ActionExecutor.looksLikeCSSSelector("a.button"))
        XCTAssertTrue(ActionExecutor.looksLikeCSSSelector("a#video-title"))
        XCTAssertTrue(ActionExecutor.looksLikeCSSSelector(".ytd-thumbnail"))
        XCTAssertTrue(ActionExecutor.looksLikeCSSSelector("div > a[href*='/watch']"))
        XCTAssertFalse(ActionExecutor.looksLikeCSSSelector("Subscribe"))
        XCTAssertFalse(ActionExecutor.looksLikeCSSSelector("350 TL vs 10.000 TL Restoran"))

        let elements = [
            UIElementNode(id: 2, role: "Link", label: "YouTube Home", x: 10, y: 50, width: 80, height: 24),
            UIElementNode(id: 8, role: "Link", label: "Sign in", x: 1200, y: 50, width: 60, height: 24),
            UIElementNode(id: 21, role: "Link", label: "Google Cloud'u ücretsiz deneyin: 300$ kredi", x: 200, y: 240, width: 300, height: 30),
            UIElementNode(id: 27, role: "Link", label: "JARVIS ÇAY KOY - Hafta Sonu Sohbet Yayını 51/26", x: 200, y: 420, width: 420, height: 34)
        ]
        XCTAssertEqual(ActionExecutor.firstLikelyYouTubeVideoElement(in: elements)?.id, 27)
    }

    @MainActor
    func testChromeAddressBarAndSearchInputResolution() {
        XCTAssertTrue(ActionExecutor.isAddressBarQuery("Address and search bar", url: "https://www.youtube.com"))
        XCTAssertTrue(ActionExecutor.isAddressBarQuery("arama", url: "chrome://newtab/"))
        XCTAssertFalse(ActionExecutor.isAddressBarQuery("Search", url: "https://www.youtube.com"))

        let chromeElements = [
            UIElementNode(id: 1, role: "TextField", label: "Address and search bar", x: 180, y: 52, width: 700, height: 30),
            UIElementNode(id: 2, role: "ComboBox", label: "Search", x: 380, y: 120, width: 460, height: 36),
            UIElementNode(id: 3, role: "Button", label: "Search", x: 850, y: 120, width: 52, height: 36)
        ]
        // Must pick the page's Search ComboBox (#2), NOT the Search Button (#3) or Chrome Omnibox (#1)!
        XCTAssertEqual(ActionExecutor.resolveInputElement(query: "Search", in: chromeElements)?.id, 2)
        XCTAssertEqual(ActionExecutor.resolveInputElement(query: "input[name=search_query]", in: chromeElements)?.id, 2)
    }

    func testDrawingGeometryAndModelDrivenDrawStrokesParsing() {
        let circle = DrawingGeometry.shapeStroke(shape: "circle", cx: 500, cy: 500, rx: 60, ry: 60)
        XCTAssertTrue(circle.closePath)
        XCTAssertGreaterThanOrEqual(circle.points.count, 30)

        let smooth = DrawingGeometry.catmullRom([
            CGPoint(x: 100, y: 200),
            CGPoint(x: 200, y: 120),
            CGPoint(x: 350, y: 120),
            CGPoint(x: 450, y: 200)
        ], samplesPerSegment: 5)
        XCTAssertGreaterThan(smooth.count, 12)

        let json = """
        {
          "thought": "Plan car silhouette and wheels myself",
          "spokenReply": "Araba çiziyorum.",
          "actions": [
            {"type": "drawStrokes", "strokes": [[[250, 620], [320, 480], [650, 480], [740, 620]], [[360, 480], [430, 380], [580, 380], [640, 480]]], "closePaths": [false, false]},
            {"type": "drawShape", "shape": "circle", "cx": 360, "cy": 630, "r": 55}
          ]
        }
        """
        let parsed = OpenAICompatibleOmniEngine.parseTurnResult(from: json)
        XCTAssertEqual(parsed.actions.count, 2)
        XCTAssertEqual(
            parsed.actions[0],
            .drawStrokes(
                strokes: [
                    [[250, 620], [320, 480], [650, 480], [740, 620]],
                    [[360, 480], [430, 380], [580, 380], [640, 480]]
                ],
                closePaths: [false, false]
            )
        )
        XCTAssertEqual(parsed.actions[1], .drawShape(shape: "circle", cx: 360, cy: 630, rx: 55, ry: 55, startDeg: 0, endDeg: 360))
    }

    @MainActor
    func testPerProviderTokenLimitsAndInputBudgetClipping() throws {
        // Backward-compatible decoding of legacy provider JSON without token fields
        let legacyJSON = """
        {"apiKey":"k","baseURL":"https://api.openai.com/v1","modelID":"gpt-4o","reasoningEffort":"low"}
        """
        let decoded = try JSONDecoder().decode(ProviderSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.maxInputTokens, ProviderSettings.defaultMaxInputTokens)
        XCTAssertEqual(decoded.maxOutputTokens, ProviderSettings.defaultMaxOutputTokens)
        XCTAssertEqual(ProviderSettings.defaultMaxOutputTokens, 16_384)

        // Custom per-provider input/output token limits propagate into created engines
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("hercai-token-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let pm = ProviderManager(storageURL: tempURL)
        pm.update(.openRouter) {
            $0.apiKey = "sk-or-test"
            $0.modelID = "qwen/qwen3-235b"
            $0.maxInputTokens = 65_536
            $0.maxOutputTokens = 32_768
        }
        let orEngine = pm.makeEngine(for: .openRouter) as? OpenAICompatibleOmniEngine
        XCTAssertEqual(orEngine?.maxInputTokens, 65_536)
        XCTAssertEqual(orEngine?.maxOutputTokens, 32_768)

        pm.update(.anthropic) {
            $0.apiKey = "sk-ant-test"
            $0.maxInputTokens = 32_768
            $0.maxOutputTokens = 8_192
        }
        let claudeEngine = pm.makeEngine(for: .anthropic) as? AnthropicAPIOmniEngine
        XCTAssertEqual(claudeEngine?.maxInputTokens, 32_768)
        XCTAssertEqual(claudeEngine?.maxOutputTokens, 8_192)

        // Input budget clipper trims oversized prompts cleanly to configured budget
        let huge = String(repeating: "A", count: 40_000)
        let clipped = HercaiPromptBuilder.clipToInputTokenBudget(huge, maxInputTokens: 2_048)
        XCTAssertLessThan(clipped.count, 5_000)
        XCTAssertTrue(clipped.contains("input truncated to 2048 token budget"))
    }

    @MainActor
    func testDynamicIslandClickThroughProtectsBrowserAddressBar() {
        // Primary screen height = 956 (AppKit bottom-left). Expanded notch frame at top center: y = 838..956, height = 118
        let notchFrame = CGRect(x: 530, y: 838, width: 410, height: 118)
        let topStripHeight: CGFloat = 42

        // 1. Clicking Mic / Gear / ESC inside the top notch/menu-bar strip -> MUST receive clicks
        let topButtonPoint = CGPoint(x: 880, y: 938)
        XCTAssertFalse(OverlayWindowController.shouldNotchIgnoreMouseEvents(
            mousePoint: topButtonPoint,
            notchFrame: notchFrame,
            interactiveTopHeight: topStripHeight,
            isAskBarOpen: false,
            isAutomationClickThrough: false
        ))

        // 2. Clicking the browser URL/search bar underneath the lower expanded black box -> MUST pass through!
        let browserAddressBarPoint = CGPoint(x: 735, y: 878)
        XCTAssertTrue(OverlayWindowController.shouldNotchIgnoreMouseEvents(
            mousePoint: browserAddressBarPoint,
            notchFrame: notchFrame,
            interactiveTopHeight: topStripHeight,
            isAskBarOpen: false,
            isAutomationClickThrough: false
        ))

        // 3. During Hercai synthetic click automation -> ALWAYS pass through, even inside the top strip!
        XCTAssertTrue(OverlayWindowController.shouldNotchIgnoreMouseEvents(
            mousePoint: topButtonPoint,
            notchFrame: notchFrame,
            interactiveTopHeight: topStripHeight,
            isAskBarOpen: false,
            isAutomationClickThrough: true
        ))

        // 4. While Ask Bar text input is open -> MUST receive clicks so user can type/submit
        XCTAssertFalse(OverlayWindowController.shouldNotchIgnoreMouseEvents(
            mousePoint: browserAddressBarPoint,
            notchFrame: notchFrame,
            interactiveTopHeight: topStripHeight,
            isAskBarOpen: true,
            isAutomationClickThrough: false
        ))
    }

    @MainActor
    func testSpatialPromptGroundingVisualAnnotatorAndCornerPreservingSmoothing() {
        // 1. Spatial coordinates appear in compactPromptDescription
        let ctx = ScreenContext(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            windowTitle: "Excalidraw",
            browserURL: "https://excalidraw.com",
            screenSize: CGSize(width: 1440, height: 900),
            windowFrame: CGRect(x: 0, y: 25, width: 1440, height: 875),
            displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isPrivacyMasked: false,
            elements: [
                UIElementNode(id: 7, role: "TextField", label: "Address and search bar", x: 360, y: 50, width: 720, height: 32)
            ],
            perceptionSources: ["AX", "URL", "Image(Grid1000)"]
        )
        let desc = ctx.compactPromptDescription()
        XCTAssertTrue(desc.contains("@(500,73,500x36)"))
        XCTAssertTrue(ActionExecutor.isExcalidrawSurface(ctx))

        // 2. Corner-preserving smoothing preserves sharp 90-degree corners (zero Catmull-Rom overshoot!)
        let sharpBox = [
            CGPoint(x: 100, y: 100),
            CGPoint(x: 300, y: 100),
            CGPoint(x: 300, y: 250),
            CGPoint(x: 100, y: 250)
        ]
        let smoothedBox = DrawingGeometry.smoothPolyline(sharpBox, closePath: true, samplesPerSegment: 4)
        XCTAssertTrue(smoothedBox.contains(where: { hypot($0.x - 300, $0.y - 100) < 0.5 }))
        XCTAssertTrue(smoothedBox.allSatisfy { $0.x >= 99.5 && $0.x <= 300.5 && $0.y >= 99.5 && $0.y <= 250.5 })

        // 3. VisualGroundingAnnotator cleanly renders both .coordinateGrid and .setOfMark onto a CGImage
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let rawCtx = CGContext(
            data: nil,
            width: 320,
            height: 200,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        rawCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        rawCtx.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
        let baseImg = rawCtx.makeImage()!

        let gridImg = VisualGroundingAnnotator.annotate(
            image: baseImg,
            mode: .coordinateGrid,
            displayFrame: ctx.displayFrame,
            windowFrame: ctx.windowFrame
        )
        XCTAssertEqual(gridImg.width, 320)
        XCTAssertEqual(gridImg.height, 200)

        let somImg = VisualGroundingAnnotator.annotate(
            image: baseImg,
            mode: .setOfMark,
            elements: ctx.elements,
            displayFrame: ctx.displayFrame
        )
        XCTAssertEqual(somImg.width, 320)
        XCTAssertEqual(somImg.height, 200)
    }

    func testDrawSVGParsingAndExcalidrawVectorConversion() throws {
        let sampleSVG = """
        <svg viewBox="0 0 800 400" xmlns="http://www.w3.org/2000/svg">
          <defs>
            <linearGradient id="ferrariRed">
              <stop offset="0%" stop-color="#dc2626"/>
              <stop offset="100%" stop-color="#991b1b"/>
            </linearGradient>
          </defs>
          <ellipse cx="400" cy="330" rx="310" ry="22" fill="#94a3b8" opacity="0.35"/>
          <path d="M 100 280 C 120 220 220 205 290 200 C 360 140 500 135 585 190 L 690 210 C 715 225 715 270 695 280 Z" fill="url(#ferrariRed)" stroke="#7f1d1d" stroke-width="3"/>
          <path d="M 310 198 C 365 152 480 150 545 195 Z" fill="#1e293b" stroke="#0f172a" stroke-width="2"/>
          <g transform="translate(220, 285)">
            <circle cx="0" cy="0" r="46" fill="#111827"/>
            <circle cx="0" cy="0" r="28" fill="#cbd5e1"/>
          </g>
          <g transform="translate(590, 285)">
            <circle cx="0" cy="0" r="46" fill="#111827"/>
            <circle cx="0" cy="0" r="28" fill="#cbd5e1"/>
          </g>
          <rect x="675" y="218" width="24" height="14" rx="4" fill="#facc15"/>
        </svg>
        """

        // 1. JSON action parser handles drawSVG cleanly
        let actionJSON = try JSONSerialization.data(withJSONObject: [
            "thought": "Draw sleek red sports car as native vector SVG",
            "spokenReply": "Kırmızı spor arabayı vektör olarak çiziyorum.",
            "actions": [
                ["type": "drawSVG", "svg": sampleSVG, "width": 720, "height": 360]
            ]
        ])
        let parsed = OpenAICompatibleOmniEngine.parseTurnResult(from: String(decoding: actionJSON, as: UTF8.self))
        XCTAssertEqual(parsed.actions.count, 1)
        if case .drawSVG(let svg, let w, let h) = parsed.actions[0] {
            XCTAssertTrue(svg.contains("<svg"))
            XCTAssertEqual(w, 720)
            XCTAssertEqual(h, 360)
        } else {
            XCTFail("Expected drawSVG action")
        }

        // 2. Converter produces valid Excalidraw v2 clipboard JSON with resolved gradient color, ellipses, rects, and closed polygon lines
        let converted = try XCTUnwrap(SVGToExcalidrawConverter.convert(svg: sampleSVG, targetWidth: 720, targetHeight: 360))
        XCTAssertEqual(converted.elementCount, 8)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(converted.clipboardJSON.utf8)) as? [String: Any])
        XCTAssertEqual(root["type"] as? String, "excalidraw/clipboard")
        let elements = try XCTUnwrap(root["elements"] as? [[String: Any]])
        XCTAssertEqual(elements.count, 8)

        // Gradient url(#ferrariRed) resolved to #dc2626 and closed as solid polygon
        let body = elements[1]
        XCTAssertEqual(body["type"] as? String, "line")
        XCTAssertEqual(body["backgroundColor"] as? String, "#dc2626")
        XCTAssertEqual(body["polygon"] as? Bool, true)
        XCTAssertEqual(body["roughness"] as? Int, 0)

        // All elements share the same groupId
        let groupIds = Set(elements.compactMap { ($0["groupIds"] as? [String])?.first })
        XCTAssertEqual(groupIds.count, 1)
    }

    func testScreenContextStateFingerprintDetectsStuckVsChangedScreen() {
        let baseEl = UIElementNode(id: 1, role: "ComboBox", label: "Search", value: "", x: 300, y: 120, width: 400, height: 34)
        let ctx1 = ScreenContext(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            windowTitle: "YouTube",
            browserURL: "https://www.youtube.com/",
            screenSize: CGSize(width: 1440, height: 900),
            isPrivacyMasked: false,
            elements: [baseEl]
        )
        let ctxSame = ScreenContext(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            windowTitle: "YouTube",
            browserURL: "https://www.youtube.com/",
            screenSize: CGSize(width: 1440, height: 900),
            isPrivacyMasked: false,
            elements: [baseEl]
        )
        let ctxTyped = ScreenContext(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            windowTitle: "YouTube",
            browserURL: "https://www.youtube.com/",
            screenSize: CGSize(width: 1440, height: 900),
            isPrivacyMasked: false,
            elements: [UIElementNode(id: 1, role: "ComboBox", label: "Search", value: "Yusuf İpek", x: 300, y: 120, width: 400, height: 34)]
        )
        let ctxNavigated = ScreenContext(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            windowTitle: "Yusuf İpek - YouTube",
            browserURL: "https://www.youtube.com/results?search_query=Yusuf+Ipek",
            screenSize: CGSize(width: 1440, height: 900),
            isPrivacyMasked: false,
            elements: [baseEl]
        )

        XCTAssertEqual(ctx1.stateFingerprint, ctxSame.stateFingerprint)
        XCTAssertNotEqual(ctx1.stateFingerprint, ctxTyped.stateFingerprint)
        XCTAssertNotEqual(ctx1.stateFingerprint, ctxNavigated.stateFingerprint)
    }

    func testHoverPointParsingAndSliderTimeRangeParsing() {
        let json = """
        {
          "thought": "Hover over the video player first to reveal the progress bar",
          "spokenReply": "Video kontrollerini açıyorum.",
          "actions": [
            {"type": "hoverPoint", "x": 380, "y": 420}
          ]
        }
        """
        let parsed = OpenAICompatibleOmniEngine.parseTurnResult(from: json)
        XCTAssertEqual(parsed.actions, [.hoverPoint(x: 380, y: 420)])
        XCTAssertEqual(parsed.actions[0].riskLevel, .low)

        let colon = AccessibilityTreeReader.parseSliderTimeRange(from: "2:15 of 18:40")
        XCTAssertEqual(colon.currentSeconds, 135)
        XCTAssertEqual(colon.maxSeconds, 1120)

        let words = AccessibilityTreeReader.parseSliderTimeRange(from: "2 Minutes 15 Seconds of 18 Minutes 40 Seconds")
        XCTAssertEqual(words.currentSeconds, 135)
        XCTAssertEqual(words.maxSeconds, 1120)

        let hours = AccessibilityTreeReader.parseSliderTimeRange(from: "1:02:10 / 1:30:00")
        XCTAssertEqual(hours.currentSeconds, 3730)
        XCTAssertEqual(hours.maxSeconds, 5400)
    }

    @MainActor
    func testCursorApprovalPanelPositioningAndEdgeFlip() {
        let screenCG = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let screenAppKit = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let cardSize = CGSize(width: 284, height: 126)

        // 1. Center cursor -> card sits to the right and slightly below cursor
        let centerFrame = OverlayWindowController.approvalPanelFrame(
            near: CGPoint(x: 500, y: 400),
            cardSize: cardSize,
            screenCGFrame: screenCG,
            screenAppKitFrame: screenAppKit
        )
        XCTAssertEqual(centerFrame.minX, 524)
        XCTAssertEqual(centerFrame.maxY, 956 - 444)

        // 2. Near right & bottom edges -> card flips left and upward while staying fully inside screen bounds
        let edgeFrame = OverlayWindowController.approvalPanelFrame(
            near: CGPoint(x: 1410, y: 900),
            cardSize: cardSize,
            screenCGFrame: screenCG,
            screenAppKitFrame: screenAppKit
        )
        XCTAssertLessThan(edgeFrame.maxX, 1410)
        XCTAssertGreaterThan(edgeFrame.minY, 56)
        XCTAssertTrue(screenAppKit.contains(edgeFrame))
    }

    func testExecutionPermissionModeApprovalPolicy() {
        // Request Review: asks on medium & high, never on low
        XCTAssertFalse(ExecutionPermissionMode.requestReview.requiresApproval(for: .low))
        XCTAssertTrue(ExecutionPermissionMode.requestReview.requiresApproval(for: .medium))
        XCTAssertTrue(ExecutionPermissionMode.requestReview.requiresApproval(for: .high))

        // Auto: runs low & medium automatically, asks only on high
        XCTAssertFalse(ExecutionPermissionMode.auto.requiresApproval(for: .low))
        XCTAssertFalse(ExecutionPermissionMode.auto.requiresApproval(for: .medium))
        XCTAssertTrue(ExecutionPermissionMode.auto.requiresApproval(for: .high))

        // Turbo: runs all commands without restrictions
        XCTAssertFalse(ExecutionPermissionMode.turbo.requiresApproval(for: .low))
        XCTAssertFalse(ExecutionPermissionMode.turbo.requiresApproval(for: .medium))
        XCTAssertFalse(ExecutionPermissionMode.turbo.requiresApproval(for: .high))
    }

    @MainActor
    func testFloatingMascotChoosesOpenSpaceAwayFromCursorAndDodges() {
        let visible = CGRect(x: 0, y: 50, width: 1440, height: 810)
        let size = CGSize(width: 280, height: 158)

        // 1. Cursor in center-left -> mascot picks default cozy bottom-right corner
        let initial = OverlayWindowController.bestOpenMascotFrame(
            visibleFrame: visible,
            panelSize: size,
            avoidAppKitPoints: [CGPoint(x: 320, y: 500)]
        )
        XCTAssertTrue(initial.isOnRightEdge)
        XCTAssertTrue(visible.contains(initial.frame))
        XCTAssertLessThan(initial.frame.minY, 120)

        // 2. Cursor moves right onto bottom-right corner -> mascot smoothly dodges away to open opposite edge!
        let dodged = OverlayWindowController.bestOpenMascotFrame(
            visibleFrame: visible,
            panelSize: size,
            avoidAppKitPoints: [CGPoint(x: initial.frame.midX, y: initial.frame.midY)],
            currentOrigin: initial.frame.origin
        )
        XCTAssertFalse(dodged.isOnRightEdge)
        XCTAssertTrue(visible.contains(dodged.frame))
        XCTAssertGreaterThan(hypot(dodged.frame.midX - initial.frame.midX, dodged.frame.midY - initial.frame.midY), 400)

        // 3. Cursor stays far away -> hysteresis keeps mascot calm in its current spot
        let steady = OverlayWindowController.bestOpenMascotFrame(
            visibleFrame: visible,
            panelSize: size,
            avoidAppKitPoints: [CGPoint(x: 1100, y: 700)],
            currentOrigin: dodged.frame.origin
        )
        XCTAssertEqual(steady.frame.origin, dodged.frame.origin)
    }

    func testWakeWordMatcherGatesSystemSTTBeforeSelectedModel() {
        // Non-wake background chatter -> never activates selected heavy STT model
        XCTAssertEqual(WakeWordMatcher.evaluate("Bugün hava çok güzelmiş"), .noWakeWord)
        XCTAssertEqual(WakeWordMatcher.evaluate("   "), .noWakeWord)

        // Bare wake word -> arms active command window for selected STT model
        XCTAssertEqual(WakeWordMatcher.evaluate("Hercai"), .wakeWordOnly)
        XCTAssertEqual(WakeWordMatcher.evaluate("Hey Hercai!"), .wakeWordOnly)
        XCTAssertEqual(WakeWordMatcher.evaluate("herçay"), .wakeWordOnly)

        // Wake word + command in one breath -> passes to selected STT and strips wake prefix
        XCTAssertEqual(WakeWordMatcher.evaluate("Hercai Safari'yi aç"), .command("Safari'yi aç"))
        XCTAssertEqual(WakeWordMatcher.evaluate("Hey Hercai, YouTube'u aç"), .command("YouTube'u aç"))
        XCTAssertEqual(WakeWordMatcher.stripLeadingWakeWord("Hercai notları aç"), "notları aç")
        XCTAssertEqual(WakeWordMatcher.stripLeadingWakeWord("Notları aç"), "Notları aç")
    }

    func testCustomizableShortcutsDisplayMatchingAndPersistence() throws {
        let defaults = HercaiShortcutSettings.defaults
        XCTAssertEqual(defaults.askHercai.displayString, "⌃ Space")
        XCTAssertEqual(defaults.toggleListening.displayString, "⌃ ⇧ Space")
        XCTAssertEqual(defaults.openSettings.displayString, "⌘ ,")
        XCTAssertEqual(defaults.emergencyStop.displayString, "ESC")
        XCTAssertEqual(defaults.pushToTalkModifier, .option)

        XCTAssertTrue(defaults.toggleListening.matches(keyCode: 49, control: true, option: false, shift: true, command: false))
        XCTAssertFalse(defaults.toggleListening.matches(keyCode: 49, control: true, option: false, shift: false, command: false))

        var custom = defaults
        custom.toggleListening = KeyCombo(keyCode: 46, modifiers: KeyCombo.optionMask | KeyCombo.cmdMask) // ⌥ ⌘ M
        custom.pushToTalkModifier = .rightCommand
        XCTAssertEqual(custom.toggleListening.displayString, "⌥ ⌘ M")

        let data = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(HercaiShortcutSettings.self, from: data)
        XCTAssertEqual(decoded, custom)
    }

    @MainActor
    func testExcalidrawSurfaceDetectionAndPlaygroundSVGConversion() throws {
        let playgroundSVG = """
        <svg viewBox="0 0 800 450" xmlns="http://www.w3.org/2000/svg">
          <rect x="0" y="0" width="800" height="300" fill="#bae6fd"/>
          <rect x="0" y="300" width="800" height="150" fill="#4ade80"/>
          <circle cx="400" cy="80" r="36" fill="#facc15"/>
          <rect x="340" y="185" width="70" height="115" fill="#ef4444"/>
          <path d="M 410 195 Q 455 245 500 300" fill="none" stroke="#f59e0b" stroke-width="10"/>
          <polygon points="620,300 645,255 670,300" fill="#2563eb"/>
        </svg>
        """

        let converted = try XCTUnwrap(SVGToExcalidrawConverter.convert(
            svg: playgroundSVG,
            targetWidth: 720,
            targetHeight: 405
        ))
        XCTAssertEqual(converted.elementCount, 6)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(converted.clipboardJSON.utf8)) as? [String: Any])
        XCTAssertEqual(obj["type"] as? String, "excalidraw/clipboard")

        // Excalidraw detection still triggers from prompt cue even if browser URL reading is unavailable
        let noURLContext = ScreenContext(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            windowTitle: "Untitled",
            browserURL: nil,
            screenSize: CGSize(width: 1440, height: 900),
            isPrivacyMasked: false,
            elements: []
        )
        XCTAssertTrue(ActionExecutor.isExcalidrawSurface(noURLContext, userPrompt: "excalidra açık önünde çocuk parkı çiz"))
        XCTAssertFalse(ActionExecutor.isExcalidrawSurface(noURLContext, userPrompt: "Figma'da logo çiz"))
    }

    @MainActor
    func testDynamicIslandStaysCollapsedUntilWakeWordEngaged() {
        let state = OverlayState()
        state.presentationMode = .dynamicIsland
        state.isNotchPresented = true
        state.isVoiceListening = true
        state.requireWakeWord = true
        state.isWakeWordEngaged = false

        // Passive wake-word standby: stays sleekly tucked inside the notch
        XCTAssertFalse(state.isNotchExpanded)

        // User says "Hercai" -> island drops down with listening waveform!
        state.isWakeWordEngaged = true
        XCTAssertTrue(state.isNotchExpanded)

        // Standby resumes after command or timeout -> retracts cleanly back up
        state.isWakeWordEngaged = false
        XCTAssertFalse(state.isNotchExpanded)

        // When wake-word gate is OFF, listening expands the island immediately
        state.requireWakeWord = false
        XCTAssertTrue(state.isNotchExpanded)
    }

    @MainActor
    func testScrollDeltaNormalizationAndScrollStateContextInjection() {
        // Measured scroll deltas prevent overshooting past YouTube videos while still clearing ad banners
        XCTAssertEqual(ActionExecutor.normalizedScrollLines(rawDelta: -3), -4)
        XCTAssertEqual(ActionExecutor.normalizedScrollLines(rawDelta: -5), -6)
        XCTAssertEqual(ActionExecutor.normalizedScrollLines(rawDelta: 4), 6)
        XCTAssertEqual(ActionExecutor.normalizedScrollLines(rawDelta: -10), -10)
        XCTAssertEqual(ActionExecutor.normalizedScrollLines(rawDelta: -50), -12)
        XCTAssertEqual(ActionExecutor.normalizedScrollLines(rawDelta: 0), 0)

        // Top-clipped video card stuck behind YouTube sticky header requests an upward scroll BEFORE clicking
        let webArea = CGRect(x: 0, y: 100, width: 1200, height: 740)
        let clippedTopVideo = CGRect(x: 240, y: 112, width: 420, height: 210)
        let topSafety = ActionExecutor.safeClickablePoint(
            for: clippedTopVideo,
            webAreaFrame: webArea,
            windowFrame: nil,
            isBrowser: true
        )
        XCTAssertGreaterThan(topSafety.neededScrollPixels, 100)

        // Sticky top search bar itself is NOT scrolled away
        let stickySearchBar = CGRect(x: 340, y: 112, width: 460, height: 40)
        let searchSafety = ActionExecutor.safeClickablePoint(
            for: stickySearchBar,
            webAreaFrame: webArea,
            windowFrame: nil,
            isBrowser: true
        )
        XCTAssertEqual(searchSafety.neededScrollPixels, 0)

        let ctx = ScreenContext(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            windowTitle: "Orkun Işıtmak - YouTube",
            browserURL: "https://www.youtube.com/results?search_query=Orkun+Isitmak",
            screenSize: CGSize(width: 1440, height: 900),
            isPrivacyMasked: false,
            elements: [],
            perceptionSources: ["AX", "DOM"],
            scrollHint: "viewing 0..860px of 4800px (MORE CONTENT BELOW -> scroll(deltaX:0, deltaY:-6))"
        )
        let prompt = ctx.compactPromptDescription()
        XCTAssertTrue(prompt.contains("Scroll State:"))
        XCTAssertTrue(prompt.contains("MORE CONTENT BELOW"))
    }

    func testBrowserDOMViewportToScreenMappingHandlesZoomAndSecondaryDisplay() {
        // Simulated Chrome window on secondary monitor (x starts at 1470) with 125% browser zoom:
        // AXWebArea is 1250x750 physical points while CSS innerWidth/innerHeight is 1000x600 (scale = 1.25x)
        let webArea = CGRect(x: 1520, y: 118, width: 1250, height: 750)
        let mapped = BrowserDOMReader.mapViewportRectToScreen(
            rx: 200,
            ry: 160,
            rw: 320,
            rh: 180,
            viewportSize: CGSize(width: 1000, height: 600),
            webAreaFrame: webArea
        )
        XCTAssertEqual(mapped.origin.x, 1520 + 250)
        XCTAssertEqual(mapped.origin.y, 118 + 200)
        XCTAssertEqual(mapped.width, 400)
        XCTAssertEqual(mapped.height, 225)
    }

    func testSpeechVisemeAnalyzerMapsTurkishVowelsBilabialsAndAudioMeters() {
        // Bilabial closure ("m") -> near-zero openness; open vowel ("a") -> wide open; rounded ("o") -> high roundness
        let mama = SpeechVisemeAnalyzer.visemes(forWord: "mama")
        XCTAssertGreaterThanOrEqual(mama.count, 4)
        XCTAssertLessThan(mama[0].openness, 0.1)
        XCTAssertGreaterThan(mama[1].openness, 0.85)

        let ork = SpeechVisemeAnalyzer.visemes(forWord: "Orkun")
        XCTAssertTrue(ork.contains(where: { $0.roundness > 0.85 }))

        let iyi = SpeechVisemeAnalyzer.visemes(forWord: "iyi")
        XCTAssertTrue(iyi.allSatisfy { $0.width > 0.85 })

        // Audio metering: silence closes mouth cleanly, active voice opens mouth proportionally
        let silent = SpeechVisemeAnalyzer.fromAudioMeter(
            averagePowerDB: -58,
            peakPowerDB: -54,
            previous: .silent,
            sampleTime: 0.2
        )
        XCTAssertEqual(silent.openness, 0)
        XCTAssertEqual(silent.energy, 0)

        var live = SpeechLipSyncState(openness: 0, width: 0.5, roundness: 0, energy: 0, isSpeaking: true)
        for step in 0..<6 {
            live = SpeechVisemeAnalyzer.fromAudioMeter(
                averagePowerDB: -12,
                peakPowerDB: -6,
                previous: live,
                sampleTime: Double(step) * 0.016
            )
        }
        XCTAssertTrue(live.isSpeaking)
        XCTAssertGreaterThan(live.openness, 0.65)
        XCTAssertGreaterThan(live.energy, 0.65)
    }

    func testResilientJSONParsingStripsThinkBlocksCoercesStringIDsAndPreservesEmptyActions() {
        // 1. Qwen/DeepSeek <think> block with curly braces must NOT break JSON extraction, and string id "#24" parses cleanly
        let rawWithThink = """
        <think>Let me check {"id": 99} first. Better click element 24.</think>
        {"thought":"Video found","spokenReply":"Açıyorum!","actions":[{"type":"clickElement","id":"#24","label":"Orkun Işıtmak"}]}
        """
        let parsed = OpenAICompatibleOmniEngine.parseTurnResult(from: rawWithThink)
        XCTAssertEqual(parsed.actions, [.clickElement(id: 24, label: "Orkun Işıtmak")])

        // 2. Empty actions array must NOT silently fabricate `.done` so multi-step recovery loop can nudge the model
        let emptyJSON = #"{"thought":"thinking","spokenReply":"","actions":[]}"#
        let emptyParsed = OpenAICompatibleOmniEngine.parseTurnResult(from: emptyJSON)
        XCTAssertTrue(emptyParsed.actions.isEmpty)
    }

    func testMultilingualLocalizationAndSpeechLocaleSelection() {
        // Key Settings, Onboarding & Overlay strings must translate out of Turkish for non-Turkish locales
        let sampleKeys = [
            "Ayarlar",
            "Genel & Görünüm",
            "İzinler & Gizlilik",
            "Ses & Konuşma",
            "Yapay Zekâ",
            "Otomasyon",
            "Maskot Aktif",
            "Sıcak Oturum Aktif",
            "Kontrol sizde",
            "Canlı Dinliyor",
            "Farklı yöntem deneniyor...",
            "“YouTube’u aç”"
        ]
        for key in sampleKeys {
            let en = HercaiL10n.t(key, lang: "en-US")
            XCTAssertNotEqual(en, key, "English translation missing for key: \(key)")
        }

        // German & French native translations work cleanly
        XCTAssertEqual(HercaiL10n.t("Ayarlar", lang: "de-DE"), "Einstellungen")
        XCTAssertEqual(HercaiL10n.t("Ayarlar", lang: "fr-FR"), "Réglages")
        XCTAssertEqual(HercaiL10n.t("Ayarlar", lang: "es-ES"), "Ajustes")

        // Speech locale & TTS preview respect selected language
        XCTAssertEqual(HercaiL10n.resolvedSpeechLocale(for: "en-US"), "en-US")
        XCTAssertEqual(HercaiL10n.resolvedSpeechLocale(for: "de-DE"), "de-DE")
        XCTAssertTrue(HercaiL10n.ttsPreviewSentence(for: "en-US").contains("Hello"))
        XCTAssertTrue(HercaiL10n.ttsPreviewSentence(for: "de-DE").contains("Hallo"))

        // AI Cursor labels & AgentAction summaries switch cleanly with selected language
        XCTAssertEqual(HercaiL10n.t("Düşünüyor...", lang: "en-US"), "Thinking...")
        XCTAssertEqual(HercaiL10n.t("Tıklıyor", lang: "en-US"), "Clicking")
        XCTAssertEqual(HercaiL10n.t("Aşağı kaydırılıyor...", lang: "en-US"), "Scrolling down...")
        XCTAssertEqual(HercaiL10n.t("Tıklıyor", lang: "de-DE"), "Klickt")
        XCTAssertEqual(AgentAction.scroll(deltaX: 0, deltaY: -6).localizedSummary(language: "en-US"), "Scroll down")
        XCTAssertEqual(AgentAction.scroll(deltaX: 0, deltaY: -6).localizedSummary(language: "tr-TR"), "Aşağı kaydır")
        XCTAssertEqual(AgentAction.openApp(name: "Safari").localizedSummary(language: "en-US"), "Open app: Safari")
        XCTAssertEqual(AgentAction.openApp(name: "Safari").localizedSummary(language: "de-DE"), "App öffnen: Safari")
    }

    @MainActor
    func testMascotRendersAllMoodsAndLipSyncVisemesCrisply() throws {
        let preview = VStack(spacing: 24) {
            Text("HERCAI MASCOT — MOODS & 1:1 LIP-SYNC PREVIEW")
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))

            HStack(spacing: 20) {
                mascotTile("IDLE", HercaiMascotView(mood: .idle, size: 124, showShadow: true, fixedTime: 1.0))
                mascotTile("LISTENING", HercaiMascotView(mood: .listening, size: 124, showShadow: true, audioLevel: 0.72, fixedTime: 0.35))
                mascotTile("THINKING", HercaiMascotView(mood: .thinking, size: 124, showShadow: true, fixedTime: 1.2))
                mascotTile("ACTING", HercaiMascotView(mood: .acting, size: 124, showShadow: true, gazeVector: CGPoint(x: 0.85, y: -0.25), fixedTime: 1.0))
                mascotTile("HAPPY", HercaiMascotView(mood: .happy, size: 124, showShadow: true, fixedTime: 1.0))
                mascotTile("SLEEPY", HercaiMascotView(mood: .sleepy, size: 124, showShadow: true, fixedTime: 1.0))
            }

            HStack(spacing: 20) {
                mascotTile("LIP: M / PAUSE", HercaiMascotView(mood: .talking, size: 124, showShadow: true, speechLipSync: SpeechLipSyncState(openness: 0.02, width: 0.52, roundness: 0.05, energy: 0.05, isSpeaking: true), fixedTime: 1.0))
                mascotTile("LIP: İ / E", HercaiMascotView(mood: .talking, size: 124, showShadow: true, speechLipSync: SpeechLipSyncState(openness: 0.56, width: 0.92, roundness: 0.10, energy: 0.68, isSpeaking: true), fixedTime: 1.0))
                mascotTile("LIP: A (WIDE)", HercaiMascotView(mood: .talking, size: 124, showShadow: true, speechLipSync: SpeechLipSyncState(openness: 0.94, width: 0.64, roundness: 0.24, energy: 0.95, isSpeaking: true), fixedTime: 1.0))
                mascotTile("LIP: O (ROUND)", HercaiMascotView(mood: .talking, size: 124, showShadow: true, speechLipSync: SpeechLipSyncState(openness: 0.76, width: 0.24, roundness: 0.92, energy: 0.82, isSpeaking: true), fixedTime: 1.0))
                mascotTile("LIP: U (TIGHT)", HercaiMascotView(mood: .talking, size: 124, showShadow: true, speechLipSync: SpeechLipSyncState(openness: 0.46, width: 0.18, roundness: 0.96, energy: 0.56, isSpeaking: true), fixedTime: 1.0))
                VStack(spacing: 8) {
                    HStack(spacing: 10) {
                        HercaiMascotView(mood: .idle, size: 82, showShadow: true, fixedTime: 1.0)
                        HercaiMascotView(mood: .talking, size: 56, showShadow: true, speechLipSync: SpeechLipSyncState(openness: 0.84, width: 0.62, roundness: 0.28, energy: 0.85, isSpeaking: true), fixedTime: 1.0)
                    }
                    .padding(10)
                    .frame(width: 166, height: 128)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color(white: 0.92)))
                    Text("LIGHT BG (82pt / 56pt)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.68))
                }
            }
        }
        .padding(28)
        .background(Color(red: 0.065, green: 0.070, blue: 0.090))

        let renderer = ImageRenderer(content: preview)
        renderer.scale = 2.0
        let image = try XCTUnwrap(renderer.nsImage)
        XCTAssertGreaterThan(image.size.width, 400)
        XCTAssertGreaterThan(image.size.height, 200)

        if let outPath = ProcessInfo.processInfo.environment["HERCAI_MASCOT_PREVIEW_PATH"],
           !outPath.isEmpty,
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: outPath))
        }
    }

    @MainActor
    private func mascotTile<V: View>(_ label: String, _ content: V) -> some View {
        VStack(spacing: 8) {
            content
                .frame(width: 128, height: 128)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.045)))
            Text(label)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.68))
        }
    }
}
