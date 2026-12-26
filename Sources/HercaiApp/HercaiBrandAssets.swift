import AppKit
import SwiftUI
import HercaiModels

enum HercaiBrandAssets {
    static let trayMark: NSImage? = loadImage(named: "hercai-tray-mark", size: NSSize(width: 18, height: 18))
    static let mark: NSImage? = loadImage(named: "hercai-mark", size: nil)
    static let wordmark: NSImage? = loadImage(named: "hercai-wordmark", size: nil)

    private static let providerCodex = loadImage(named: "provider-codex", size: nil)
    private static let providerClaudeCode = loadImage(named: "provider-claudecode", size: nil)
    private static let providerOpenAI = loadImage(named: "provider-openai", size: nil)
    private static let providerClaude = loadImage(named: "provider-claude", size: nil)
    private static let providerAntigravity = loadImage(named: "provider-antigravity", size: nil)
    private static let providerOpenRouter = loadImage(named: "provider-openrouter", size: nil)
    private static let providerGroq = loadImage(named: "provider-groq", size: nil)
    private static let providerCerebras = loadImage(named: "provider-cerebras", size: nil)
    private static let providerNvidia = loadImage(named: "provider-nvidia", size: nil)
    private static let providerGemini = loadImage(named: "provider-gemini", size: nil)
    private static let providerOllama = loadImage(named: "provider-ollama", size: nil)

    private static let modelQwen = loadImage(named: "model-qwen", size: nil)
    private static let modelMeta = loadImage(named: "model-meta", size: nil)
    private static let modelDeepSeek = loadImage(named: "model-deepseek", size: nil)
    private static let modelMistral = loadImage(named: "model-mistral", size: nil)
    private static let modelGrok = loadImage(named: "model-grok", size: nil)
    private static let modelMiniMax = loadImage(named: "model-minimax", size: nil)
    private static let modelKimi = loadImage(named: "model-kimi", size: nil)
    private static let modelGLM = loadImage(named: "model-glm", size: nil)

    static func providerLogo(for pid: ProviderID) -> NSImage? {
        switch pid {
        case .codexCLI: return providerCodex
        case .claudeCLI: return providerClaudeCode
        case .antigravityCLI: return providerAntigravity
        case .openRouter: return providerOpenRouter
        case .groq: return providerGroq
        case .cerebras: return providerCerebras
        case .nvidiaNIM: return providerNvidia
        case .gemini: return providerGemini
        case .anthropic: return providerClaude
        case .openAI: return providerOpenAI
        case .ollama: return providerOllama
        case .localLlama: return nil
        }
    }

    /// Resolves the model's own brand icon first (Qwen, OpenAI/GPT, Claude, Gemini, Meta/Llama, DeepSeek,
    /// Mistral, Grok, MiniMax, Kimi, GLM, NVIDIA), falling back to the provider's logo (or nil -> sparkles).
    static func modelLogo(for modelID: String, provider: ProviderID? = nil) -> NSImage? {
        let lower = modelID.lowercased()
        if lower.contains("qwen") || lower.contains("qwq") {
            return modelQwen
        }
        if lower.contains("gpt") || lower.contains("openai") || lower.contains("whisper")
            || lower.hasPrefix("o1") || lower.hasPrefix("o3") || lower.hasPrefix("o4")
            || lower.contains("/o1") || lower.contains("/o3") || lower.contains("/o4") {
            return providerOpenAI
        }
        if lower.contains("claude") || lower.contains("anthropic")
            || lower == "haiku" || lower == "sonnet" || lower == "opus" {
            return providerClaude
        }
        if lower.contains("gemini") || lower.contains("gemma") || lower.contains("google/") {
            return providerGemini
        }
        if lower.contains("llama") || lower.contains("meta-") || lower.contains("meta/") {
            return modelMeta
        }
        if lower.contains("deepseek") {
            return modelDeepSeek
        }
        if lower.contains("mistral") || lower.contains("mixtral") || lower.contains("pixtral") || lower.contains("codestral") || lower.contains("voxtral") {
            return modelMistral
        }
        if lower.contains("grok") || lower.contains("x-ai/") || lower.contains("xai/") {
            return modelGrok
        }
        if lower.contains("minimax") {
            return modelMiniMax
        }
        if lower.contains("kimi") || lower.contains("moonshot") {
            return modelKimi
        }
        if lower.contains("glm") || lower.contains("zhipu") || lower.contains("zai-") || lower.contains("chatglm") {
            return modelGLM
        }
        if lower.contains("nemotron") || lower.contains("nvidia/") {
            return providerNvidia
        }
        if let provider {
            return providerLogo(for: provider)
        }
        return nil
    }

    private static func loadImage(named name: String, size: NSSize?) -> NSImage? {
        let bundles: [Bundle] = [Bundle.module, Bundle.main]
        for bundle in bundles {
            if let url = bundle.url(forResource: name, withExtension: "png"),
               let img = NSImage(contentsOf: url) {
                if let size {
                    img.size = size
                }
                img.isTemplate = false
                return img
            }
        }
        return nil
    }
}
