import Foundation
@preconcurrency import AVFoundation
@preconcurrency import Speech
import Observation

/// Zero-WAV real-time streaming macOS Speech-to-Text engine using `SFSpeechAudioBufferRecognitionRequest`.
/// Streams live microphone buffers directly to Apple's on-device Speech Neural Engine, emits partial words
/// as the user speaks, and triggers final commands ~550 ms after end-of-utterance without file I/O.
///
/// IMPORTANT: `AVAudioEngine` and its CoreAudio tap closure live inside the strictly nonisolated
/// `StreamingSpeechRunner` so Swift 6 never inserts a `@MainActor` isolation check on the audio thread.
@MainActor
@Observable
public final class LiveStreamingSpeechEngine {
    public private(set) var isListening: Bool = false
    public private(set) var isPaused: Bool = false
    public private(set) var isSpeechActive: Bool = false
    public private(set) var isEchoCancellationActive: Bool = false
    public private(set) var inputLevel: Float = 0.0
    public private(set) var partialTranscript: String = ""

    public var onSpeechStarted: (@MainActor () -> Void)?
    public var onPartialTranscript: (@MainActor (String) -> Void)?
    public var onFinalTranscript: (@MainActor (String) -> Void)?
    public var onLevelUpdated: (@MainActor (Float) -> Void)?
    public var onError: (@MainActor (String) -> Void)?

    private var runner: StreamingSpeechRunner?

    public init() {}

    public static func requestAuthorization() async -> Bool {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current == .authorized { return true }
        if current == .denied || current == .restricted { return false }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    public func start(
        localeIdentifier: String = "tr-TR",
        preferOnDevice: Bool = true,
        enableEchoCancellation: Bool = true
    ) throws {
        guard !isListening else { return }

        let runner = StreamingSpeechRunner()
        let aecActive = try runner.start(
            localeIdentifier: localeIdentifier,
            preferOnDevice: preferOnDevice,
            enableEchoCancellation: enableEchoCancellation
        ) { [weak self] event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isListening else { return }
                    switch event {
                    case .level(let rms, let speechActive, let justStarted):
                        self.inputLevel = rms
                        self.isSpeechActive = speechActive
                        self.onLevelUpdated?(rms)
                        if justStarted {
                            self.onSpeechStarted?()
                        }
                    case .partial(let text):
                        self.partialTranscript = text
                        self.isSpeechActive = true
                        self.onPartialTranscript?(text)
                    case .final(let text):
                        self.partialTranscript = ""
                        self.isSpeechActive = false
                        self.onFinalTranscript?(text)
                    case .error(let message):
                        self.onError?(message)
                    }
                }
            }
        }

        self.runner = runner
        self.isEchoCancellationActive = aecActive
        self.isListening = true
    }

    public func setPaused(_ paused: Bool) {
        guard isListening else { return }
        isPaused = paused
        if paused {
            isSpeechActive = false
            inputLevel = 0.0
            partialTranscript = ""
        }
        runner?.setPaused(paused)
    }

    public func stop() {
        runner?.stop()
        runner = nil
        isListening = false
        isPaused = false
        isSpeechActive = false
        isEchoCancellationActive = false
        inputLevel = 0.0
        partialTranscript = ""
    }

    /// Drains the 16 kHz mono Float32 PCM captured during the current utterance
    /// so local Qwen3-ASR / Whisper models can refine the final transcript while keeping live streaming preview.
    public func drainRecordedPCM16k() -> [Float] {
        runner?.drainRecordedPCM16k() ?? []
    }

    public func clearRecordedPCM16k() {
        runner?.clearRecordedPCM16k()
    }
}

private enum StreamingSpeechEvent: Sendable {
    case level(rms: Float, speechActive: Bool, justStarted: Bool)
    case partial(String)
    case final(String)
    case error(String)
}

/// Strictly nonisolated runner owning `AVAudioEngine` and `SFSpeechRecognizer`.
private final class StreamingSpeechRunner: @unchecked Sendable {
    private let lock = NSLock()
    private let workerQueue = DispatchQueue(label: "dev.hercai.live-speech", qos: .userInteractive)

    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var debounceTimer: DispatchSourceTimer?
    private var watchdogTimer: DispatchSourceTimer?
    private var configChangeObserver: NSObjectProtocol?

    private var isRunning = false
    private var isPaused = false
    private var preferOnDevice = true
    private var enableEchoCancellation = true
    private var taskStartedAt: CFAbsoluteTime = 0
    private var lastAudioBufferAt: CFAbsoluteTime = 0
    private var generation: Int = 0
    private var latestPartial: String = ""
    private var emittedForGeneration: Bool = false
    private var wasVoiceActive: Bool = false
    private var consecutiveVoiceFrames: Int = 0
    private var lastVoiceTimestamp: CFAbsoluteTime = 0
    private var lastPartialTimestamp: CFAbsoluteTime = 0
    private var noiseFloor: Float = 0.015
    private var recordedPCM16k: [Float] = []
    private let maxRecordedPCM16kSamples = 16_000 * 20
    private var onEvent: (@Sendable (StreamingSpeechEvent) -> Void)?

    /// Wait for a brisk natural pause (~0.85s after last word + brief acoustic silence, capped at 1.35s max).
    private let endOfUtteranceDelayMs: Int = 850
    private let minAcousticSilenceSec: Double = 0.35
    private let maxWaitAfterLastWordSec: Double = 1.35
    private let baseSpeechThreshold: Float = 0.032

    private static let contextualVocabulary: [String] = [
        "Claude", "ChatGPT", "Codex", "Antigravity", "Gemini", "OpenRouter", "Groq",
        "Hercai", "Safari", "Google Chrome", "Arc", "YouTube", "Spotify", "Terminal",
        "Finder", "Notlar", "Anımsatıcılar", "Takvim", "Mesajlar", "Mail", "VS Code",
        "Sistem Ayarları", "System Settings", "Ekran Kaydı", "Screen Recording",
        "Ekran Kaydetme", "Erişilebilirlik", "Accessibility", "Mikrofon", "Gizlilik ve Güvenlik",
        "kapat", "aç", "tıkla", "kaydır", "ara", "oynat", "duraklat"
    ]

    @discardableResult
    func start(
        localeIdentifier: String,
        preferOnDevice: Bool,
        enableEchoCancellation: Bool,
        onEvent: @escaping @Sendable (StreamingSpeechEvent) -> Void
    ) throws -> Bool {
        let locale: Locale
        if localeIdentifier.isEmpty || localeIdentifier == "auto" {
            locale = Locale.current
        } else {
            locale = Locale(identifier: localeIdentifier)
        }

        guard let recognizer = SFSpeechRecognizer(locale: locale)
            ?? SFSpeechRecognizer(locale: Locale(identifier: "tr-TR"))
            ?? SFSpeechRecognizer() else {
            throw NSError(domain: "Hercai.LiveSpeech", code: 500, userInfo: [
                NSLocalizedDescriptionKey: "macOS SpeechRecognizer bu dil için başlatılamadı (\(localeIdentifier))."
            ])
        }
        guard recognizer.isAvailable else {
            throw NSError(domain: "Hercai.LiveSpeech", code: 503, userInfo: [
                NSLocalizedDescriptionKey: "macOS Dikte / Konuşma Tanıma servisi şu anda kullanılamıyor."
            ])
        }

        lock.lock()
        self.recognizer = recognizer
        self.preferOnDevice = preferOnDevice
        self.enableEchoCancellation = enableEchoCancellation
        self.onEvent = onEvent
        self.isRunning = true
        self.isPaused = false
        self.generation = 0
        self.latestPartial = ""
        self.emittedForGeneration = false
        self.wasVoiceActive = false
        self.consecutiveVoiceFrames = 0
        self.lastVoiceTimestamp = 0
        self.lastPartialTimestamp = 0
        self.noiseFloor = 0.015
        self.recordedPCM16k.removeAll(keepingCapacity: true)
        lock.unlock()

        let aecEnabled = try buildAndStartAudioEngine(enableEchoCancellation: enableEchoCancellation)
        startNewRecognitionTask()
        startHealthWatchdog()
        return aecEnabled
    }

    /// Builds (or cleanly rebuilds) `AVAudioEngine` + AEC tap + `.AVAudioEngineConfigurationChange` observer.
    /// Automatically recovers when macOS CoreAudio resets the hardware graph after TTS playback or multiple tasks!
    @discardableResult
    private func buildAndStartAudioEngine(enableEchoCancellation: Bool) throws -> Bool {
        lock.lock()
        let oldEngine = self.engine
        let oldObserver = self.configChangeObserver
        self.engine = nil
        self.configChangeObserver = nil
        lock.unlock()

        if let oldObserver {
            NotificationCenter.default.removeObserver(oldObserver)
        }
        oldEngine?.inputNode.removeTap(onBus: 0)
        oldEngine?.stop()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        var aecEnabled = false
        if enableEchoCancellation {
            do {
                try inputNode.setVoiceProcessingEnabled(true)
                inputNode.isVoiceProcessingBypassed = false
                inputNode.isVoiceProcessingAGCEnabled = true
                inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(
                    enableAdvancedDucking: false,
                    duckingLevel: .min
                )
                aecEnabled = true
            } catch {
                aecEnabled = false
            }
        }

        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw NSError(domain: "Hercai.LiveSpeech", code: 500, userInfo: [
                NSLocalizedDescriptionKey: "Mikrofon giriş formatı okunamadı. Sistem Ayarları'ndan mikrofonu kontrol edin."
            ])
        }

        let monoFormat: AVAudioFormat? = hwFormat.channelCount > 1
            ? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: hwFormat.sampleRate, channels: 1, interleaved: false)
            : nil

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
            guard let self, buffer.frameLength > 0 else { return }

            self.lock.lock()
            self.lastAudioBufferAt = CFAbsoluteTimeGetCurrent()
            let activeReq = self.request
            let running = self.isRunning
            let paused = self.isPaused
            let callback = self.onEvent
            self.lock.unlock()

            guard running, !paused else { return }

            if let monoFormat,
               let srcChannels = buffer.floatChannelData,
               let monoBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
               let dstChannels = monoBuffer.floatChannelData {
                let frameCount = Int(buffer.frameLength)
                monoBuffer.frameLength = buffer.frameLength
                memcpy(dstChannels[0], srcChannels[0], frameCount * MemoryLayout<Float>.size)
                activeReq?.append(monoBuffer)
            } else {
                activeReq?.append(buffer)
            }

            if let data = buffer.floatChannelData {
                let count = Int(buffer.frameLength)
                let ptr = data[0]
                var sumSq: Float = 0
                let strideStep = max(1, count / 128)
                var samplesRead = 0
                var i = 0
                while i < count {
                    let s = ptr[i]
                    sumSq += s * s
                    samplesRead += 1
                    i += strideStep
                }
                let rms = samplesRead > 0 ? sqrt(sumSq / Float(samplesRead)) : 0

                let srcRate = hwFormat.sampleRate
                let step = srcRate / 16_000.0
                let outCount = max(1, Int(Double(count) / step))
                var chunk16k = [Float]()
                chunk16k.reserveCapacity(outCount)
                var pos: Double = 0
                while pos < Double(count) {
                    let idx0 = Int(pos)
                    let idx1 = min(count - 1, idx0 + 1)
                    let frac = Float(pos - Double(idx0))
                    chunk16k.append(ptr[idx0] * (1.0 - frac) + ptr[idx1] * frac)
                    pos += step
                }

                self.lock.lock()
                self.recordedPCM16k.append(contentsOf: chunk16k)
                if self.recordedPCM16k.count > self.maxRecordedPCM16kSamples {
                    self.recordedPCM16k.removeFirst(self.recordedPCM16k.count - self.maxRecordedPCM16kSamples)
                }
                if !self.wasVoiceActive {
                    self.noiseFloor = self.noiseFloor * 0.94 + min(rms, 0.08) * 0.06
                }
                let dynamicThreshold = max(self.baseSpeechThreshold, self.noiseFloor * 1.85)
                let frameHasVoice = rms >= dynamicThreshold
                if frameHasVoice {
                    self.consecutiveVoiceFrames += 1
                    self.lastVoiceTimestamp = CFAbsoluteTimeGetCurrent()
                } else {
                    self.consecutiveVoiceFrames = 0
                }
                let active = frameHasVoice && self.consecutiveVoiceFrames >= 4
                let justStarted = active && !self.wasVoiceActive
                if active {
                    self.wasVoiceActive = true
                } else if !frameHasVoice && (CFAbsoluteTimeGetCurrent() - self.lastVoiceTimestamp) > 0.35 {
                    self.wasVoiceActive = false
                }
                let reportedActive = self.wasVoiceActive
                self.lock.unlock()

                callback?(.level(rms: min(1.0, rms * 8.0), speechActive: reportedActive, justStarted: justStarted))
            }
        }

        engine.prepare()
        try engine.start()

        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            guard let runner = self else { return }
            runner.workerQueue.asyncAfter(deadline: .now() + .milliseconds(180)) {
                runner.recoverAudioAndRecognitionIfNeeded(forceRebuildEngine: true)
            }
        }

        lock.lock()
        self.engine = engine
        self.configChangeObserver = observer
        self.lastAudioBufferAt = CFAbsoluteTimeGetCurrent()
        lock.unlock()
        return aecEnabled
    }

    private func startHealthWatchdog() {
        lock.lock()
        watchdogTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: workerQueue)
        timer.schedule(deadline: .now() + .seconds(4), repeating: .seconds(4))
        timer.setEventHandler { [weak self] in
            self?.recoverAudioAndRecognitionIfNeeded(forceRebuildEngine: false)
        }
        watchdogTimer = timer
        lock.unlock()
        timer.resume()
    }

    /// Periodic self-healing check: guarantees `AVAudioEngine` never stays stopped after macOS audio
    /// route changes / TTS playback and rotates `SFSpeechRecognitionTask` cleanly before Apple's 60s cap!
    private func recoverAudioAndRecognitionIfNeeded(forceRebuildEngine: Bool) {
        lock.lock()
        guard isRunning, !isPaused else {
            lock.unlock()
            return
        }
        let eng = engine
        let tsk = task
        let req = request
        let aec = enableEchoCancellation
        let now = CFAbsoluteTimeGetCurrent()
        let taskAge = now - taskStartedAt
        let bufferSilenceAge = lastAudioBufferAt > 0 ? (now - lastAudioBufferAt) : 0
        let hasActivePartial = !latestPartial.isEmpty || wasVoiceActive
        lock.unlock()

        // Detect silent CoreAudio / VoiceProcessingIO tap starvation even when engine.isRunning reports true!
        let audioTapStalled = (bufferSilenceAge >= 3.5)
        var rebuilt = false
        if forceRebuildEngine || audioTapStalled || eng == nil || eng?.isRunning == false {
            if !forceRebuildEngine && !audioTapStalled, let eng {
                do {
                    try eng.start()
                } catch {
                    _ = try? buildAndStartAudioEngine(enableEchoCancellation: aec)
                    rebuilt = true
                }
            } else {
                _ = try? buildAndStartAudioEngine(enableEchoCancellation: aec)
                rebuilt = true
            }
        }

        let taskDead = (tsk == nil || req == nil || tsk?.state == .completed || tsk?.state == .canceling)
        let dueForProactiveRotation = (!hasActivePartial && taskAge >= 42.0)
        if rebuilt || taskDead || dueForProactiveRotation {
            startNewRecognitionTask()
        }
    }

    func drainRecordedPCM16k() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let copy = recordedPCM16k
        recordedPCM16k.removeAll(keepingCapacity: true)
        return copy
    }

    func clearRecordedPCM16k() {
        lock.lock()
        recordedPCM16k.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    func setPaused(_ paused: Bool) {
        lock.lock()
        guard isRunning, self.isPaused != paused else {
            lock.unlock()
            return
        }
        self.isPaused = paused
        if paused {
            generation += 1
            latestPartial = ""
            emittedForGeneration = true
            wasVoiceActive = false
            consecutiveVoiceFrames = 0
            let t = debounceTimer
            let req = request
            let tsk = task
            let eng = engine
            debounceTimer = nil
            request = nil
            task = nil
            lock.unlock()
            t?.cancel()
            req?.endAudio()
            tsk?.cancel()
            eng?.pause()
        } else {
            let eng = engine
            let aec = enableEchoCancellation
            self.lastAudioBufferAt = CFAbsoluteTimeGetCurrent()
            lock.unlock()
            if let eng {
                do {
                    if !eng.isRunning {
                        try eng.start()
                    }
                } catch {
                    _ = try? buildAndStartAudioEngine(enableEchoCancellation: aec)
                }
            } else {
                _ = try? buildAndStartAudioEngine(enableEchoCancellation: aec)
            }
            startNewRecognitionTask()
        }
    }

    func stop() {
        lock.lock()
        isRunning = false
        generation += 1
        let activeEngine = engine
        let activeTask = task
        let activeRequest = request
        let activeTimer = debounceTimer
        let activeWatchdog = watchdogTimer
        let activeObserver = configChangeObserver
        engine = nil
        task = nil
        request = nil
        debounceTimer = nil
        watchdogTimer = nil
        configChangeObserver = nil
        latestPartial = ""
        onEvent = nil
        lock.unlock()

        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
        activeWatchdog?.cancel()
        activeTimer?.cancel()
        activeRequest?.endAudio()
        activeTask?.cancel()
        activeEngine?.inputNode.removeTap(onBus: 0)
        activeEngine?.stop()
    }

    private func startNewRecognitionTask() {
        lock.lock()
        guard isRunning, !isPaused, let recognizer else {
            lock.unlock()
            return
        }
        debounceTimer?.cancel()
        debounceTimer = nil
        request?.endAudio()
        task?.cancel()

        generation += 1
        let currentGen = generation
        latestPartial = ""
        emittedForGeneration = false

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        req.taskHint = .dictation
        req.contextualStrings = Self.contextualVocabulary
        if preferOnDevice && recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }
        self.request = req
        self.taskStartedAt = CFAbsoluteTimeGetCurrent()
        lock.unlock()

        let recTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            self.handleRecognitionCallback(generation: currentGen, result: result, error: error)
        }

        lock.lock()
        if self.generation == currentGen && self.isRunning {
            self.task = recTask
        } else {
            recTask.cancel()
        }
        lock.unlock()
    }

    private func handleRecognitionCallback(
        generation callbackGen: Int,
        result: SFSpeechRecognitionResult?,
        error: Error?
    ) {
        lock.lock()
        guard isRunning, !isPaused, callbackGen == self.generation else {
            lock.unlock()
            return
        }
        let callback = self.onEvent
        lock.unlock()

        if let result {
            let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                lock.lock()
                let changed = (text != latestPartial)
                latestPartial = text
                if changed {
                    lastPartialTimestamp = CFAbsoluteTimeGetCurrent()
                }
                lock.unlock()

                if changed {
                    callback?(.partial(text))
                    scheduleEndOfUtteranceTimer(for: callbackGen)
                }
            }

            if result.isFinal {
                finalizeCurrentUtterance(for: callbackGen)
                return
            }
        }

        if let error {
            // Normal on-device silence / task timeout / rotation cancellation — silently recycle task
            let nsErr = error as NSError
            let isExpectedReset = (nsErr.domain == "kAFAssistantErrorDomain" && [203, 216, 1110].contains(nsErr.code))
                || nsErr.code == 301
                || nsErr.localizedDescription.lowercased().contains("cancel")
                || nsErr.localizedDescription.lowercased().contains("no speech")

            lock.lock()
            let hadText = !latestPartial.isEmpty && !emittedForGeneration
            lock.unlock()

            if hadText {
                finalizeCurrentUtterance(for: callbackGen)
            } else {
                if !isExpectedReset {
                    callback?(.error(error.localizedDescription))
                }
                scheduleRestart(afterMs: 220, expectedGen: callbackGen)
            }
        }
    }

    private func scheduleEndOfUtteranceTimer(for expectedGen: Int, delayMs: Int? = nil) {
        let waitMs = delayMs ?? endOfUtteranceDelayMs
        lock.lock()
        debounceTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: workerQueue)
        timer.schedule(deadline: .now() + .milliseconds(waitMs))
        timer.setEventHandler { [weak self] in
            self?.tryFinalizeAfterSilence(for: expectedGen)
        }
        debounceTimer = timer
        lock.unlock()
        timer.resume()
    }

    /// Only finalizes when the speaker has genuinely paused acoustically; if they are still talking,
    /// extends the timer smoothly instead of chopping the sentence in half.
    private func tryFinalizeAfterSilence(for expectedGen: Int) {
        lock.lock()
        guard isRunning, expectedGen == generation, !emittedForGeneration else {
            lock.unlock()
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        let silentFor = now - lastVoiceTimestamp
        let sinceLastWord = now - lastPartialTimestamp
        let stillSpeaking = (wasVoiceActive || silentFor < minAcousticSilenceSec) && sinceLastWord < maxWaitAfterLastWordSec
        lock.unlock()

        if stillSpeaking {
            scheduleEndOfUtteranceTimer(for: expectedGen, delayMs: 450)
            return
        }
        finalizeCurrentUtterance(for: expectedGen)
    }

    private func finalizeCurrentUtterance(for expectedGen: Int) {
        lock.lock()
        guard isRunning, expectedGen == generation, !emittedForGeneration else {
            lock.unlock()
            return
        }
        emittedForGeneration = true
        debounceTimer?.cancel()
        debounceTimer = nil
        let finalText = latestPartial.trimmingCharacters(in: .whitespacesAndNewlines)
        latestPartial = ""
        let callback = onEvent
        lock.unlock()

        // Ignore phantom 1-2 character noise bursts
        if finalText.count >= 3 {
            callback?(.final(finalText))
        }
        // Immediately rotate to a clean recognition request for the next spoken command
        scheduleRestart(afterMs: 120, expectedGen: expectedGen)
    }

    private func scheduleRestart(afterMs: Int, expectedGen: Int) {
        workerQueue.asyncAfter(deadline: .now() + .milliseconds(afterMs)) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let shouldRestart = self.isRunning && !self.isPaused && self.generation == expectedGen
            self.lock.unlock()
            if shouldRestart {
                self.startNewRecognitionTask()
            }
        }
    }
}
