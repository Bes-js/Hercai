import Foundation
@preconcurrency import AVFoundation
import Observation

/// Lightweight real-time microphone capture (16 kHz mono Float32) with adaptive energy VAD + barge-in callbacks.
/// IMPORTANT: All AVAudioEngine tap closures live inside the nonisolated `AudioTapRunner` so Swift 6
/// never inserts a `@MainActor` isolation check on CoreAudio's real-time render thread.
@MainActor
@Observable
public final class AudioCaptureManager {
    public private(set) var isListening: Bool = false
    public private(set) var isPaused: Bool = false
    public private(set) var isSpeechActive: Bool = false
    public private(set) var isEchoCancellationActive: Bool = false
    public private(set) var inputLevel: Float = 0.0

    public var onSpeechStarted: (@MainActor () -> Void)?
    public var onSpeechSegmentCompleted: (@MainActor ([Float]) -> Void)?
    public var onLevelUpdated: (@MainActor (Float) -> Void)?

    private var runner: AudioTapRunner?

    public init() {}

    public func start(enableEchoCancellation: Bool = true) throws {
        guard !isListening else { return }

        let runner = AudioTapRunner()
        let aecActive = try runner.start(enableEchoCancellation: enableEchoCancellation) { [weak self] event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.inputLevel = event.rms
                    self.isSpeechActive = event.speechActive
                    self.onLevelUpdated?(event.rms)
                    if event.justStartedSpeech {
                        self.onSpeechStarted?()
                    }
                    if let completed = event.completedSegment {
                        self.onSpeechSegmentCompleted?(completed)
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
        }
        runner?.setPaused(paused)
    }

    public func stop() {
        runner?.stop()
        runner = nil
        isListening = false
        isPaused = false
        isSpeechActive = false
        inputLevel = 0.0
    }
}

struct VADEvent: Sendable {
    let rms: Float
    let speechActive: Bool
    let justStartedSpeech: Bool
    let completedSegment: [Float]?
}

/// Strictly nonisolated runner owning AVAudioEngine and the CoreAudio tap block.
private final class AudioTapRunner: @unchecked Sendable {
    private var engine: AVAudioEngine?
    private let vadProcessor = AudioVADProcessor()

    func setPaused(_ paused: Bool) {
        vadProcessor.setPaused(paused)
        if paused {
            engine?.pause()
        } else {
            try? engine?.start()
        }
    }

    @discardableResult
    func start(enableEchoCancellation: Bool, onEvent: @escaping @Sendable (VADEvent) -> Void) throws -> Bool {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        // Hardware Acoustic Echo Cancellation (VoiceProcessingIO) removes speaker/video playback from mic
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
            throw NSError(domain: "Hercai.Audio", code: 500, userInfo: [
                NSLocalizedDescriptionKey: "Mikrofon giriş formatı okunamadı. Sistem Ayarları'ndan mikrofonu kontrol edin."
            ])
        }

        // VoiceProcessingIO on Apple Silicon exposes 7 channels; extract channel 0 to mono BEFORE resampling to 16 kHz!
        guard let monoInputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: hwFormat.sampleRate,
            channels: 1,
            interleaved: false
        ), let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: monoInputFormat, to: targetFormat) else {
            throw NSError(domain: "Hercai.Audio", code: 500, userInfo: [
                NSLocalizedDescriptionKey: "16 kHz ses dönüştürücü başlatılamadı."
            ])
        }

        let processor = self.vadProcessor
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { buffer, _ in
            guard buffer.frameLength > 0, let srcData = buffer.floatChannelData else { return }

            let sourceMonoBuffer: AVAudioPCMBuffer
            if hwFormat.channelCount > 1 {
                guard let monoBuf = AVAudioPCMBuffer(pcmFormat: monoInputFormat, frameCapacity: buffer.frameLength),
                      let dstData = monoBuf.floatChannelData else { return }
                monoBuf.frameLength = buffer.frameLength
                memcpy(dstData[0], srcData[0], Int(buffer.frameLength) * MemoryLayout<Float>.size)
                sourceMonoBuffer = monoBuf
            } else {
                sourceMonoBuffer = buffer
            }

            let ratio = targetFormat.sampleRate / monoInputFormat.sampleRate
            let outCapacity = max(64, AVAudioFrameCount(Double(sourceMonoBuffer.frameLength) * ratio) + 64)
            guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
                return
            }

            var error: NSError?
            var consumed = false
            converter.convert(to: converted, error: &error) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return sourceMonoBuffer
            }

            guard error == nil, let channelData = converted.floatChannelData, converted.frameLength > 0 else {
                return
            }
            let count = Int(converted.frameLength)
            let samples = Array(UnsafeBufferPointer(start: channelData[0], count: count))
            let event = processor.process(samples: samples)
            onEvent(event)
        }

        engine.prepare()
        try engine.start()
        self.engine = engine
        return aecEnabled
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        vadProcessor.reset()
    }
}

/// Thread-safe streaming VAD accumulator. Designed so a CoreML Silero VAD scorer can drop in cleanly.
final class AudioVADProcessor: @unchecked Sendable {
    private let lock = NSLock()
    private let baseSpeechThreshold: Float = 0.034
    private let silenceHangoverSamples = 14_400 // 900 ms at 16 kHz (prevents mid-sentence chops)
    private let minSegmentSamples = 5_600       // 350 ms
    private let maxSegmentSamples = 16_000 * 15 // 15 s cap

    private var active = false
    private var paused = false
    private var silenceCount = 0
    private var noiseFloor: Float = 0.015
    private var preRoll: [Float] = []
    private var buffer: [Float] = []

    func setPaused(_ isPaused: Bool) {
        lock.lock()
        defer { lock.unlock() }
        paused = isPaused
        if isPaused {
            active = false
            silenceCount = 0
            preRoll.removeAll(keepingCapacity: true)
            buffer.removeAll(keepingCapacity: true)
        }
    }

    func process(samples: [Float]) -> VADEvent {
        lock.lock()
        defer { lock.unlock() }

        guard !paused, !samples.isEmpty else {
            return VADEvent(rms: 0, speechActive: false, justStartedSpeech: false, completedSegment: nil)
        }

        var sumSq: Float = 0
        for s in samples { sumSq += s * s }
        let rms = sqrt(sumSq / Float(samples.count))
        if !active {
            noiseFloor = noiseFloor * 0.94 + min(rms, 0.08) * 0.06
        }
        let dynamicThreshold = max(baseSpeechThreshold, noiseFloor * 1.9)
        let isVoiceFrame = rms >= dynamicThreshold

        var justStarted = false
        var completed: [Float]?

        if isVoiceFrame {
            silenceCount = 0
            if !active {
                active = true
                justStarted = true
                buffer = preRoll
            }
            buffer.append(contentsOf: samples)
            if buffer.count >= maxSegmentSamples {
                completed = buffer
                buffer.removeAll(keepingCapacity: true)
                active = false
            }
        } else if active {
            buffer.append(contentsOf: samples)
            silenceCount += samples.count
            if silenceCount >= silenceHangoverSamples {
                if buffer.count >= minSegmentSamples {
                    completed = buffer
                }
                buffer.removeAll(keepingCapacity: true)
                active = false
                silenceCount = 0
            }
        } else {
            preRoll.append(contentsOf: samples)
            let maxPreRoll = 3_200 // 200 ms pre-roll
            if preRoll.count > maxPreRoll {
                preRoll.removeFirst(preRoll.count - maxPreRoll)
            }
        }

        return VADEvent(
            rms: min(1.0, rms * 8.0),
            speechActive: active,
            justStartedSpeech: justStarted,
            completedSegment: completed
        )
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        active = false
        silenceCount = 0
        preRoll.removeAll()
        buffer.removeAll()
    }
}
