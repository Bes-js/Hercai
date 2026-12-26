import Foundation
import Observation
import HercaiCore

public enum ProviderID: String, Codable, CaseIterable, Identifiable, Sendable {
    case codexCLI
    case claudeCLI
    case antigravityCLI
    case openRouter
    case groq
    case cerebras
    case nvidiaNIM
    case gemini
    case anthropic
    case openAI
    case ollama
    case localLlama

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .codexCLI: return "ChatGPT / Codex CLI"
        case .claudeCLI: return "Claude Aboneliği (CLI)"
        case .antigravityCLI: return "Antigravity CLI (agy)"
        case .openRouter: return "OpenRouter"
        case .groq: return "Groq"
        case .cerebras: return "Cerebras"
        case .nvidiaNIM: return "NVIDIA NIM"
        case .gemini: return "Google Gemini API"
        case .anthropic: return "Anthropic Claude"
        case .openAI: return "OpenAI API"
        case .ollama: return "Ollama"
        case .localLlama: return "Yerel (llama-server)"
        }
    }

    public var shortName: String {
        switch self {
        case .codexCLI: return "Codex"
        case .claudeCLI: return "Claude CLI"
        case .antigravityCLI: return "Antigravity"
        case .openRouter: return "OpenRouter"
        case .groq: return "Groq"
        case .cerebras: return "Cerebras"
        case .nvidiaNIM: return "NVIDIA NIM"
        case .gemini: return "Gemini API"
        case .anthropic: return "Claude API"
        case .openAI: return "OpenAI"
        case .ollama: return "Ollama"
        case .localLlama: return "Yerel"
        }
    }

    public var categoryLabel: String {
        switch self {
        case .codexCLI, .claudeCLI, .antigravityCLI: return "ABONELİK (CLI)"
        case .openRouter, .groq, .cerebras, .nvidiaNIM, .gemini, .anthropic, .openAI: return "BULUT API"
        case .ollama, .localLlama: return "YEREL"
        }
    }

    public var symbolName: String {
        switch self {
        case .codexCLI: return "terminal.fill"
        case .claudeCLI: return "sparkles"
        case .antigravityCLI: return "sparkle"
        case .openRouter: return "arrow.triangle.branch"
        case .groq: return "hare.fill"
        case .cerebras: return "flame.fill"
        case .nvidiaNIM: return "circle.hexagongrid.fill"
        case .gemini: return "wand.and.stars"
        case .anthropic: return "cpu.fill"
        case .openAI: return "bolt.fill"
        case .ollama: return "desktopcomputer"
        case .localLlama: return "memorychip"
        }
    }

    public var requiresAPIKey: Bool {
        switch self {
        case .openRouter, .groq, .cerebras, .nvidiaNIM, .gemini, .anthropic, .openAI: return true
        case .codexCLI, .claudeCLI, .antigravityCLI, .ollama, .localLlama: return false
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .codexCLI, .claudeCLI, .antigravityCLI: return ""
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .groq: return "https://api.groq.com/openai/v1"
        case .cerebras: return "https://api.cerebras.ai/v1"
        case .nvidiaNIM: return "https://integrate.api.nvidia.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .openAI: return "https://api.openai.com/v1"
        case .ollama: return "http://127.0.0.1:11434/v1"
        case .localLlama: return "http://127.0.0.1:8080/v1"
        }
    }

    public var presetModels: [String] {
        switch self {
        case .codexCLI:
            return ["gpt-6.3-astra", "gpt-6.1-terra", "gpt-6.2-sol"]
        case .claudeCLI:
            return ["sonnet", "haiku", "opus"]
        case .antigravityCLI:
            return [
                "gemini-4-hydrogen-low",
                "gemini-4-carbon-low",
                "gemini-4-neon-low",
                "gemini-4-neon-medium",
                "claude-sonnet-5-5-low",
                "Varsayılan"
            ]
        case .openRouter:
            return [
                "google/gemini-2.5-flash",
                "anthropic/claude-sonnet-4.5",
                "openai/gpt-4o-mini",
                "openai/gpt-4o",
                "qwen/qwen2.5-vl-72b-instruct"
            ]
        case .groq:
            return [
                "llama-3.3-70b-versatile",
                "qwen/qwen3-32b",
                "meta-llama/llama-4-scout-17b-16e-instruct",
                "openai/gpt-oss-120b",
                "llama-3.1-8b-instant"
            ]
        case .cerebras:
            return [
                "qwen-3-32b",
                "llama-3.3-70b",
                "gpt-oss-120b",
                "llama3.1-8b"
            ]
        case .nvidiaNIM:
            return [
                "meta/llama-3.2-11b-vision-instruct",
                "google/gemma-3-27b-it",
                "meta/llama-3.2-90b-vision-instruct",
                "meta/llama-3.3-70b-instruct",
                "nvidia/nemotron-3.5-super-vl-120b-a12b-nvfp4",
                "microsoft/phi-4-multimodal-instruct",
                "zai-org/glm-5.3-flash",
                "qwen/qwen4-35b-a3b"
            ]
        case .gemini:
            return ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-2.0-flash"]
        case .anthropic:
            return ["claude-sonnet-4-5", "claude-haiku-4-5", "claude-opus-4-5"]
        case .openAI:
            return ["gpt-4o-mini", "gpt-4o", "gpt-5-mini", "gpt-5"]
        case .ollama:
            return ["qwen2.5vl:7b", "llama3.2-vision", "minicpm-v"]
        case .localLlama:
            return ["LFM3-Omni-2B"]
        }
    }
}

public struct ProviderSettings: Codable, Equatable, Sendable {
    public var apiKey: String
    public var baseURL: String
    public var modelID: String
    public var reasoningEffort: String
    public var maxInputTokens: Int
    public var maxOutputTokens: Int

    public static let defaultMaxInputTokens = 128_000
    public static let defaultMaxOutputTokens = 16_384

    public init(
        apiKey: String = "",
        baseURL: String,
        modelID: String,
        reasoningEffort: String = "low",
        maxInputTokens: Int = ProviderSettings.defaultMaxInputTokens,
        maxOutputTokens: Int = ProviderSettings.defaultMaxOutputTokens
    ) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.modelID = modelID
        self.reasoningEffort = reasoningEffort
        self.maxInputTokens = maxInputTokens
        self.maxOutputTokens = maxOutputTokens
    }

    enum CodingKeys: String, CodingKey {
        case apiKey, baseURL, modelID, reasoningEffort, maxInputTokens, maxOutputTokens
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        self.baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        self.modelID = try c.decodeIfPresent(String.self, forKey: .modelID) ?? ""
        self.reasoningEffort = try c.decodeIfPresent(String.self, forKey: .reasoningEffort) ?? "low"
        self.maxInputTokens = try c.decodeIfPresent(Int.self, forKey: .maxInputTokens) ?? Self.defaultMaxInputTokens
        self.maxOutputTokens = try c.decodeIfPresent(Int.self, forKey: .maxOutputTokens) ?? Self.defaultMaxOutputTokens
    }
}

/// Manages completely independent settings, API keys, endpoints, and models for every AI provider.
@MainActor
@Observable
public final class ProviderManager {
    public var activeProviderID: ProviderID {
        didSet { save() }
    }
    public var configs: [ProviderID: ProviderSettings] {
        didSet { save() }
    }
    public private(set) var testResults: [ProviderID: String] = [:]
    public private(set) var testingProvider: ProviderID?
    public private(set) var fetchedModels: [ProviderID: [String]] = [:]
    public private(set) var fetchingModelsFor: ProviderID?
    public var useWarmSubscriptionSessions: Bool = true

    private let storageURL: URL

    public init(storageURL: URL? = nil) {
        let baseSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Hercai", isDirectory: true)
        self.storageURL = storageURL ?? baseSupport.appendingPathComponent("providers.json")

        let defaultProvider: ProviderID = HercaiPromptBuilder.findCLI(named: "codex") != nil
            ? .codexCLI
            : .localLlama

        var defaults: [ProviderID: ProviderSettings] = [:]
        for p in ProviderID.allCases {
            defaults[p] = ProviderSettings(
                apiKey: "",
                baseURL: p.defaultBaseURL,
                modelID: p.presetModels.first ?? "",
                reasoningEffort: "low"
            )
        }

        self.activeProviderID = defaultProvider
        self.configs = defaults
        load()
    }

    public func settings(for provider: ProviderID) -> ProviderSettings {
        configs[provider] ?? ProviderSettings(
            apiKey: "",
            baseURL: provider.defaultBaseURL,
            modelID: provider.presetModels.first ?? ""
        )
    }

    public func update(_ provider: ProviderID, _ transform: (inout ProviderSettings) -> Void) {
        var current = settings(for: provider)
        transform(&current)
        configs[provider] = current
    }

    public func isConfigured(_ provider: ProviderID) -> Bool {
        let cfg = settings(for: provider)
        switch provider {
        case .codexCLI:
            return HercaiPromptBuilder.findCLI(named: "codex") != nil
        case .claudeCLI:
            return HercaiPromptBuilder.findCLI(named: "claude") != nil
        case .antigravityCLI:
            return HercaiPromptBuilder.findCLI(named: "agy") != nil
        case .openRouter, .groq, .cerebras, .nvidiaNIM, .gemini, .anthropic, .openAI:
            return !cfg.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .ollama, .localLlama:
            return !cfg.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    public func makeEngine(
        for provider: ProviderID? = nil,
        reasoningEffortOverride: String? = nil
    ) -> any OmniEngineProtocol {
        let target = provider ?? activeProviderID
        let cfg = settings(for: target)
        let model = cfg.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveModel = model.isEmpty ? (target.presetModels.first ?? target.displayName) : model
        let effectiveEffort = reasoningEffortOverride ?? cfg.reasoningEffort
        let key = cfg.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = URL(string: cfg.baseURL.trimmingCharacters(in: .whitespacesAndNewlines))
            ?? URL(string: target.defaultBaseURL)
            ?? URL(string: "http://127.0.0.1:8080/v1")!

        let resolvedMaxIn = max(1024, cfg.maxInputTokens)
        let resolvedMaxOut = max(256, cfg.maxOutputTokens)

        switch target {
        case .codexCLI:
            return CodexCLIOmniEngine(
                engineName: "Codex (\(effectiveModel))",
                modelOverride: effectiveModel,
                reasoningEffort: effectiveEffort,
                useWarmSession: useWarmSubscriptionSessions,
                maxInputTokens: resolvedMaxIn
            )
        case .claudeCLI:
            return ClaudeCLIOmniEngine(
                engineName: "Claude CLI (\(effectiveModel))",
                modelAlias: effectiveModel,
                useWarmSession: useWarmSubscriptionSessions,
                maxInputTokens: resolvedMaxIn
            )
        case .antigravityCLI:
            return AntigravityCLIOmniEngine(
                engineName: "Antigravity CLI (\(effectiveModel))",
                modelOverride: effectiveModel,
                effort: effectiveEffort,
                useWarmSession: useWarmSubscriptionSessions,
                maxInputTokens: resolvedMaxIn
            )
        case .anthropic:
            return AnthropicAPIOmniEngine(
                engineName: "Claude API (\(effectiveModel))",
                baseURL: url,
                modelName: effectiveModel,
                apiKey: key,
                maxInputTokens: resolvedMaxIn,
                maxOutputTokens: resolvedMaxOut
            )
        case .openRouter:
            return OpenAICompatibleOmniEngine(
                engineName: "OpenRouter (\(effectiveModel))",
                baseURL: url,
                modelName: effectiveModel,
                apiKey: key.isEmpty ? nil : key,
                extraHeaders: [
                    "HTTP-Referer": "https://github.com/Bes-js/Hercai",
                    "X-Title": "Hercai Desktop"
                ],
                reasoningEffort: effectiveEffort,
                maxInputTokens: resolvedMaxIn,
                maxOutputTokens: resolvedMaxOut
            )
        case .groq, .cerebras, .nvidiaNIM, .gemini, .openAI, .ollama, .localLlama:
            return OpenAICompatibleOmniEngine(
                engineName: "\(target.shortName) (\(effectiveModel))",
                baseURL: url,
                modelName: effectiveModel,
                apiKey: key.isEmpty ? nil : key,
                reasoningEffort: effectiveEffort,
                maxInputTokens: resolvedMaxIn,
                maxOutputTokens: resolvedMaxOut
            )
        }
    }

    public func fetchAvailableModels(for provider: ProviderID) async {
        guard provider != .codexCLI && provider != .claudeCLI && provider != .antigravityCLI else { return }
        let cfg = settings(for: provider)
        guard let base = URL(string: cfg.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        let url = base.appendingPathComponent("models")

        fetchingModelsFor = provider
        defer { fetchingModelsFor = nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let key = cfg.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            if provider == .anthropic {
                request.setValue(key, forHTTPHeaderField: "x-api-key")
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            } else {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
        }

        do {
            let (data, resp) = try await URLSession.shared.data(for: request)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = json["data"] as? [[String: Any]] else {
                testResults[provider] = "Model listesi alınamadı."
                return
            }
            let ids = list.compactMap { $0["id"] as? String }.sorted()
            if !ids.isEmpty {
                fetchedModels[provider] = ids
                testResults[provider] = "\(ids.count) aktif model yüklendi."
            }
        } catch {
            testResults[provider] = "Model listesi hatası: \(error.localizedDescription)"
        }
    }

    public func testConnection(for provider: ProviderID) async {
        testingProvider = provider
        testResults[provider] = "Test ediliyor..."
        defer { testingProvider = nil }

        let started = Date()
        do {
            let engine = makeEngine(for: provider)
            let dummy = ScreenContext(
                appName: "Hercai",
                bundleIdentifier: "com.Bes-js.Hercai",
                windowTitle: "Test",
                screenSize: CGSize(width: 1440, height: 900),
                isPrivacyMasked: true,
                elements: []
            )
            _ = try await engine.planNextStep(
                userPrompt: "Sadece merhaba de, aksiyon alma.",
                screenContext: dummy,
                history: []
            )
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            testResults[provider] = "Bağlandı (\(ms) ms)"
        } catch {
            testResults[provider] = "Hata: \(error.localizedDescription)"
        }
    }

    private struct StoredPayload: Codable {
        let activeProviderID: ProviderID
        let configs: [String: ProviderSettings]
    }

    private func save() {
        var map: [String: ProviderSettings] = [:]
        for (k, v) in configs { map[k.rawValue] = v }
        let payload = StoredPayload(activeProviderID: activeProviderID, configs: map)
        if let data = try? JSONEncoder().encode(payload) {
            try? FileManager.default.createDirectory(
                at: storageURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: storageURL, options: .atomic)
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let payload = try? JSONDecoder().decode(StoredPayload.self, from: data) else {
            return
        }
        self.activeProviderID = payload.activeProviderID
        for (raw, cfg) in payload.configs {
            if let pid = ProviderID(rawValue: raw) {
                self.configs[pid] = cfg
            }
        }
    }
}
