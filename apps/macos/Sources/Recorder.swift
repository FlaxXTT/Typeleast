import AVFoundation
import Foundation

// Recorder.swift - AVAudioEngine input -> 16 kHz mono PCM16 in memory -> temp WAV.

enum RecorderError: Error, CustomStringConvertible {
    case busy
    case cancelled
    case noInputDevice
    case permissionDenied
    case permissionNotDetermined
    case converterUnavailable
    case engineFailed(String)
    case tooShort(Double)

    var description: String {
        switch self {
        case .busy: return L10n.text("正在录音")
        case .cancelled: return L10n.text("已取消")
        case .noInputDevice: return L10n.text("找不到麦克风")
        case .permissionDenied: return L10n.text("麦克风权限被拒绝")
        case .permissionNotDetermined: return L10n.text("没有麦克风权限")
        case .converterUnavailable: return L10n.text("无法创建 16 kHz 单声道转换器")
        case .engineFailed(let m): return L10n.text("音频引擎启动失败：") + m
        case .tooShort(let s): return String(format: L10n.text("录音太短（%.2f 秒）"), s)
        }
    }
}

/// One open microphone. A recording can go through several when the device changes under it.
final class CaptureInput {
    let isRunning: () -> Bool
    /// The system's default microphone at the moment this one was opened.
    let defaultInput: AudioDeviceID?
    private let lock = NSLock()
    private var teardown: (() -> Void)?

    init(defaultInput: AudioDeviceID? = nil, isRunning: @escaping () -> Bool, close: @escaping () -> Void) {
        self.defaultInput = defaultInput
        self.isRunning = isRunning
        teardown = close
    }

    /// Safe from any thread, and only the first call does anything.
    func close() {
        lock.lock(); let work = teardown; teardown = nil; lock.unlock()
        work?()
    }
}

final class Recorder {
    static let targetSampleRate: Double = 16000
    static let bytesPerSecond = 32000      // 16000 Hz * 2 bytes * 1 channel

    /// Rebuilt for every recording: after sleep, a restart or a device change, a long-lived engine
    /// keeps the old input format, and installing a tap with it raises an exception that aborts the app.
    private var input: CaptureInput?
    private let startup = RecordingStartup()
    private let lock = NSLock()
    private var pcm = Data()
    private var captureGeneration: UInt64 = 0
    private var capTimer: Timer?
    private var smoothedLevel: Float = 0
    private let metersVoice: Bool
    private var voice: Float = 0
    private var inputName = ""
    var microphoneName: String {
        lock.lock(); defer { lock.unlock() }
        return inputName
    }

    private(set) var isRecording = false
    var isStarting: Bool { startup.isPending }
    private(set) var startedAt: Date?
    private(set) var truncated = false

    /// Hard cap; auto-finalises when reached (contract: <= 600 s).
    var maxSeconds: Int = 1800
    var onAutoStop: (() -> Void)?
    /// Called with the engine just before each recording starts.
    var prepareEngine: ((AVAudioEngine) -> Void)?
    /// True while no particular microphone is chosen (or the chosen one is gone), so a new
    /// system default should take over a recording in progress.
    var followsDefaultInput: () -> Bool = { true }
    /// The recording moved to another microphone; the argument is its name.
    var onInputChanged: ((String) -> Void)?
    /// The microphone went away and none could be opened. What was recorded is still there.
    var onInputLost: (() -> Void)?
    /// Test seam: stands in for a real microphone.
    var openForTests: (() throws -> CaptureInput)?

    private var reconnecting = false
    private var recheckInput = false
    private var pendingCheck: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []
    /// Guarded by `lock`: when audio last arrived, and whether this microphone has delivered any.
    private var lastBufferAt: TimeInterval = 0
    private var hasDelivered = false
    /// A running microphone delivers many buffers a second, silence included.
    static let stalledAfter: TimeInterval = 2.5
    /// A device change settles in steps (Bluetooth takes longest), so opening is tried a few times.
    static let reconnectDelays: [TimeInterval] = [0, 0.3, 0.6, 1.0]

    /// Demo input (TYPELEAST_DEMO_WAV): 16 kHz mono PCM16 fed in at real-time pace
    /// instead of the microphone, so a screen recording shows the real pipeline
    /// (waveform, local recognition, cleanup, paste) without anyone's voice.
    /// Never set in normal use.
    var demoPCM: Data?
    private var demoTimer: Timer?
    private var demoOffset = 0

    init(metersVoice: Bool = false) {
        self.metersVoice = metersVoice
        observers.append(NotificationCenter.default.addObserver(forName: AudioDevices.defaultInputDidChange,
                                                                object: nil, queue: .main) { [weak self] _ in
            self?.inputMayHaveChanged()
        })
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    var elapsed: Double {
        guard let s = startedAt else { return 0 }
        return Date().timeIntervalSince(s)
    }

    var byteCount: Int {
        lock.lock(); defer { lock.unlock() }
        return pcm.count
    }

    /// Appends 16 kHz mono PCM16 bytes for isolated in-process self-test playback without opening the microphone.
    func appendSimulatedPCM(_ data: Data) {
        lock.lock()
        pcm.append(data)
        lock.unlock()
    }

    /// Copies a bounded slice of audio without stopping the engine. Offsets are bytes into
    /// 16-bit PCM and are rounded down to a sample boundary. Offsets beyond the captured end
    /// are clamped so the caller cannot skip audio that has not been captured yet.
    func pcmSnapshot(fromByteOffset offset: Int, endByteOffset limit: Int? = nil) -> (pcm: Data, nextByteOffset: Int) {
        lock.lock(); defer { lock.unlock() }
        let availableEnd = pcm.count - pcm.count % 2
        let boundedOffset = min(max(0, offset), availableEnd)
        let start = boundedOffset - boundedOffset % 2
        let boundedEnd = min(max(0, limit ?? availableEnd), availableEnd)
        let end = max(start, boundedEnd - boundedEnd % 2)
        return (pcm.subdata(in: start..<end), end)
    }

    // MARK: live level

    /// Smoothed loudness of the most recent capture buffers, 0...1 (see loudness(rms:)).
    /// Never blocks.
    func level() -> Float {
        lock.lock(); defer { lock.unlock() }
        return smoothedLevel
    }

    /// Latest 50 ms sample of the noise-gated voice band, normalized to 0...1.
    func voiceLevel() -> Float {
        lock.lock(); defer { lock.unlock() }
        return voice
    }

    /// Weight of a louder buffer in smoothLevel(): rises fast so speech peaks show.
    static let levelAttack: Float = 0.6
    /// Weight of a quieter buffer in smoothLevel(): falls more gently, without jitter.
    static let levelRelease: Float = 0.3

    /// Quietest level that still registers (room noise sits below it).
    static let loudnessFloorDb: Float = -52
    /// Level treated as full scale (a raised voice close to the microphone).
    static let loudnessCeilingDb: Float = -14

    /// Maps any reading into a usable 0...1 level (NaN / infinite / negative -> 0).
    static func clampLevel(_ value: Float) -> Float {
        guard value.isFinite else { return 0 }
        return min(1, max(0, value))
    }

    /// Linear RMS -> 0...1 on a decibel scale. Linear RMS puts ordinary speech at
    /// 0.01-0.1, which barely moves a meter and makes quiet and loud look alike;
    /// decibels spread room noise (0), quiet, normal and loud speech (1) apart.
    static func loudness(rms: Float) -> Float {
        let value = clampLevel(rms)
        guard value > 0 else { return 0 }
        let db = 20 * log10(value)
        return clampLevel((db - loudnessFloorDb) / (loudnessCeilingDb - loudnessFloorDb))
    }

    /// Asymmetric exponential smoothing: fast attack, gentle release.
    static func smoothLevel(previous: Float, sample: Float) -> Float {
        let fresh = clampLevel(sample)
        let old = clampLevel(previous)
        let weight = fresh > old ? Recorder.levelAttack : Recorder.levelRelease
        return clampLevel(old + weight * (fresh - old))
    }

    /// Pure RMS (0...1) of one tap buffer across all channels. Never throws; a buffer
    /// with no readable samples, or only NaN/infinite samples, reads as 0.
    static func rms(of buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        let channels = max(1, Int(buffer.format.channelCount))
        let interleaved = buffer.format.isInterleaved
        let rows = interleaved ? 1 : channels
        let perRow = interleaved ? frames * channels : frames
        var sum = 0.0
        var counted = 0

        if let data = buffer.floatChannelData {
            for r in 0..<rows {
                let row = data[r]
                for i in 0..<perRow {
                    let v = Double(row[i])
                    if v.isFinite { sum += v * v; counted += 1 }
                }
            }
        } else if let data = buffer.int16ChannelData {
            for r in 0..<rows {
                let row = data[r]
                for i in 0..<perRow {
                    let v = Double(row[i]) / 32768.0
                    sum += v * v; counted += 1
                }
            }
        } else if let data = buffer.int32ChannelData {
            for r in 0..<rows {
                let row = data[r]
                for i in 0..<perRow {
                    let v = Double(row[i]) / 2147483648.0
                    sum += v * v; counted += 1
                }
            }
        } else {
            return 0
        }
        guard counted > 0 else { return 0 }
        return clampLevel(Float((sum / Double(counted)).squareRoot()))
    }

    // MARK: permission

    static func authorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    static func requestMicrophoneAccess(_ done: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async { done(granted) }
        }
    }

    // MARK: lifecycle

    func start() throws {
        guard !isRecording, !isStarting else { throw RecorderError.busy }
        if let demo = demoPCM {
            startDemo(demo)
            return
        }
        let token = resetCapture()
        input = try openInput(prepare: prepareEngine, limit: maxSeconds, token: token)
        captureStarted(at: Date())
    }

    /// The daily dictation path: the pill and Escape remain responsive while
    /// Core Audio selects a device and starts its engine. Demo timers stay on main.
    func startAsync(completion: @escaping (Result<Void, Error>) -> Void) {
        guard !isRecording, !isStarting else { completion(.failure(RecorderError.busy)); return }
        let token = resetCapture(), prepare = prepareEngine, limit = maxSeconds, demo = demoPCM
        startup.begin(open: { () -> (CaptureInput?, Date) in
            guard self.isCurrentCapture(token) else { throw RecorderError.cancelled }
            let input: CaptureInput?
            if demo == nil { input = try self.openInput(prepare: prepare, limit: limit, token: token) }
            else { input = nil }
            return (input, Date())
        }, discard: { capture in
            capture.0?.close()
        }, completion: { result in
            switch result {
            case .success(let (input, started)):
                self.input = input
                if let demo { self.startDemo(demo) } else { self.captureStarted(at: started) }
                completion(.success(()))
            case .failure(let error): completion(.failure(error))
            }
        })
    }

    private func resetCapture() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        captureGeneration &+= 1
        pcm = Data(); smoothedLevel = 0; voice = 0; inputName = ""
        hasDelivered = false
        truncated = false
        return captureGeneration
    }

    private func isCurrentCapture(_ token: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return captureGeneration == token
    }

    private func openInput(prepare: ((AVAudioEngine) -> Void)?, limit: Int, token: UInt64,
                           named: ((String) -> Void)? = nil) throws -> CaptureInput {
        if let openForTests { return try openForTests() }
        let status = Recorder.authorizationStatus()
        if status == .denied || status == .restricted { throw RecorderError.permissionDenied }
        if status == .notDetermined { throw RecorderError.permissionNotDetermined }

        AudioDevices.startWatching()
        let defaultInput = AudioDevices.systemDefaultInput()
        let engine = AVAudioEngine()
        // Host hook, e.g. to select a non-default microphone, before the input format is read.
        prepare?(engine)
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw RecorderError.noInputDevice }
        guard let target = AudioConvert.targetFormat(),
              var conv = AudioConvert.makeConverter(from: inFormat) else {
            throw RecorderError.converterUnavailable
        }
        var meter = metersVoice ? VoiceCaptureMeter(sampleRate: inFormat.sampleRate) : nil
        // No format is imposed on the tap: a device still settling after a switch may already have
        // another one, and a mismatch raises an exception that ends the app. Follow the buffers.
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let self else { return }
            if buffer.format != conv.inputFormat {
                guard let next = AudioConvert.makeConverter(from: buffer.format) else { return }
                conv = next
                if self.metersVoice { meter = VoiceCaptureMeter(sampleRate: buffer.format.sampleRate) }
            }
            self.consume(buffer, converter: conv, target: target, meter: meter, limit: limit, token: token)
        }
        do {
            guard isCurrentCapture(token) else { throw RecorderError.cancelled }
            engine.prepare()
            guard isCurrentCapture(token) else { throw RecorderError.cancelled }
            try engine.start()
            let deviceID = AudioInputSelector.currentDeviceID(in: engine)
            // Resolve the human-readable input name off the startup critical path so
            // multiple CoreAudio property IPCs never delay capture readiness.
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let self, self.isCurrentCapture(token) else { return }
                let name = AudioDevices.recordingInputName(for: deviceID) ?? ""
                self.lock.lock()
                let current = self.captureGeneration == token
                if current { self.inputName = name }
                self.lock.unlock()
                if current { DispatchQueue.main.async { named?(name) } }
            }
        } catch {
            Self.closeEngine(engine)
            if let error = error as? RecorderError { throw error }
            throw RecorderError.engineFailed(error.localizedDescription)
        }
        // The engine stops itself when its device changes format or disappears.
        let observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                              object: engine, queue: nil) { [weak self] _ in
            DispatchQueue.main.async { self?.inputMayHaveChanged() }
        }
        return CaptureInput(defaultInput: defaultInput, isRunning: { engine.isRunning }, close: {
            NotificationCenter.default.removeObserver(observer)
            Self.closeEngine(engine)
        })
    }

    // MARK: microphone changes during a recording

    /// Device changes arrive in bursts: look once, a moment after the last one.
    func inputMayHaveChanged() {
        guard isRecording, demoPCM == nil else { return }
        if reconnecting { recheckInput = true; return }
        pendingCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reconnectInput(force: false) }
        pendingCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    /// Keep the audio so far and continue it on the microphone that is available now.
    private func reconnectInput(force: Bool) {
        pendingCheck?.cancel()
        pendingCheck = nil
        guard isRecording, !reconnecting, let old = input else { return }
        reconnecting = true
        recheckInput = false
        lock.lock(); let token = captureGeneration; lock.unlock()
        let prepare = prepareEngine, limit = maxSeconds, follows = followsDefaultInput
        startup.perform { [weak self] in
            guard let self else { old.close(); return }
            let moved = old.defaultInput.map { was in AudioDevices.systemDefaultInput().map { $0 != was } ?? true } ?? false
            guard force || !old.isRunning() || (moved && follows()) else {
                DispatchQueue.main.async { if self.isCurrentCapture(token) { self.reconnecting = false } }
                return
            }
            let began = ProcessInfo.processInfo.systemUptime
            old.close()
            self.lock.lock(); self.voice = 0; self.smoothedLevel = 0; self.lock.unlock()
            var opened: CaptureInput?
            for delay in Self.reconnectDelays {
                let until = ProcessInfo.processInfo.systemUptime + delay
                while self.isCurrentCapture(token), ProcessInfo.processInfo.systemUptime < until { usleep(30_000) }
                guard self.isCurrentCapture(token) else { return }
                self.lock.lock(); self.hasDelivered = false; self.lock.unlock()
                opened = try? self.openInput(prepare: prepare, limit: limit, token: token, named: { [weak self] name in
                    guard let self, self.isRecording, self.isCurrentCapture(token) else { return }
                    self.onInputChanged?(name)
                })
                if opened != nil { break }
            }
            DispatchQueue.main.async {
                guard self.isRecording, self.isCurrentCapture(token) else {
                    if let opened { self.startup.close { opened.close() } }
                    return
                }
                self.reconnecting = false
                let ms = Int((ProcessInfo.processInfo.systemUptime - began) * 1000)
                guard let opened else {
                    DiagnosticsLog.write("recording.input-lost", ["ms": String(ms)])
                    self.onInputLost?()
                    return
                }
                DiagnosticsLog.write("recording.input-switched", ["ms": String(ms)])
                self.input = opened
                self.lock.lock(); self.lastBufferAt = ProcessInfo.processInfo.systemUptime; self.lock.unlock()
                if self.recheckInput { self.inputMayHaveChanged() }
            }
        }
    }

    /// Catches a microphone that stops without any notice.
    private func checkForStall() {
        guard input != nil, !reconnecting else { return }
        lock.lock(); let last = lastBufferAt, delivered = hasDelivered; lock.unlock()
        guard ProcessInfo.processInfo.systemUptime - last >= Self.stalledAfter else { return }
        if delivered || !retriedSilentInput {
            retriedSilentInput = !delivered
            reconnectInput(force: true)
        } else {
            DiagnosticsLog.write("recording.input-lost", ["code": "silent"])
            onInputLost?()
        }
    }
    private var retriedSilentInput = false

    private func resetReconnect() {
        pendingCheck?.cancel()
        pendingCheck = nil
        reconnecting = false
        recheckInput = false
        retriedSilentInput = false
    }

    private func captureStarted(at date: Date) {
        resetReconnect()
        isRecording = true
        startedAt = date
        lock.lock(); lastBufferAt = ProcessInfo.processInfo.systemUptime; lock.unlock()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self = self, self.isRecording else { return }
            if self.elapsed >= Double(self.maxSeconds) {
                self.onAutoStop?()
            } else {
                self.checkForStall()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        capTimer = timer
    }

    private static func closeEngine(_ engine: AVAudioEngine) {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// Returns the finished WAV, or throws if nothing usable was captured.
    @discardableResult
    func finish() throws -> (url: URL, bytes: Int, seconds: Double, truncated: Bool) {
        guard isRecording else { throw RecorderError.tooShort(0) }
        capTimer?.invalidate()
        capTimer = nil
        if demoPCM != nil {
            demoTimer?.invalidate()
            demoTimer = nil
        } else {
            input?.close()
            input = nil
        }
        resetReconnect()
        isRecording = false
        let seconds = elapsed
        startedAt = nil
        lock.lock(); captureGeneration &+= 1; voice = 0; let data = pcm; lock.unlock()
        let audioSeconds = Double(data.count) / Double(Recorder.bytesPerSecond)
        guard data.count >= Recorder.bytesPerSecond / 5, audioSeconds > 0.15 else {
            throw RecorderError.tooShort(audioSeconds)
        }
        let name = "dsh-voice-" + String(Int(Date().timeIntervalSince1970 * 1000)) + ".wav"
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(name)
        try Wav.write(pcm: data, to: url)
        _ = seconds
        return (url, data.count, audioSeconds, truncated)
    }

    /// Non-blocking finish for the interactive dictation path: snapshots captured PCM
    /// on main in < 1 ms and tears down the AVAudioEngine on the serial audio queue so
    /// CoreAudio/Bluetooth teardown and WAV disk I/O never stall the handoff animation.
    func finishDetached() throws -> (pcm: Data, bytes: Int, seconds: Double, truncated: Bool) {
        guard isRecording else { throw RecorderError.tooShort(0) }
        capTimer?.invalidate()
        capTimer = nil
        let closing: CaptureInput?
        if demoPCM != nil {
            demoTimer?.invalidate()
            demoTimer = nil
            closing = nil
        } else {
            closing = input
            input = nil
        }
        resetReconnect()
        isRecording = false
        startedAt = nil
        // Keep `pcm` intact (just like `finish()`) so DoubaoLiveAudio can drain the tail
        // via `pcmSnapshot` before the next `resetCapture()` clears it.
        lock.lock(); captureGeneration &+= 1; voice = 0; let data = pcm; lock.unlock()
        if let closing { startup.close { closing.close() } }
        let audioSeconds = Double(data.count) / Double(Recorder.bytesPerSecond)
        guard data.count >= Recorder.bytesPerSecond / 5, audioSeconds > 0.15 else {
            throw RecorderError.tooShort(audioSeconds)
        }
        return (data, data.count, audioSeconds, truncated)
    }

    func cancel() {
        startup.cancel()
        lock.lock(); captureGeneration &+= 1; lock.unlock()
        capTimer?.invalidate()
        capTimer = nil
        demoTimer?.invalidate()
        demoTimer = nil
        if isRecording && demoPCM == nil {
            if let closing = input { startup.close { closing.close() } }
            input = nil
        }
        resetReconnect()
        isRecording = false
        startedAt = nil
        lock.lock(); pcm = Data(); smoothedLevel = 0; voice = 0; inputName = ""; lock.unlock()
    }

    // MARK: demo input

    private func startDemo(_ demo: Data) {
        lock.lock(); pcm = Data(); smoothedLevel = 0; voice = 0; inputName = ""; lock.unlock()
        truncated = false
        demoOffset = 0
        isRecording = true
        startedAt = Date()
        let interval = VoiceCaptureMeter.interval
        let chunkBytes = Int(Double(Recorder.bytesPerSecond) * interval)
        let meter = metersVoice ? VoiceCaptureMeter(sampleRate: Self.targetSampleRate) : nil
        var trailingTicks = 0
        demoTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] timer in
            guard let self = self, self.isRecording else { timer.invalidate(); return }
            if self.demoOffset < demo.count {
                let end = min(demo.count, self.demoOffset + chunkBytes)
                let chunk = demo.subdata(in: demo.startIndex + self.demoOffset ..< demo.startIndex + end)
                self.demoOffset = end
                var sum = 0.0
                let count = chunk.count / 2
                chunk.withUnsafeBytes { raw in
                    func pcmSample(_ index: Int) -> Float {
                        Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32768
                    }
                    for i in 0..<count {
                        let v = Double(pcmSample(i))
                        sum += v * v
                    }
                    meter?.append(count: count, sample: pcmSample)
                }
                let sample = count > 0 ? Recorder.loudness(rms: Float((sum / Double(count)).squareRoot())) : 0
                self.lock.lock()
                self.voice = meter?.level ?? 0
                self.pcm.append(chunk)
                self.smoothedLevel = Recorder.smoothLevel(previous: self.smoothedLevel, sample: sample)
                self.lock.unlock()
            } else {
                // A moment of quiet after the last word, like a person about to press stop.
                self.lock.lock()
                self.voice = 0
                self.smoothedLevel = Recorder.smoothLevel(previous: self.smoothedLevel, sample: 0)
                self.lock.unlock()
                trailingTicks += 1
                if trailingTicks == 8 {
                    timer.invalidate()
                    self.onAutoStop?()
                }
            }
        }
    }

    // MARK: capture

    private func consume(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter,
                         target: AVAudioFormat, meter: VoiceCaptureMeter?, limit: Int, token: UInt64) {
        guard isCurrentCapture(token), let chunk = AudioConvert.convert(buffer, using: converter, to: target) else { return }
        let sample = Recorder.loudness(rms: Recorder.rms(of: buffer))
        meter?.append(buffer)
        let maxBytes = Recorder.bytesPerSecond * limit
        lock.lock()
        guard captureGeneration == token else { lock.unlock(); return }
        lastBufferAt = ProcessInfo.processInfo.systemUptime
        hasDelivered = true
        voice = meter?.level ?? 0
        smoothedLevel = Recorder.smoothLevel(previous: smoothedLevel, sample: sample)
        if pcm.count < maxBytes {
            let room = min(chunk.count, maxBytes - pcm.count)
            pcm.append(chunk.prefix(room))
            if room < chunk.count { truncated = true }
        } else {
            truncated = true
        }
        lock.unlock()
    }
}
