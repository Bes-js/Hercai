import Foundation
import AVFoundation
import HercaiCore

/// Echo-safe multi-engine Text-to-Speech manager for Hercai.
/// Supports:
/// - macOS System Voices (`AVSpeechSynthesizer`, 0 MB extra RAM, auto-detects installed Premium/Enhanced voices)
/// - OpenAI TTS (`gpt-4o-mini-tts` / MP3 streaming via `AVAudioPlayer`)
/// - ElevenLabs (`eleven_flash_v2_5` / 32 languages including Turkish)
/// - Edge Neural (`edge-tts` free neural voices like `tr-TR-EmelNeural`)
/// - Lightweight Local AI TTS (`Supertonic 3`, `Kokoro-82M`, `Piper Offline`)
/// Automatically falls back to macOS System Voice on any network/tool failure and notifies
/// `onSpeakingChanged` so live microphone recognition pauses cleanly while Hercai speaks.
@MainActor
public final class SpeechOutputManager: NSObject {
    public private(set) var isSpeaking: Bool = false
    public private(set) var lastError: String? = nil
    public private(set) var currentLipSync: SpeechLipSyncState = .silent
    public var onSpeakingChanged: ((Bool) -> Void)?
    public var onLipSyncUpdated: ((SpeechLipSyncState) -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    private var audioPlayer: AVAudioPlayer?
    private var activeSpeakTask: Task<Void, Never>?
    private var speakingWatchdogTask: Task<Void, Never>?
    private var lipSyncTask: Task<Void, Never>?
    private var systemFallbackTask: Task<Void, Never>?
    private var synthRateMultiplier: Double = 1.0
    private var pendingSystemText: String = ""
    private var receivedWordRangeForCurrentUtterance: Bool = false
    private var synthBridge: SynthesizerDelegateBridge?
    private var playerBridge: AudioPlayerDelegateBridge?

    public static let ttsVenvDir: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".hercai/tts-venv", isDirectory: true)

    public override init() {
        super.init()
        let sBridge = SynthesizerDelegateBridge(
            onChange: { [weak self] speaking in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if !speaking && self.audioPlayer?.isPlaying == true { return }
                    if !speaking {
                        self.speakingWatchdogTask?.cancel()
                        self.speakingWatchdogTask = nil
                        self.stopLipSync()
                    } else if self.audioPlayer == nil {
                        self.armSystemVoiceLipSyncFallback()
                    }
                    self.isSpeaking = speaking
                    self.onSpeakingChanged?(speaking)
                }
            },
            onWordRange: { [weak self] word in
                Task { @MainActor [weak self] in
                    self?.driveSystemVoiceWordLipSync(word: word)
                }
            }
        )
        let pBridge = AudioPlayerDelegateBridge { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.speakingWatchdogTask?.cancel()
                self.speakingWatchdogTask = nil
                self.stopLipSync()
                self.audioPlayer = nil
                self.isSpeaking = false
                self.onSpeakingChanged?(false)
            }
        }
        self.synthBridge = sBridge
        self.playerBridge = pBridge
        synthesizer.delegate = sBridge
    }

    // MARK: - Installed macOS System Voices & Tool Checks

    public static func availableAppleVoices(for language: String) -> [TTSVoiceOption] {
        let prefix = HercaiL10n.resolvedCode(for: language)
        let all = AVSpeechSynthesisVoice.speechVoices()
        let matching = all.filter { $0.language.lowercased().hasPrefix(prefix) }
            .sorted { lhs, rhs in
                if lhs.quality.rawValue != rhs.quality.rawValue {
                    return lhs.quality.rawValue > rhs.quality.rawValue
                }
                return lhs.name < rhs.name
            }

        var options: [TTSVoiceOption] = [
            TTSVoiceOption(
                id: "auto",
                name: HercaiL10n.t("Otomatik En İyi", lang: language),
                tag: HercaiL10n.t("Önerilen", lang: language)
            )
        ]
        var seen = Set<String>()
        for v in matching {
            guard !seen.contains(v.identifier) else { continue }
            seen.insert(v.identifier)
            let qualityLabel: String = {
                switch v.quality {
                case .premium: return "Premium"
                case .enhanced: return HercaiL10n.t("Geliştirilmiş", lang: language)
                default: return HercaiL10n.t("Sistem", lang: language)
                }
            }()
            let genderLabel: String = {
                switch v.gender {
                case .female: return "\(HercaiL10n.t("Kadın", lang: language)) · \(qualityLabel)"
                case .male: return "\(HercaiL10n.t("Erkek", lang: language)) · \(qualityLabel)"
                default: return qualityLabel
                }
            }()
            options.append(TTSVoiceOption(id: v.identifier, name: v.name, tag: genderLabel))
        }
        return options
    }

    public static func isLocalToolAvailable(for engine: TTSEngineID) -> Bool {
        let bin = ttsVenvDir.appendingPathComponent("bin")
        switch engine {
        case .appleSystem, .openAITTS, .elevenLabs:
            return true
        case .edgeNeural:
            return findExecutable("edge-tts", extraDir: bin) != nil
        case .supertonicLocal:
            return FileManager.default.fileExists(atPath: ttsVenvDir.appendingPathComponent("bin/python").path) &&
                   FileManager.default.fileExists(atPath: ttsVenvDir.appendingPathComponent(".supertonic-installed").path)
        case .kokoroLocal:
            return FileManager.default.fileExists(atPath: ttsVenvDir.appendingPathComponent("bin/python").path) &&
                   FileManager.default.fileExists(atPath: ttsVenvDir.appendingPathComponent(".kokoro-installed").path)
        case .piperLocal:
            return findExecutable("piper", extraDir: bin) != nil
        }
    }

    public static func installCommand(for engine: TTSEngineID) -> String? {
        let venv = "~/.hercai/tts-venv"
        let setupVenv = "mkdir -p ~/.hercai && (command -v uv >/dev/null && uv venv --python 3.12 \(venv) || python3 -m venv \(venv))"
        switch engine {
        case .edgeNeural:
            return "\(setupVenv) && \(venv)/bin/pip install -q edge-tts && echo 'Edge Neural TTS hazır!'"
        case .supertonicLocal:
            return "\(setupVenv) && \(venv)/bin/pip install -q supertonic onnxruntime soundfile && touch \(venv)/.supertonic-installed && echo 'Supertonic 3 hazır!'"
        case .kokoroLocal:
            return "\(setupVenv) && \(venv)/bin/pip install -q mlx-audio soundfile && touch \(venv)/.kokoro-installed && echo 'Kokoro-82M MLX hazır!'"
        case .piperLocal:
            return "\(setupVenv) && \(venv)/bin/pip install -q piper-tts pathvalidate && echo 'Piper Offline TTS hazır!'"
        default:
            return nil
        }
    }

    // MARK: - Speak Entry Points

    public func speak(
        _ rawText: String,
        language: String = "en-US",
        settings: TTSSettings = TTSSettings(),
        fallbackOpenAIKey: String? = nil
    ) {
        let cleaned = sanitizeForSpeech(rawText)
        guard !cleaned.isEmpty else { return }

        stop()
        lastError = nil

        let engine = settings.engine
        let voiceID = settings.selectedVoiceID(for: engine, language: language)
        let rate = max(0.75, min(1.4, settings.speechRate))

        if engine == .appleSystem {
            speakWithAppleSystem(cleaned, language: language, voiceID: voiceID, rateMultiplier: rate)
            return
        }

        isSpeaking = true
        onSpeakingChanged?(true)
        armSpeakingWatchdog(estimatedTextLength: cleaned.count)

        activeSpeakTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.activeSpeakTask = nil }
            do {
                let audioData: Data
                switch engine {
                case .openAITTS:
                    let key = settings.apiKey(for: .openAITTS).trimmingCharacters(in: .whitespacesAndNewlines)
                    let effectiveKey = key.isEmpty ? (fallbackOpenAIKey ?? "") : key
                    audioData = try await Self.fetchOpenAITTS(text: cleaned, voice: voiceID, speed: rate, apiKey: effectiveKey)
                case .elevenLabs:
                    let key = settings.apiKey(for: .elevenLabs).trimmingCharacters(in: .whitespacesAndNewlines)
                    audioData = try await Self.fetchElevenLabsTTS(text: cleaned, voiceID: voiceID, apiKey: key)
                case .edgeNeural:
                    audioData = try await Self.synthesizeEdgeNeural(text: cleaned, voice: voiceID, rate: rate)
                case .supertonicLocal:
                    audioData = try await Self.synthesizeSupertonic(text: cleaned, voice: voiceID, language: language, speed: rate)
                case .kokoroLocal:
                    audioData = try await Self.synthesizeKokoro(text: cleaned, voice: voiceID, speed: rate)
                case .piperLocal:
                    audioData = try await Self.synthesizePiper(text: cleaned, modelID: voiceID)
                case .appleSystem:
                    return
                }
                guard !Task.isCancelled else { return }
                try self.playAudioData(audioData)
            } catch {
                guard !Task.isCancelled else { return }
                self.lastError = error.localizedDescription
                // Graceful fallback to macOS System Voice so user always hears a reply
                self.speakWithAppleSystem(cleaned, language: language, voiceID: "auto", rateMultiplier: rate)
            }
        }
    }

    public func stop() {
        activeSpeakTask?.cancel()
        activeSpeakTask = nil
        speakingWatchdogTask?.cancel()
        speakingWatchdogTask = nil
        stopLipSync()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        if let player = audioPlayer {
            player.stop()
            audioPlayer = nil
        }
        if isSpeaking {
            isSpeaking = false
            onSpeakingChanged?(false)
        }
    }

    private func emitLipSync(_ state: SpeechLipSyncState) {
        currentLipSync = state
        onLipSyncUpdated?(state)
    }

    private func stopLipSync() {
        lipSyncTask?.cancel()
        lipSyncTask = nil
        systemFallbackTask?.cancel()
        systemFallbackTask = nil
        receivedWordRangeForCurrentUtterance = false
        if currentLipSync != .silent {
            emitLipSync(.silent)
        }
    }

    /// Safety net for any macOS system voice that omits `willSpeakRangeOfSpeechString`:
    /// if no word callback arrives within 120ms of `didStart`, sequences exact word visemes across `pendingSystemText`.
    private func armSystemVoiceLipSyncFallback() {
        systemFallbackTask?.cancel()
        let fullText = pendingSystemText
        let rate = max(0.75, min(1.45, synthRateMultiplier))
        systemFallbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled, self.isSpeaking, self.audioPlayer == nil else { return }
            guard !self.receivedWordRangeForCurrentUtterance else { return }

            let words = fullText.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            var prev = SpeechLipSyncState(openness: 0, width: 0.5, roundness: 0, energy: 0, isSpeaking: true)
            for word in words {
                guard !Task.isCancelled, self.isSpeaking, !self.receivedWordRangeForCurrentUtterance else { return }
                let visemes = SpeechVisemeAnalyzer.visemes(forWord: word)
                guard !visemes.isEmpty else { continue }
                let totalWeight = visemes.reduce(0.0) { $0 + $1.weight }
                let wordDur = max(0.11, min(0.68, (Double(max(2, word.count)) * 0.068) / rate))
                let started = CFAbsoluteTimeGetCurrent()
                while !Task.isCancelled && self.isSpeaking && !self.receivedWordRangeForCurrentUtterance {
                    let elapsed = CFAbsoluteTimeGetCurrent() - started
                    if elapsed >= wordDur { break }
                    let progress = elapsed / wordDur
                    let targetW = progress * totalWeight
                    var acc = 0.0
                    var chosen = visemes[0]
                    for f in visemes {
                        acc += f.weight
                        if targetW <= acc { chosen = f; break }
                    }
                    let env = max(0.32, min(1.0, 0.38 + Float(sin(progress * .pi)) * 0.68))
                    let targetOpen = chosen.openness * env
                    let next = SpeechLipSyncState(
                        openness: prev.openness + (targetOpen - prev.openness) * 0.52,
                        width: prev.width + (chosen.width - prev.width) * 0.42,
                        roundness: prev.roundness + (chosen.roundness - prev.roundness) * 0.42,
                        energy: max(0.10, targetOpen * 0.95),
                        isSpeaking: true
                    )
                    prev = next
                    self.emitLipSync(next)
                    try? await Task.sleep(for: .milliseconds(16))
                }
                prev = SpeechLipSyncState(openness: 0.03, width: 0.52, roundness: 0.05, energy: 0.04, isSpeaking: true)
                self.emitLipSync(prev)
                try? await Task.sleep(for: .milliseconds(36))
            }
        }
    }

    /// 60Hz real-time decibel metering loop synchronized directly with `AVAudioPlayer` output.
    private func startAudioPlayerLipSync() {
        lipSyncTask?.cancel()
        lipSyncTask = Task { @MainActor [weak self] in
            var prev = SpeechLipSyncState(openness: 0, width: 0.5, roundness: 0, energy: 0, isSpeaking: true)
            while !Task.isCancelled {
                guard let self, let player = self.audioPlayer, player.isPlaying else {
                    break
                }
                player.updateMeters()
                let avgDB = player.averagePower(forChannel: 0)
                let peakDB = player.peakPower(forChannel: 0)
                let next = SpeechVisemeAnalyzer.fromAudioMeter(
                    averagePowerDB: avgDB,
                    peakPowerDB: peakDB,
                    previous: prev,
                    sampleTime: player.currentTime
                )
                prev = next
                self.emitLipSync(next)
                try? await Task.sleep(for: .milliseconds(16))
            }
            if let self, !Task.isCancelled {
                self.emitLipSync(.silent)
            }
        }
    }

    /// Drives word-synchronized phoneme/viseme articulation from `AVSpeechSynthesizer.willSpeakRangeOfSpeechString`.
    private func driveSystemVoiceWordLipSync(word: String) {
        guard isSpeaking, audioPlayer == nil else { return }
        receivedWordRangeForCurrentUtterance = true
        systemFallbackTask?.cancel()
        systemFallbackTask = nil
        let visemes = SpeechVisemeAnalyzer.visemes(forWord: word)
        guard !visemes.isEmpty else { return }

        lipSyncTask?.cancel()
        let rate = max(0.75, min(1.45, synthRateMultiplier))
        let totalWeight = visemes.reduce(0.0) { $0 + $1.weight }
        // Natural spoken duration per Turkish/English word (~68ms per character unit adjusted for speech rate)
        let wordDuration = max(0.11, min(0.72, (Double(max(2, word.count)) * 0.068) / rate))
        let startState = currentLipSync

        lipSyncTask = Task { @MainActor [weak self] in
            let startTime = CFAbsoluteTimeGetCurrent()
            let stepMs: UInt64 = 16
            var prev = startState
            while !Task.isCancelled {
                guard let self, self.isSpeaking else { return }
                let elapsed = CFAbsoluteTimeGetCurrent() - startTime
                if elapsed >= wordDuration {
                    // Soft settle between words so mouth closes naturally during pauses
                    let settled = SpeechLipSyncState(
                        openness: prev.openness * 0.18,
                        width: 0.52,
                        roundness: prev.roundness * 0.2,
                        energy: 0.06,
                        isSpeaking: true
                    )
                    self.emitLipSync(settled)
                    try? await Task.sleep(for: .milliseconds(42))
                    if !Task.isCancelled && self.isSpeaking {
                        self.emitLipSync(SpeechLipSyncState(openness: 0.02, width: 0.50, roundness: 0.04, energy: 0.0, isSpeaking: true))
                    }
                    return
                }

                let progress = elapsed / wordDuration
                let targetWeightPos = progress * totalWeight
                var acc = 0.0
                var chosen = visemes[0]
                for frame in visemes {
                    acc += frame.weight
                    if targetWeightPos <= acc {
                        chosen = frame
                        break
                    }
                }

                // Bell-curve syllable envelope within the word
                let edgeFade = Float(sin(min(1.0, max(0.0, progress)) * .pi))
                let envelope = max(0.32, min(1.0, 0.38 + edgeFade * 0.68))
                let targetOpen = chosen.openness * envelope
                let alpha: Float = 0.52
                let next = SpeechLipSyncState(
                    openness: prev.openness + (targetOpen - prev.openness) * alpha,
                    width: prev.width + (chosen.width - prev.width) * 0.42,
                    roundness: prev.roundness + (chosen.roundness - prev.roundness) * 0.42,
                    energy: max(0.10, targetOpen * 0.95),
                    isSpeaking: true
                )
                prev = next
                self.emitLipSync(next)
                try? await Task.sleep(for: .milliseconds(stepMs))
            }
        }
    }

    /// Safeguard against macOS `AVSpeechSynthesizer` / `AVAudioPlayer` occasionally dropping its
    /// `didFinish` delegate callback after several consecutive utterances, which would otherwise
    /// leave `isSpeaking == true` and permanently block microphone unpausing.
    private func armSpeakingWatchdog(estimatedTextLength: Int) {
        speakingWatchdogTask?.cancel()
        let maxSec = min(45.0, max(8.0, Double(estimatedTextLength) * 0.14 + 4.5))
        speakingWatchdogTask = Task { @MainActor [weak self] in
            let started = CFAbsoluteTimeGetCurrent()
            try? await Task.sleep(for: .milliseconds(1200))
            while !Task.isCancelled {
                guard let self, self.isSpeaking else { return }
                let elapsed = CFAbsoluteTimeGetCurrent() - started
                let stillActivelySynthesizing = self.synthesizer.isSpeaking
                    || (self.audioPlayer?.isPlaying == true)
                    || (self.activeSpeakTask != nil)
                if !stillActivelySynthesizing || elapsed >= maxSec {
                    self.audioPlayer?.stop()
                    self.audioPlayer = nil
                    if self.synthesizer.isSpeaking {
                        self.synthesizer.stopSpeaking(at: .immediate)
                    }
                    self.stopLipSync()
                    self.isSpeaking = false
                    self.speakingWatchdogTask = nil
                    self.onSpeakingChanged?(false)
                    return
                }
                try? await Task.sleep(for: .milliseconds(750))
            }
        }
    }

    // MARK: - Engine Implementations

    private func speakWithAppleSystem(_ text: String, language: String, voiceID: String, rateMultiplier: Double) {
        let resolvedLang = resolveLanguageCode(for: text, preferred: language)
        let utterance = AVSpeechUtterance(string: text)
        if voiceID != "auto", let specific = AVSpeechSynthesisVoice(identifier: voiceID) {
            utterance.voice = specific
        } else {
            utterance.voice = bestAppleVoice(for: resolvedLang)
        }
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(rateMultiplier)))
        utterance.pitchMultiplier = 1.0
        utterance.volume = 0.94
        utterance.preUtteranceDelay = 0.03
        utterance.postUtteranceDelay = 0.06

        synthRateMultiplier = rateMultiplier
        pendingSystemText = text
        receivedWordRangeForCurrentUtterance = false
        isSpeaking = true
        onSpeakingChanged?(true)
        armSpeakingWatchdog(estimatedTextLength: text.count)
        synthesizer.speak(utterance)
    }

    private func playAudioData(_ data: Data) throws {
        let player = try AVAudioPlayer(data: data)
        player.delegate = playerBridge
        player.isMeteringEnabled = true
        player.volume = 0.95
        player.prepareToPlay()
        self.audioPlayer = player
        self.isSpeaking = true
        self.onSpeakingChanged?(true)
        if player.play() {
            startAudioPlayerLipSync()
        } else {
            self.stopLipSync()
            self.audioPlayer = nil
            self.isSpeaking = false
            self.onSpeakingChanged?(false)
        }
    }

    private static func fetchOpenAITTS(text: String, voice: String, speed: Double, apiKey: String) async throws -> Data {
        guard !apiKey.isEmpty else {
            throw NSError(domain: "HercaiTTS", code: 401, userInfo: [NSLocalizedDescriptionKey: "OpenAI TTS için API anahtarı gerekli."])
        }
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/speech")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let payload: [String: Any] = [
            "model": "gpt-4o-mini-tts",
            "input": text,
            "voice": voice.isEmpty ? "nova" : voice,
            "speed": speed,
            "response_format": "mp3"
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode), !data.isEmpty else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            throw NSError(domain: "HercaiTTS", code: code, userInfo: [NSLocalizedDescriptionKey: "OpenAI TTS hatası (HTTP \(code))."])
        }
        return data
    }

    private static func fetchElevenLabsTTS(text: String, voiceID: String, apiKey: String) async throws -> Data {
        guard !apiKey.isEmpty else {
            throw NSError(domain: "HercaiTTS", code: 401, userInfo: [NSLocalizedDescriptionKey: "ElevenLabs API anahtarı gerekli."])
        }
        let vid = voiceID.isEmpty ? "21m00Tcm4TlvDq8ikWAM" : voiceID
        guard let url = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(vid)") else {
            throw NSError(domain: "HercaiTTS", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz ElevenLabs ses ID'si."])
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
        req.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        let payload: [String: Any] = [
            "text": text,
            "model_id": "eleven_flash_v2_5",
            "voice_settings": ["stability": 0.48, "similarity_boost": 0.78]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode), !data.isEmpty else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            throw NSError(domain: "HercaiTTS", code: code, userInfo: [NSLocalizedDescriptionKey: "ElevenLabs hatası (HTTP \(code))."])
        }
        return data
    }

    private static func synthesizeEdgeNeural(text: String, voice: String, rate: Double) async throws -> Data {
        let bin = ttsVenvDir.appendingPathComponent("bin")
        guard let exe = findExecutable("edge-tts", extraDir: bin) else {
            throw NSError(domain: "HercaiTTS", code: 404, userInfo: [NSLocalizedDescriptionKey: "edge-tts kurulu değil — ‘Terminal’de Kur’ butonuna bas."])
        }
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("hercai-edge-\(UUID().uuidString).mp3")
        defer { try? FileManager.default.removeItem(at: outURL) }
        let pct = Int(((rate - 1.0) * 100).rounded())
        let rateArg = pct >= 0 ? "+\(pct)%" : "\(pct)%"
        try await runSubprocess(exe, args: ["--voice", voice, "--rate=\(rateArg)", "--text", text, "--write-media", outURL.path], timeout: 12)
        return try Data(contentsOf: outURL)
    }

    private static func synthesizeSupertonic(text: String, voice: String, language: String, speed: Double) async throws -> Data {
        let py = ttsVenvDir.appendingPathComponent("bin/python").path
        guard FileManager.default.fileExists(atPath: py) else {
            throw NSError(domain: "HercaiTTS", code: 404, userInfo: [NSLocalizedDescriptionKey: "Supertonic 3 kurulu değil — ‘Terminal’de Kur’ butonuna bas."])
        }
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("hercai-supertonic-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: outURL) }
        let lang = HercaiL10n.resolvedCode(for: language)
        let script = """
        import sys, soundfile as sf
        from supertonic import TTS
        tts = TTS(auto_download=True)
        style = tts.get_voice_style(voice_name=sys.argv[2])
        wav, _ = tts.synthesize(sys.argv[1], voice_style=style, lang=sys.argv[3], speed=float(sys.argv[4]))
        tts.save_audio(wav, sys.argv[5])
        """
        try await runSubprocess(py, args: ["-c", script, text, voice, lang, String(format: "%.2f", speed), outURL.path], timeout: 30)
        return try Data(contentsOf: outURL)
    }

    private static func synthesizeKokoro(text: String, voice: String, speed: Double) async throws -> Data {
        let py = ttsVenvDir.appendingPathComponent("bin/python").path
        guard FileManager.default.fileExists(atPath: py) else {
            throw NSError(domain: "HercaiTTS", code: 404, userInfo: [NSLocalizedDescriptionKey: "Kokoro-82M kurulu değil — ‘Terminal’de Kur’ butonuna bas."])
        }
        let outDir = FileManager.default.temporaryDirectory.appendingPathComponent("hercai-kokoro-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outDir) }
        let prefix = outDir.appendingPathComponent("out").path
        let script = """
        import sys
        from mlx_audio.tts.generate import generate_audio
        generate_audio(text=sys.argv[1], model_path="prince-canuma/Kokoro-82M", voice=sys.argv[2], speed=float(sys.argv[3]), file_prefix=sys.argv[4], audio_format="wav", verbose=False)
        """
        try await runSubprocess(py, args: ["-c", script, text, voice, String(format: "%.2f", speed), prefix], timeout: 30)
        let files = (try? FileManager.default.contentsOfDirectory(at: outDir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "wav" }) ?? []
        guard let wav = files.first else {
            throw NSError(domain: "HercaiTTS", code: 500, userInfo: [NSLocalizedDescriptionKey: "Kokoro ses dosyası oluşturamadı."])
        }
        return try Data(contentsOf: wav)
    }

    private static func synthesizePiper(text: String, modelID: String) async throws -> Data {
        let bin = ttsVenvDir.appendingPathComponent("bin")
        guard let exe = findExecutable("piper", extraDir: bin) else {
            throw NSError(domain: "HercaiTTS", code: 404, userInfo: [NSLocalizedDescriptionKey: "Piper kurulu değil — ‘Terminal’de Kur’ butonuna bas."])
        }
        let modelDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hercai/piper-models", isDirectory: true)
        try? FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("hercai-piper-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: outURL) }
        try await runSubprocess(exe, args: ["--model", modelID, "--data-dir", modelDir.path, "--output_file", outURL.path], stdinText: text, timeout: 20)
        return try Data(contentsOf: outURL)
    }

    private static func findExecutable(_ name: String, extraDir: URL) -> String? {
        let candidates = [
            extraDir.appendingPathComponent(name).path,
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    private static func runSubprocess(_ exe: String, args: [String], stdinText: String? = nil, timeout: Double) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: exe)
                proc.arguments = args
                let errPipe = Pipe()
                proc.standardError = errPipe
                proc.standardOutput = Pipe()
                let inPipe = Pipe()
                if stdinText != nil {
                    proc.standardInput = inPipe
                }
                do {
                    try proc.run()
                    if let stdinText, let data = stdinText.data(using: .utf8) {
                        inPipe.fileHandleForWriting.write(data)
                        try? inPipe.fileHandleForWriting.close()
                    }
                    let deadline = Date().addingTimeInterval(timeout)
                    while proc.isRunning && Date() < deadline {
                        Thread.sleep(forTimeInterval: 0.03)
                    }
                    if proc.isRunning {
                        proc.terminate()
                        continuation.resume(throwing: NSError(domain: "HercaiTTS", code: 408, userInfo: [NSLocalizedDescriptionKey: "TTS zaman aşımına uğradı."]))
                        return
                    }
                    if proc.terminationStatus == 0 {
                        continuation.resume(returning: ())
                    } else {
                        let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                        continuation.resume(throwing: NSError(domain: "HercaiTTS", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: String(errStr.prefix(160))]))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Helpers

    private func bestAppleVoice(for languageCode: String) -> AVSpeechSynthesisVoice? {
        let prefix = String(languageCode.prefix(2)).lowercased()
        let matching = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.lowercased().hasPrefix(prefix)
        }
        // Prefer female premium/enhanced voices for warm AI assistant tone
        let femaleMatching = matching.filter { $0.gender == .female }
        if let fPrem = femaleMatching.first(where: { $0.quality == .premium }) { return fPrem }
        if let fEnh = femaleMatching.first(where: { $0.quality == .enhanced }) { return fEnh }
        if let prem = matching.first(where: { $0.quality == .premium }) { return prem }
        if let enh = matching.first(where: { $0.quality == .enhanced }) { return enh }
        if let fDef = femaleMatching.first { return fDef }
        return AVSpeechSynthesisVoice(language: languageCode) ?? matching.first
    }

    private func resolveLanguageCode(for text: String, preferred: String) -> String {
        if preferred != "auto" && !preferred.isEmpty {
            return preferred
        }
        let turkishChars = CharacterSet(charactersIn: "çğıöşüÇĞİÖŞÜ")
        if text.rangeOfCharacter(from: turkishChars) != nil {
            return "tr-TR"
        }
        return HercaiL10n.resolvedSpeechLocale(for: preferred)
    }

    private func sanitizeForSpeech(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let regex = try? NSRegularExpression(pattern: #"https?://\S+"#) {
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if text.count > 220 {
            let prefix = String(text.prefix(220))
            if let lastPeriod = prefix.lastIndex(of: ".") {
                text = String(prefix[...lastPeriod])
            } else {
                text = prefix
            }
        }
        return text
    }
}

private final class SynthesizerDelegateBridge: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    let onChange: @Sendable (Bool) -> Void
    let onWordRange: @Sendable (String) -> Void

    init(
        onChange: @escaping @Sendable (Bool) -> Void,
        onWordRange: @escaping @Sendable (String) -> Void
    ) {
        self.onChange = onChange
        self.onWordRange = onWordRange
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        onChange(true)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        let ns = utterance.speechString as NSString
        guard characterRange.location != NSNotFound,
              characterRange.location + characterRange.length <= ns.length else { return }
        let word = ns.substring(with: characterRange)
        onWordRange(word)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onChange(false)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        onChange(false)
    }
}

private final class AudioPlayerDelegateBridge: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    let onFinished: @Sendable () -> Void

    init(onFinished: @escaping @Sendable () -> Void) {
        self.onFinished = onFinished
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        onFinished()
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        onFinished()
    }
}
