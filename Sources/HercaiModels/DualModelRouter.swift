import Foundation
import HercaiCore

/// Classifies each turn into `.fast` (e.g. Cerebras / Groq ~250ms) vs `.smart` (e.g. Claude / Gemini / Codex)
/// so everyday desktop navigation executes at sub-second speed while complex multi-step, writing,
/// visual, or error-recovery tasks automatically escalate to the stronger reasoning provider.
public enum DualModelRouter {
    private static let smartIndicators: [String] = [
        "özetle", "summarize", "analiz", "analyze", "karşılaştır", "compare",
        "mail yaz", "e-posta yaz", "eposta yaz", "draft", "cevap yaz",
        "kod", "code", "hata", "debug", "düzelt", "refactor", "neden", "açıkla",
        "planla", "adım adım", "ve sonra", "ardından", "sonra da", "sonra ",
        "kestirme", "takvim", "toplantı oluştur"
    ]

    public static func classify(
        prompt: String,
        step: Int,
        hasScreenshot: Bool,
        previousStepFailed: Bool
    ) -> ModelRoutingTier {
        if hasScreenshot || previousStepFailed || step >= 3 {
            return .smart
        }

        let lower = prompt.lowercased(with: Locale(identifier: "tr_TR"))
        let words = lower.split(whereSeparator: { $0.isWhitespace })
        if words.count >= 15 {
            return .smart
        }

        if smartIndicators.contains(where: { lower.contains($0) }) {
            return .smart
        }

        return .fast
    }
}
