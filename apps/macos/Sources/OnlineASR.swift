import Foundation
import Network

enum OnlineASRProvider: String, CaseIterable, Codable, Sendable {
    case local, doubao, funASR
}

enum RecognitionFailure: String, Codable {
    case temporary, configuration, rateLimited, audio, unknown, cancelled

    var message: String {
        switch self {
        case .temporary: return L10n.text("语音识别暂时不可用")
        case .configuration: return L10n.text("请检查语音识别模型或授权")
        case .rateLimited: return L10n.text("语音识别请求过于频繁")
        case .audio: return L10n.text("录音格式或长度不受支持")
        case .unknown: return L10n.text("听写失败")
        case .cancelled: return L10n.text("已取消")
        }
    }
}

struct DoubaoVocabularyTables: Sendable {
    var hotwords = ""
    var replacements = ""
}

struct OnlineASRConfiguration: Sendable {
    let provider: OnlineASRProvider
    let apiKey: String
    let workspaceID: String
    var doubaoSpeechSmoothing = true
    var doubaoHotwords = ""
    var doubaoTables = DoubaoVocabularyTables()
    var includeWordTimings = false
    var doubaoASRContext = ""
}

struct OnlineASRWord: Decodable, Sendable {
    let startMilliseconds: Int
    let endMilliseconds: Int
    let text: String

    enum CodingKeys: String, CodingKey {
        case startMilliseconds = "start_time", endMilliseconds = "end_time", text
    }
}

struct OnlineASRUtterance: Sendable {
    let startMilliseconds: Int
    let endMilliseconds: Int?
    let speakerID: String?
    let text: String
    var words: [OnlineASRWord] = []
}

struct OnlineASRTranscript: Sendable {
    var text: String
    var utterances: [OnlineASRUtterance] = []
    var temporaryAudioCleanupFailed = false
}

/// Lightweight OS network path observer so online ASR can detect offline state immediately
/// instead of hanging silently on a dead socket.
final class NetworkReachability: @unchecked Sendable {
    static let shared = NetworkReachability()
    private let lock = NSLock()
    private var monitor: NWPathMonitor?
    private var offline = false

    private init() {
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            self?.lock.withLock { self?.offline = (path.status == .unsatisfied) }
        }
        m.start(queue: DispatchQueue(label: "com.dsh.voice.network-reachability", qos: .utility))
        monitor = m
    }

    var isOffline: Bool { lock.withLock { offline } }
}

/// Each take has its own stop boundary. The recorder already stores the PCM for history.
final class DoubaoLiveAudio: @unchecked Sendable {
    private let recorder: Recorder
    private let lock = NSLock()
    private var finalByteCount: Int?
    private var finalPCM: Data?
    private var finished = false
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

    init(recorder: Recorder) { self.recorder = recorder }

    /// Suspends until `finish(byteCount:pcm:)` is called. Safe to call across multiple
    /// sequential rolling segments: cancelling one segment's timer never marks the take finished.
    func waitForEndOfRecording() async throws {
        try Task.checkCancellation()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let alreadyFinished: Bool = lock.withLock {
                    if finished { return true }
                    waiters[id] = continuation
                    return false
                }
                if alreadyFinished { continuation.resume() }
            }
        } onCancel: {
            let continuation: CheckedContinuation<Void, Error>? = lock.withLock {
                waiters.removeValue(forKey: id)
            }
            continuation?.resume(throwing: CancellationError())
        }
    }

    func finish(byteCount: Int, pcm: Data? = nil) {
        let pending: [CheckedContinuation<Void, Error>] = lock.withLock {
            finalByteCount = byteCount
            if let pcm { finalPCM = pcm }
            finished = true
            let list = Array(waiters.values)
            waiters.removeAll()
            return list
        }
        for continuation in pending { continuation.resume() }
    }

    func send(_ chunk: (Data, Bool) async throws -> Void) async throws {
        _ = try await sendSegment(from: 0, softMaxBytes: Int.max, hardMaxBytes: Int.max, chunk)
    }

    /// Stream one bounded segment starting at `startOffset`.
    /// When the segment reaches `softMaxBytes`, rolls cleanly on the first quiet
    /// 100 ms frame (or unconditionally at `hardMaxBytes`) with `moreAudio = true`.
    /// Short takes that finish before `softMaxBytes` complete in one segment with `moreAudio = false`.
    func sendSegment(from startOffset: Int, softMaxBytes: Int, hardMaxBytes: Int,
                     _ chunk: (Data, Bool) async throws -> Void) async throws -> (nextOffset: Int, moreAudio: Bool) {
        let packetBytes = Recorder.bytesPerSecond / 10          // 100 ms (3,200 B) for live real-time & quiet-cut detection
        let catchUpBytes = packetBytes * 2                       // 200 ms (6,400 B) for paced 20x catch-up
        let alignedStart = max(0, startOffset - startOffset % 2)
        var offset = alignedStart
        let softLimit = softMaxBytes == Int.max ? Int.max : alignedStart + max(packetBytes, softMaxBytes - softMaxBytes % 2)
        let hardLimit = hardMaxBytes == Int.max ? Int.max : max(softLimit, alignedStart + max(packetBytes, hardMaxBytes - hardMaxBytes % 2))
        while true {
            try Task.checkCancellation()
            let (end, finalData) = lock.withLock { (finalByteCount, finalPCM) }
            let availableTotal = finalData?.count ?? recorder.byteCount
            let backlog = max(0, availableTotal - offset)
            let catchingUp = backlog > catchUpBytes && offset + catchUpBytes <= softLimit
            let stepBytes = catchingUp ? catchUpBytes : packetBytes
            let limit = min(offset + stepBytes, end ?? Int.max, hardLimit)
            let snapshot: (pcm: Data, nextByteOffset: Int)
            if let finalData {
                let base = finalData.startIndex
                let availableEnd = finalData.count - finalData.count % 2
                let boundedOffset = min(max(0, offset), availableEnd)
                let start = boundedOffset - boundedOffset % 2
                let boundedEnd = min(max(0, limit), availableEnd)
                let clampedEnd = max(start, boundedEnd - boundedEnd % 2)
                snapshot = (finalData.subdata(in: (base + start)..<(base + clampedEnd)), clampedEnd)
            } else {
                snapshot = recorder.pcmSnapshot(fromByteOffset: offset, endByteOffset: limit)
            }
            let recordingEnded = snapshot.nextByteOffset == end
            let reachedHard = !recordingEnded && snapshot.nextByteOffset >= hardLimit
            let reachedQuietSoft = !recordingEnded && snapshot.nextByteOffset >= softLimit
                && snapshot.pcm.count >= packetBytes && OnlineASR.pcmRMS(snapshot.pcm) < 0.015
            let segmentDone = recordingEnded || reachedHard || reachedQuietSoft
            // Keep one sample in reserve while live so the final packet carries audio,
            // even when the take ends exactly on a packet boundary.
            if segmentDone || (snapshot.pcm.count == stepBytes && availableTotal > limit) {
                try Task.checkCancellation()
                try await chunk(snapshot.pcm, segmentDone)
                offset = snapshot.nextByteOffset
                if segmentDone { return (offset, !recordingEnded) }
                // Pace catch-up bursts (10 ms per 200 ms frame = 20x real-time) so Doubao's
                // WebSocket never throttles/stalls on unpaced frame floods.
                if backlog > catchUpBytes {
                    try await Task.sleep(for: .milliseconds(10))
                }
            } else {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
    }
}

enum OnlineASR {
    enum Failure: LocalizedError {
        case missingKey, invalidWorkspace, invalidAudio, invalidResponse, timedOut
        case rejected(String)

        var errorDescription: String? {
            switch self {
            case .missingKey: return L10n.text("请先设置云端语音识别的 API Key。")
            case .invalidWorkspace: return L10n.text("百炼工作空间 ID 格式不正确。")
            case .invalidAudio: return L10n.text("云端语音识别需要 16 kHz 单声道 PCM 音频。")
            case .invalidResponse: return L10n.text("云端语音识别返回了无效响应。")
            case .timedOut: return L10n.text("云端语音识别超时。")
            case .rejected(let code): return L10n.text("云端语音识别请求失败（{0}）。", code)
            }
        }
    }

    private typealias Socket = URLSessionWebSocketTask

    /// Measure the provider's authenticated session startup without sending audio.
    static func testConnection(configuration: OnlineASRConfiguration) async throws -> Int {
        let start = ProcessInfo.processInfo.systemUptime
        switch configuration.provider {
        case .local:
            throw Failure.invalidResponse
        case .doubao:
            let request = try doubaoConnection(configuration)
            try await connect(request, duration: 0, responseTimeout: 8) { socket in
                let first = try await beginDoubao(socket, language: "auto", meeting: false, configuration: configuration)
                guard !first.last else { throw Failure.invalidResponse }
                socket.cancel(with: .normalClosure, reason: nil)
            }
        case .funASR:
            let request = try funASRConnection(configuration)
            try await connect(request, duration: 0, responseTimeout: 8) { socket in
                _ = try await beginFunASR(socket, language: "auto", meeting: false)
                socket.cancel(with: .normalClosure, reason: nil)
            }
        }
        return Int(((ProcessInfo.processInfo.systemUptime - start) * 1_000).rounded())
    }

    static func transcribe(wav: Data, language: String, configuration: OnlineASRConfiguration) async throws -> String {
        try await recognize(wav: wav, language: language, configuration: configuration, meeting: false).text
    }

    static func transcribeMeeting(wav: Data, configuration: OnlineASRConfiguration) async throws -> OnlineASRTranscript {
        try await recognize(wav: wav, language: "auto", configuration: configuration, meeting: true)
    }

    /// Rolling segment bounds for Doubao WebSocket sessions: short takes (< 2.5 min)
    /// stay on one socket, while 30–60 min takes roll cleanly at pauses every 2.5–3 min
    /// so a single WebSocket never hits Doubao's long-stream timeout (rejected-55000000).
    static let doubaoSegmentSoftBytes = 150 * Recorder.bytesPerSecond
    static let doubaoSegmentHardBytes = 180 * Recorder.bytesPerSecond

    static func pcmRMS(_ pcm: Data) -> Double {
        let samples = pcm.count / 2
        guard samples > 0 else { return 0 }
        var sumSquares = 0.0
        pcm.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: Int16.self)
            for i in 0..<samples {
                let v = Double(Int16(littleEndian: ptr[i])) / 32768.0
                sumSquares += v * v
            }
        }
        return (sumSquares / Double(samples)).squareRoot()
    }

    static func joinTranscriptSegments(_ parts: [String]) -> String {
        var out = ""
        for raw in parts {
            let part = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty else { continue }
            if !out.isEmpty, let left = out.last, let right = part.first,
               left.isASCII && (left.isLetter || left.isNumber),
               right.isASCII && (right.isLetter || right.isNumber) {
                out.append(" ")
            }
            out.append(part)
        }
        return out
    }

    /// Split a long offline PCM buffer into 2.5–3 minute segments, choosing the quietest
    /// 100 ms frame inside each `[softMaxBytes, hardMaxBytes]` window.
    /// Safely handles non-zero-based `Data` slices (such as `wav.dropFirst(44)`).
    static func splitDoubaoPCM(_ pcm: Data,
                               softMaxBytes: Int = doubaoSegmentSoftBytes,
                               hardMaxBytes: Int = doubaoSegmentHardBytes) -> [(offsetBytes: Int, pcm: Data)] {
        let base = pcm.startIndex
        let total = pcm.count - pcm.count % 2
        guard total > hardMaxBytes else { return [(0, Data(pcm[base..<(base + total)]))] }
        let frameBytes = Recorder.bytesPerSecond / 10
        var segments: [(Int, Data)] = []
        var start = 0
        while start < total {
            let remaining = total - start
            if remaining <= hardMaxBytes {
                segments.append((start, pcm.subdata(in: (base + start)..<(base + total))))
                break
            }
            let searchStart = start + max(frameBytes, softMaxBytes - softMaxBytes % 2)
            let searchEnd = min(total, start + max(frameBytes, hardMaxBytes - hardMaxBytes % 2))
            var bestSplit = searchEnd
            var bestRMS = Double.infinity
            var cursor = searchStart
            while cursor + frameBytes <= searchEnd {
                let rms = pcmRMS(pcm.subdata(in: (base + cursor)..<(base + cursor + frameBytes)))
                if rms < bestRMS {
                    bestRMS = rms
                    bestSplit = cursor + frameBytes
                }
                cursor += frameBytes
            }
            segments.append((start, pcm.subdata(in: (base + start)..<(base + bestSplit))))
            start = bestSplit
        }
        return segments
    }

    private static func shiftUtterances(_ utterances: [OnlineASRUtterance], offsetBytes: Int) -> [OnlineASRUtterance] {
        guard offsetBytes > 0, !utterances.isEmpty else { return utterances }
        let shiftMs = Int((Double(offsetBytes) / Double(Recorder.bytesPerSecond) * 1_000).rounded())
        return utterances.map { u in
            OnlineASRUtterance(
                startMilliseconds: u.startMilliseconds + shiftMs,
                endMilliseconds: u.endMilliseconds.map { $0 + shiftMs },
                speakerID: u.speakerID,
                text: u.text,
                words: u.words.map { OnlineASRWord(startMilliseconds: $0.startMilliseconds + shiftMs,
                                                   endMilliseconds: $0.endMilliseconds + shiftMs,
                                                   text: $0.text) }
            )
        }
    }

    static func transcribeLive(audio: DoubaoLiveAudio, maxSeconds: Int,
                               language: String, configuration: OnlineASRConfiguration) async throws -> OnlineASRTranscript {
        var offset = 0
        var texts: [String] = []
        var utterances: [OnlineASRUtterance] = []
        while true {
            try Task.checkCancellation()
            // Each rolled WebSocket session must carry a fresh X-Api-Request-Id / X-Api-Connect-Id.
            let request = try doubaoConnection(configuration)
            let segmentStart = offset
            var segmentEnd = segmentStart
            var moreAudio = false
            let segmentBudget = Double(min(maxSeconds, doubaoSegmentHardBytes / Recorder.bytesPerSecond + 10))
            let segment = try await connect(request, duration: segmentBudget,
                                            waitForEnd: { try await audio.waitForEndOfRecording() },
                                            responseTimeout: 45) { socket in
                try await recognizeDoubao(socket, language: language, meeting: false,
                                          configuration: configuration) { send in
                    let progress = try await audio.sendSegment(from: segmentStart,
                                                               softMaxBytes: doubaoSegmentSoftBytes,
                                                               hardMaxBytes: doubaoSegmentHardBytes,
                                                               send)
                    segmentEnd = progress.nextOffset
                    moreAudio = progress.moreAudio
                }
            }
            let trimmed = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { texts.append(trimmed) }
            utterances.append(contentsOf: shiftUtterances(segment.utterances, offsetBytes: segmentStart))
            offset = segmentEnd
            if !moreAudio { break }
            DiagnosticsLog.write("doubao.live-asr-roll", ["offsetBytes": String(offset)])
        }
        return OnlineASRTranscript(text: joinTranscriptSegments(texts), utterances: utterances)
    }

    /// A bounded second reading with the same ASR route and no vocabulary bias.
    static func replayDoubaoSpelling(wav: Data, language: String,
                                     configuration: OnlineASRConfiguration) async throws -> String {
        guard Wav.isCanonical(wav), wav.count > 44 else { throw Failure.invalidAudio }
        let request = try doubaoConnection(configuration)
        let pcm = wav.dropFirst(44)
        let neutral = OnlineASRConfiguration(provider: .doubao, apiKey: configuration.apiKey, workspaceID: "",
                                              doubaoSpeechSmoothing: false)
        return try await connect(request, duration: duration(pcm), responseTimeout: 1.5) { socket in
            try await recognizeDoubao(socket, language: language, meeting: false, configuration: neutral) { send in
                try await sendPCM(pcm, chunkBytes: 6_400, paceMilliseconds: 10, send: send)
            }.text
        }
    }

    /// Default retry delays between automatic ASR recovery attempts (test-overridable).
    static var defaultRetryDelaysMilliseconds: [UInt64] = [400, 800, 1_500, 2_500, 3_500]

    /// Retry temporary/network failures up to `maxRetries` times with brief backoff,
    /// failing fast when the OS reports the Mac is offline.
    static func retryRecording<T>(provider: OnlineASRProvider, initial: () async throws -> T,
                                  replay: () async throws -> T,
                                  maxRetries: Int = 5,
                                  retryDelaysMilliseconds: [UInt64]? = nil,
                                  onRetry: ((_ attempt: Int, _ total: Int, _ code: String) -> Void)? = nil,
                                  onFailure: (_ code: String, _ retrying: Bool) -> Void) async throws -> T {
        try Task.checkCancellation()
        let limit = max(0, maxRetries)
        let delays = retryDelaysMilliseconds ?? defaultRetryDelaysMilliseconds
        var attempt = 0
        while true {
            do {
                return try await (attempt == 0 ? initial() : replay())
            } catch {
                try Task.checkCancellation()
                var failure = recognitionFailure(error, provider: provider)
                if provider != .local && NetworkReachability.shared.isOffline && failure.kind == .temporary {
                    failure = (.temporary, "offline")
                }
                let retryable = failure.kind == .temporary || failure.kind == .rateLimited
                // When the OS explicitly reports no network, allow at most 2 quick rechecks before exiting.
                let effectiveLimit = failure.code == "offline" ? min(limit, 2) : limit
                let willRetry = retryable && attempt < effectiveLimit
                onFailure(failure.code, willRetry)
                guard willRetry else {
                    if failure.code == "offline" { throw URLError(.notConnectedToInternet) }
                    throw error
                }
                attempt += 1
                onRetry?(attempt, effectiveLimit, failure.code)
                if !delays.isEmpty {
                    let delayMs = delays[min(attempt - 1, delays.count - 1)]
                    if delayMs > 0 { try await Task.sleep(for: .milliseconds(delayMs)) }
                }
                try Task.checkCancellation()
            }
        }
    }

    static func recognitionFailure(_ error: Error, provider: OnlineASRProvider) -> (kind: RecognitionFailure, code: String) {
        if error is CancellationError { return (.cancelled, "cancelled") }
        if let failure = error as? Failure {
            switch failure {
            case .timedOut: return (.temporary, "timeout")
            case .missingKey: return (.configuration, "missing-key")
            case .invalidWorkspace: return (.configuration, "invalid-workspace")
            case .invalidAudio: return (.audio, "invalid-audio")
            case .invalidResponse: return (.unknown, "invalid-response")
            case .rejected(let status):
                if provider == .doubao {
                    switch status {
                    case "55000000", "55000001", "55000031", "55001010", "45000081":
                        return (.temporary, "rejected-" + status)
                    case "45000002", "45000151": return (.audio, "rejected-" + status)
                    default: break
                    }
                }
                if provider == .funASR {
                    switch status {
                    case "InternalAsrError", "InternalError", "InternalError.Timeout":
                        return (.temporary, status)
                    default: break
                    }
                }
                switch status {
                case "401", "403": return (.configuration, "authorization")
                case "429": return (.rateLimited, "rate-limit")
                case "500", "502", "503", "504": return (.temporary, "http-" + status)
                default: return (.unknown, Int(status).map { "rejected-" + String($0) } ?? "rejected")
                }
            }
        }
        if provider == .local, let error = error as? ServiceError {
            switch error {
            case .transport("cancelled"): return (.cancelled, "cancelled")
            case .transport: return (.temporary, "local-transport")
            case .http(let status, let code, _):
                switch code {
                case "speech-not-ready", "model-not-installed", "invalid-model", "speech-model-changed":
                    return (.configuration, code ?? "model-not-ready")
                case "model-failed", "model-load-failed", "model-timeout":
                    return (.temporary, code ?? "model-failed")
                case "invalid-audio", "audio-too-large", "payload-too-large":
                    return (.audio, code ?? "invalid-audio")
                default: break
                }
                switch status {
                case 401, 403: return (.configuration, "authorization")
                case 429: return (.rateLimited, "rate-limit")
                case 502, 503, 504: return (.temporary, "http-" + String(status))
                default: return (.unknown, "http-" + String(status))
                }
            default: return (.unknown, "local-error")
            }
        }
        if let code = (error as? URLError)?.code {
            switch code {
            case .timedOut: return (.temporary, "timeout")
            case .notConnectedToInternet:
                return (.temporary, "offline")
            case .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed,
                 .badServerResponse, .zeroByteResource, .badURL:
                return (.temporary, "connection")
            case .userAuthenticationRequired: return (.configuration, "authorization")
            case .cancelled: return (.cancelled, "cancelled")
            default: return (.unknown, "url" + String(code.rawValue))
            }
        }
        if let code = (error as? POSIXError)?.code {
            switch code {
            case .ETIMEDOUT: return (.temporary, "timeout")
            case .ECONNRESET, .ECONNABORTED, .ENOTCONN, .EPIPE: return (.temporary, "connection")
            default: return (.unknown, "posix-" + String(code.rawValue))
            }
        }
        return (.unknown, "other")
    }

    private static func recognize(wav: Data, language: String, configuration: OnlineASRConfiguration,
                                  meeting: Bool) async throws -> OnlineASRTranscript {
        guard configuration.provider != .local else { throw Failure.missingKey }
        _ = try validatedKey(configuration.apiKey)
        guard Wav.isCanonical(wav), wav.count > 44 else { throw Failure.invalidAudio }
        let pcm = wav.dropFirst(44)

        var result: OnlineASRTranscript
        switch configuration.provider {
        case .local:
            throw Failure.missingKey
        case .doubao:
            let segments = splitDoubaoPCM(pcm)
            if segments.count == 1 {
                let request = try doubaoConnection(configuration)
                result = try await connect(request, duration: duration(pcm)) { socket in
                    try await recognizeDoubao(socket, language: language, meeting: meeting,
                                              configuration: configuration) { send in
                        try await sendPCM(pcm, chunkBytes: 6_400, paceMilliseconds: 10, send: send)
                    }
                }
            } else {
                // Bounded 3-way parallel segmented replay for long (> 3 min) offline WAVs.
                // Each segment gets its own fresh X-Api-Request-Id / X-Api-Connect-Id.
                let concurrency = min(3, segments.count)
                var ordered = Array<OnlineASRTranscript?>(repeating: nil, count: segments.count)
                try await withThrowingTaskGroup(of: (Int, OnlineASRTranscript).self) { group in
                    var nextIndex = 0
                    for _ in 0..<concurrency {
                        let idx = nextIndex
                        nextIndex += 1
                        let seg = segments[idx]
                        let segRequest = try doubaoConnection(configuration)
                        group.addTask {
                            let part = try await connect(segRequest, duration: duration(seg.pcm)) { socket in
                                try await recognizeDoubao(socket, language: language, meeting: meeting,
                                                          configuration: configuration) { send in
                                    try await sendPCM(seg.pcm, chunkBytes: 6_400, paceMilliseconds: 10, send: send)
                                }
                            }
                            return (idx, part)
                        }
                    }
                    while let (idx, part) = try await group.next() {
                        ordered[idx] = part
                        if nextIndex < segments.count {
                            let next = nextIndex
                            nextIndex += 1
                            let seg = segments[next]
                            let segRequest = try doubaoConnection(configuration)
                            group.addTask {
                                let p = try await connect(segRequest, duration: duration(seg.pcm)) { socket in
                                    try await recognizeDoubao(socket, language: language, meeting: meeting,
                                                              configuration: configuration) { send in
                                        try await sendPCM(seg.pcm, chunkBytes: 6_400, paceMilliseconds: 10, send: send)
                                    }
                                }
                                return (next, p)
                            }
                        }
                    }
                }
                var texts: [String] = []
                var utterances: [OnlineASRUtterance] = []
                for (i, seg) in segments.enumerated() {
                    guard let part = ordered[i] else { continue }
                    let trimmed = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { texts.append(trimmed) }
                    utterances.append(contentsOf: shiftUtterances(part.utterances, offsetBytes: seg.offsetBytes))
                }
                result = OnlineASRTranscript(text: joinTranscriptSegments(texts), utterances: utterances)
            }
        case .funASR:
            let request = try funASRConnection(configuration)
            result = try await connect(request, duration: duration(pcm)) { socket in
                try await recognizeFunASR(socket, pcm: pcm, language: language, meeting: meeting)
            }
        }
        result.text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    private static func duration(_ pcm: Data) -> Double { Double(pcm.count) / 32_000 }

    private static func validatedKey(_ input: String) throws -> String {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else { throw Failure.missingKey }
        return key
    }

    private final class RaceState<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value, Error>?
        private var result: Result<Value, Error>?
        private var settled = false

        func install(_ continuation: CheckedContinuation<Value, Error>) -> Result<Value, Error>? {
            lock.withLock {
                if let result {
                    self.result = nil
                    return result
                }
                self.continuation = continuation
                return nil
            }
        }

        func finish(_ outcome: Result<Value, Error>) -> (didSettle: Bool, continuation: CheckedContinuation<Value, Error>?) {
            lock.withLock {
                guard !settled else { return (false, nil) }
                settled = true
                if let continuation {
                    self.continuation = nil
                    return (true, continuation)
                }
                result = outcome
                return (true, nil)
            }
        }
    }

    /// Race a WebSocket operation against a deadline or task cancellation without
    /// waiting for a wedged URLSessionWebSocketTask continuation to resume.
    static func race<Value: Sendable>(
        timeout: @escaping @Sendable () async throws -> Void,
        cancel: @escaping @Sendable () -> Void,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let state = RaceState<Value>()
        let finish: @Sendable (Result<Value, Error>) -> Void = { outcome in
            let transition = state.finish(outcome)
            guard transition.didSettle else { return }
            cancel()
            transition.continuation?.resume(with: outcome)
        }
        let workTask = Task {
            do { finish(.success(try await operation())) }
            catch { finish(.failure(error)) }
        }
        let timerTask = Task {
            do {
                try await timeout()
                finish(.failure(Failure.timedOut))
            } catch is CancellationError {
                return
            } catch {
                finish(.failure(error))
            }
        }
        defer {
            workTask.cancel()
            timerTask.cancel()
            cancel()
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let immediate = state.install(continuation) {
                    cancel()
                    continuation.resume(with: immediate)
                }
            }
        } onCancel: {
            workTask.cancel()
            timerTask.cancel()
            finish(.failure(CancellationError()))
        }
    }

    private static func connect<Value: Sendable>(_ request: URLRequest, duration: Double,
                                                 waitForEnd: (@Sendable () async throws -> Void)? = nil,
                                                 responseTimeout: TimeInterval = 30,
                                                 run: @escaping @Sendable (Socket) async throws -> Value) async throws -> Value {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = min(20, responseTimeout)
        configuration.timeoutIntervalForResource = duration + responseTimeout
        let session = URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 4 * 1024 * 1024
        let abort: @Sendable () -> Void = {
            socket.cancel()
            session.invalidateAndCancel()
        }
        defer { abort() }
        try Task.checkCancellation()
        socket.resume()
        return try await race(timeout: {
            if let waitForEnd {
                try await waitForEnd()
                try Task.checkCancellation()
            }
            try await Task.sleep(for: .seconds(waitForEnd == nil ? duration + responseTimeout : responseTimeout))
        }, cancel: abort) {
            do { return try await run(socket) }
            catch {
                if let status = (socket.response as? HTTPURLResponse)?.statusCode, status >= 400 {
                    throw Failure.rejected(String(status))
                }
                if (error as? URLError)?.code == .timedOut { throw Failure.timedOut }
                throw error
            }
        }
    }

    /// Both protocols send audio while the server can be producing recognition results.
    private static func exchange(_ socket: Socket,
                                 send: @escaping @Sendable () async throws -> Void,
                                 receive: @escaping @Sendable () async throws -> OnlineASRTranscript) async throws -> OnlineASRTranscript {
        try await withThrowingTaskGroup(of: OnlineASRTranscript?.self) { group in
            group.addTask { try await send(); return nil }
            group.addTask { try await receive() }
            defer {
                group.cancelAll()
                socket.cancel(with: .normalClosure, reason: nil)
                socket.cancel()
            }
            while let response = try await group.next() {
                if let result = response { return result }
            }
            throw Failure.invalidResponse
        }
    }

    /// Send an already-recorded PCM buffer. Doubao accepts 200 ms frames at 20x
    /// real-time on replay/retry so a 3.5-minute retry takes ~11s instead of 217s.
    private static func sendPCM(_ pcm: Data, chunkBytes: Int = 3_200, paceMilliseconds: Int = 100,
                                send: (Data, Bool) async throws -> Void) async throws {
        var offset = pcm.startIndex
        while offset < pcm.endIndex {
            try Task.checkCancellation()
            let end = min(offset + chunkBytes, pcm.endIndex)
            try await send(pcm.subdata(in: offset..<end), end == pcm.endIndex)
            offset = end
            if offset < pcm.endIndex, paceMilliseconds > 0 {
                try await Task.sleep(for: .milliseconds(paceMilliseconds))
            }
        }
    }

    private static func json(_ value: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: value)
    }

    private static func receiveData(_ socket: Socket) async throws -> Data {
        switch try await socket.receive() {
        case .string(let text): return Data(text.utf8)
        case .data(let data): return data
        @unknown default: throw Failure.invalidResponse
        }
    }

    // MARK: Doubao ASR 2.0

    private static func doubaoConnection(_ configuration: OnlineASRConfiguration) throws -> URLRequest {
        guard configuration.provider == .doubao else { throw Failure.missingKey }
        let key = try validatedKey(configuration.apiKey)
        // This endpoint accepts PCM throughout capture and preserves language selection,
        // hotwords and smoothing when returning the finalized text.
        var request = URLRequest(url: URL(string: "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_nostream")!)
        let requestID = UUID().uuidString
        request.setValue(key, forHTTPHeaderField: "X-Api-Key")
        request.setValue("volc.seedasr.sauc.duration", forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(requestID, forHTTPHeaderField: "X-Api-Request-Id")
        request.setValue(requestID, forHTTPHeaderField: "X-Api-Connect-Id")
        request.setValue("-1", forHTTPHeaderField: "X-Api-Sequence")
        return request
    }

    static func doubaoRequest(language: String, meeting: Bool, speechSmoothing: Bool, hotwords: String = "",
                              tables: DoubaoVocabularyTables = .init(), includeWordTimings: Bool = false,
                              sceneContext: String = "") -> [String: Any] {
        var audio: [String: Any] = ["format": "pcm", "codec": "raw", "rate": 16_000, "bits": 16, "channel": 1]
        let locales = ["zh": "zh-CN", "en": "en-US", "yue": "yue-CN", "ja": "ja-JP", "ko": "ko-KR"]
        if let locale = locales[language] { audio["language"] = locale }
        var options: [String: Any] = [
            "model_name": "bigmodel", "enable_itn": true, "enable_punc": true,
            "enable_ddc": speechSmoothing && ["auto", "zh", "en"].contains(language),
            "result_type": "full"
        ]
        let words = Vocabulary.hotwords(from: hotwords).prefix(5_000)
        var corpus: [String: String] = [:]
        var contextFields: [String: Any] = [:]
        if !words.isEmpty { contextFields["hotwords"] = words.map { ["word": $0] } }
        let scene = sceneContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !scene.isEmpty {
            contextFields["context_type"] = "dialog_ctx"
            contextFields["context_data"] = [["text": scene]]
        }
        if !contextFields.isEmpty, let context = try? json(contextFields) {
            corpus["context"] = String(decoding: context, as: UTF8.self)
        }
        let boostID = tables.hotwords.trimmingCharacters(in: .whitespacesAndNewlines)
        let correctID = tables.replacements.trimmingCharacters(in: .whitespacesAndNewlines)
        if !boostID.isEmpty { corpus["boosting_table_id"] = boostID }
        if !correctID.isEmpty { corpus["correct_table_id"] = correctID }
        if !corpus.isEmpty { options["corpus"] = corpus }
        if meeting || includeWordTimings { options["show_utterances"] = true }
        if meeting { options["enable_speaker_info"] = true }
        return ["audio": audio, "request": options]
    }

    private static func beginDoubao(_ socket: Socket, language: String, meeting: Bool,
                                    configuration: OnlineASRConfiguration) async throws -> (result: DoubaoEnvelope.Result?, last: Bool) {
        let request = doubaoRequest(language: language, meeting: meeting,
                                    speechSmoothing: configuration.doubaoSpeechSmoothing, hotwords: configuration.doubaoHotwords,
                                    tables: configuration.doubaoTables, includeWordTimings: configuration.includeWordTimings,
                                    sceneContext: configuration.doubaoASRContext)
        try await socket.send(.data(doubaoFrame(type: 0x10, serialization: 0x10,
                                               payload: json(request))))
        return try await doubaoResult(socket)
    }

    private static func recognizeDoubao(_ socket: Socket, language: String, meeting: Bool,
                                        configuration: OnlineASRConfiguration,
                                        sendAudio: @escaping @Sendable ((Data, Bool) async throws -> Void) async throws -> Void) async throws -> OnlineASRTranscript {
        let first = try await beginDoubao(socket, language: language, meeting: meeting, configuration: configuration)
        let initial = first.result?.transcript ?? OnlineASRTranscript(text: "")
        if first.last { return initial }

        return try await exchange(socket, send: {
            try await sendAudio { chunk, last in
                try await socket.send(.data(doubaoFrame(type: last ? 0x22 : 0x20, serialization: 0, payload: chunk)))
            }
        }, receive: {
            var transcript = initial
            while true {
                let response = try await doubaoResult(socket)
                if let result = response.result, result.text != nil || (meeting && result.utterances?.isEmpty == false) {
                    let next = (meeting || configuration.includeWordTimings)
                        ? result.transcript : OnlineASRTranscript(text: result.text ?? "")
                    if next.text != transcript.text || !next.utterances.isEmpty { transcript = next }
                }
                if response.last { return transcript }
            }
        })
    }

    private static func doubaoFrame(type: UInt8, serialization: UInt8, payload: Data) -> Data {
        // Version 1, four-byte header, no compression. The server responds with the same compression setting.
        var frame = Data([0x11, type, serialization, 0])
        var count = UInt32(payload.count).bigEndian
        Swift.withUnsafeBytes(of: &count) { frame.append(contentsOf: $0) }
        frame.append(payload)
        return frame
    }

    private static func doubaoResult(_ socket: Socket) async throws -> (result: DoubaoEnvelope.Result?, last: Bool) {
        let frame = try await receiveData(socket)
        guard frame.count >= 8, frame[0] >> 4 == 1 else { throw Failure.invalidResponse }
        let headerSize = Int(frame[0] & 0x0f) * 4
        let type = frame[1] >> 4
        let flags = frame[1] & 0x0f
        guard headerSize >= 4, headerSize <= frame.count - 4 else { throw Failure.invalidResponse }
        if type == 0x0f { throw Failure.rejected(String(bigEndian32(frame, at: headerSize))) }
        guard type == 0x09, frame[2] & 0x0f == 0 else { throw Failure.invalidResponse }
        let sizeOffset = headerSize + (flags & 1 != 0 ? 4 : 0)
        guard sizeOffset <= frame.count - 4 else { throw Failure.invalidResponse }
        let size = Int(bigEndian32(frame, at: sizeOffset))
        let start = sizeOffset + 4
        guard size == frame.count - start else { throw Failure.invalidResponse }
        let last = flags & 2 != 0
        if size == 0 { return (nil, last) }
        let response = try JSONDecoder().decode(DoubaoEnvelope.self,
                                                from: frame.subdata(in: (frame.startIndex + start)..<frame.endIndex))
        return (response.result, last)
    }

    private static func bigEndian32(_ data: Data, at offset: Int) -> UInt32 {
        data[offset..<(offset + 4)].reduce(0) { ($0 << 8) | UInt32($1) }
    }

    struct DoubaoEnvelope: Decodable {
        struct Result: Decodable {
            struct Utterance: Decodable {
                struct Additions: Decodable {
                    let speakerID: String?
                    enum CodingKeys: String, CodingKey { case speakerID = "speaker_id" }

                    init(from decoder: Decoder) throws {
                        let values = try decoder.container(keyedBy: CodingKeys.self)
                        speakerID = (try? values.decode(String.self, forKey: .speakerID))
                            ?? (try? values.decode(Int.self, forKey: .speakerID)).map(String.init)
                    }
                }
                let start: Int?
                let end: Int?
                let text: String?
                let additions: Additions?
                let words: [OnlineASRWord]?
                enum CodingKeys: String, CodingKey {
                    case start = "start_time", end = "end_time", text, additions, words
                }
                init(from decoder: Decoder) throws {
                    let values = try decoder.container(keyedBy: CodingKeys.self)
                    start = try? values.decode(Int.self, forKey: .start)
                    end = try? values.decode(Int.self, forKey: .end)
                    text = try? values.decode(String.self, forKey: .text)
                    additions = try? values.decode(Additions.self, forKey: .additions)
                    words = try? values.decode([OnlineASRWord].self, forKey: .words)
                }
                var timed: OnlineASRUtterance? {
                    guard let start, let text else { return nil }
                    return OnlineASRUtterance(startMilliseconds: start, endMilliseconds: end,
                                              speakerID: additions?.speakerID, text: text, words: words ?? [])
                }
            }
            let text: String?
            let utterances: [Utterance]?
            enum CodingKeys: String, CodingKey { case text, utterances }

            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                text = try values.decodeIfPresent(String.self, forKey: .text)
                utterances = try? values.decode([Utterance].self, forKey: .utterances)
            }

            var transcript: OnlineASRTranscript {
                let turns = utterances ?? []
                let spans = turns.compactMap(\.timed)
                return OnlineASRTranscript(text: text ?? spans.map(\.text).joined(separator: "\n"),
                                           utterances: spans.count == turns.count ? spans : [])
            }
        }
        let result: Result?
    }

    // MARK: Alibaba Cloud Fun-ASR Realtime

    private static func funASRConnection(_ configuration: OnlineASRConfiguration) throws -> URLRequest {
        let key = try validatedKey(configuration.apiKey)
        let workspace = configuration.workspaceID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let host: String
        if workspace.isEmpty {
            host = "dashscope.aliyuncs.com"
        } else {
            guard workspace.range(of: #"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"#, options: .regularExpression) != nil
            else { throw Failure.invalidWorkspace }
            host = workspace + ".cn-beijing.maas.aliyuncs.com"
        }
        var request = URLRequest(url: URL(string: "wss://\(host)/api-ws/v1/inference")!)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        return request
    }

    private static func beginFunASR(_ socket: Socket, language: String, meeting: Bool) async throws -> String {
        let id = UUID().uuidString.lowercased()
        var parameters: [String: Any] = ["format": "pcm", "sample_rate": 16_000, "disfluency_removal_enabled": true]
        if meeting { parameters["heartbeat"] = true }
        switch language {
        case "zh", "en", "ja", "ko": parameters["language_hints"] = [language]
        case "yue": parameters["language_hints"] = ["zh"]
        default: break
        }
        let start = try funASRCommand("run-task", id: id, payload: [
            "task_group": "audio", "task": "asr", "function": "recognition", "model": "fun-asr-realtime",
            "parameters": parameters, "input": [String: Any]()
        ])
        try await socket.send(start)
        let started = try await funASREvent(socket, id: id)
        guard started.header.event == "task-started" else { throw Failure.invalidResponse }
        return id
    }

    private static func recognizeFunASR(_ socket: Socket, pcm: Data, language: String,
                                       meeting: Bool) async throws -> OnlineASRTranscript {
        let id = try await beginFunASR(socket, language: language, meeting: meeting)
        let finish = try funASRCommand("finish-task", id: id, payload: ["input": [String: Any]()])
        return try await exchange(socket, send: {
            try await sendPCM(pcm) { chunk, _ in try await socket.send(.data(chunk)) }
            try await socket.send(finish)
        }, receive: {
            var sentences: [Int: (text: String, start: Int?, end: Int?)] = [:]
            while true {
                let message = try await funASREvent(socket, id: id)
                switch message.header.event {
                case "result-generated":
                    if let sentence = message.payload?.output?.sentence,
                       sentence.heartbeat != true, sentence.sentenceEnd ?? (sentence.endTime != nil),
                       let position = sentence.sentenceID ?? sentence.beginTime,
                       let text = sentence.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                        sentences[position] = (text, sentence.beginTime, sentence.endTime)
                    }
                case "task-finished":
                    let ordered = sentences.keys.sorted().compactMap { sentences[$0] }
                    let text = ordered.reduce(into: "") { text, sentence in
                        if text.last?.isASCII == true && sentence.text.first?.isASCII == true { text += " " }
                        text += sentence.text
                    }
                    let utterances: [OnlineASRUtterance] = meeting ? ordered.compactMap { sentence in
                        guard let start = sentence.start else { return nil }
                        return OnlineASRUtterance(startMilliseconds: start, endMilliseconds: sentence.end,
                                                  speakerID: nil, text: sentence.text)
                    } : []
                    return OnlineASRTranscript(text: text, utterances: utterances.count == ordered.count ? utterances : [])
                default: continue
                }
            }
        })
    }

    private static func funASRCommand(_ action: String, id: String, payload: [String: Any]) throws -> Socket.Message {
        let body = try json(["header": ["action": action, "task_id": id, "streaming": "duplex"], "payload": payload])
        return .string(String(decoding: body, as: UTF8.self))
    }

    private static func funASREvent(_ socket: Socket, id: String) async throws -> FunASREnvelope {
        let event = try JSONDecoder().decode(FunASREnvelope.self, from: await receiveData(socket))
        guard event.header.taskID.caseInsensitiveCompare(id) == .orderedSame else { throw Failure.invalidResponse }
        if event.header.event == "task-failed" {
            let code = event.header.errorCode ?? "ASR_ERROR"
            let safeCode = code.range(of: #"^[A-Za-z0-9_.-]{1,48}$"#, options: .regularExpression) != nil
            throw Failure.rejected(safeCode ? code : "ASR_ERROR")
        }
        return event
    }

    private struct FunASREnvelope: Decodable {
        struct Header: Decodable {
            let taskID: String
            let event: String
            let errorCode: String?

            enum CodingKeys: String, CodingKey {
                case taskID = "task_id", event, errorCode = "error_code"
            }
        }

        struct Payload: Decodable {
            struct Output: Decodable {
                struct Sentence: Decodable {
                    let beginTime: Int?
                    let endTime: Int?
                    let sentenceID: Int?
                    let sentenceEnd: Bool?
                    let heartbeat: Bool?
                    let text: String?

                    enum CodingKeys: String, CodingKey {
                        case beginTime = "begin_time", endTime = "end_time"
                        case sentenceID = "sentence_id", sentenceEnd = "sentence_end", heartbeat, text
                    }
                }
                let sentence: Sentence?
            }
            let output: Output?
        }

        let header: Header
        let payload: Payload?
    }
}
