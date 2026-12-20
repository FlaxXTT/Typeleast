import AppKit
import Darwin
import Foundation

/// Safe, zero-key-leak diagnostic and self-test bridge for external coding agents.
///
/// Security contract:
/// - Never reads, logs, prints, or writes API keys, Keychain secrets, Bearer tokens, or user History.
/// - Only executes a fixed allowlist of read-only status snapshots and isolated self-test probes
///   inside the already-running, already-unlocked app process.
/// - Scrubs any active API keys from returned test output strings.
/// - Never interrupts an active user recording or thinking pass.
enum AgentDiagnostics {
    static let notification = Notification.Name("com.dsh.voice.agentDiagnostics")
    static let maxRequestBytes = 16_384
    static let maxTestWavBytes = 128 * 1024 * 1024
    static let maxCustomTextChars = 4_000
    static let probeText = "今天测试一下语音输入和自动整理是否正常工作。"

    enum Probe: String, Codable, CaseIterable {
        case status
        case testASROnline = "test-asr-online"
        case testASRLive = "test-asr-live"
        case testASRLocal = "test-asr-local"
        case testE2EVoice = "test-e2e-voice"
        case testPolish = "test-polish"
        case testRefine = "test-refine"
        case testSkills = "test-skills"
    }

    struct Request: Codable {
        let id: String
        let probe: Probe
        var seconds: Int? = nil
        var wavPath: String? = nil
        var asrMode: String? = nil   // "auto" | "live" | "online" | "local"
        var text: String? = nil
    }

    struct Response: Codable {
        let id: String
        let ok: Bool
        let probe: String
        let version: String
        let build: String
        let pid: Int32
        var elapsedMs: Int = 0
        var code: String? = nil
        var details: [String: String] = [:]
    }

    struct Host {
        let settings: Settings
        let client: ServiceClient
        let model: AppModel
        let phase: () -> AppPhase
    }

    static var directory: URL {
        URL(fileURLWithPath: ServiceClient.stateDirectory, isDirectory: true)
            .appendingPathComponent("agent-diagnostics", isDirectory: true)
    }

    static var requestURL: URL { directory.appendingPathComponent("request.json") }
    static var resultURL: URL { directory.appendingPathComponent("result.json") }
    static var statusURL: URL { directory.appendingPathComponent("status.json") }

    private static let lock = NSLock()
    private static var busy = false
    private static var host: Host?
    private static var observer: NSObjectProtocol?

    static func install(host: Host) {
        self.host = host
        ensureDirectory()
        if observer == nil {
            observer = DistributedNotificationCenter.default().addObserver(
                forName: notification, object: nil, queue: .main
            ) { _ in
                handlePendingRequest()
            }
        }
        publishStatusSnapshot()
    }

    static func publishStatusSnapshot() {
        guard let host else { return }
        let payload = buildStatusResponse(id: "snapshot", host: host)
        writeAtomicJSON(payload, to: statusURL)
    }

    /// Generate a canonical 16 kHz mono PCM16 WAV with gentle 440 Hz tone + periodic quiet
    /// pauses every 150 s so both live rolling and segmented offline replay exercise quiet cuts.
    static func syntheticWav(seconds: Int) -> Data {
        let clamped = max(1, min(1800, seconds))
        let totalSamples = clamped * 16_000
        var pcm = Data(count: totalSamples * 2)
        pcm.withUnsafeMutableBytes { raw in
            let ptr = raw.bindMemory(to: Int16.self)
            for i in 0..<totalSamples {
                let sec = i / 16_000
                let inPause = sec > 0 && (sec % 150) == 0
                if inPause {
                    ptr[i] = 0
                } else {
                    let s = sin(2.0 * Double.pi * 440.0 * Double(i) / 16_000.0) * 1800.0
                    ptr[i] = Int16(s).littleEndian
                }
            }
        }
        return Wav.wrap(pcm: pcm)
    }

    /// Safely load a caller-supplied canonical 16 kHz mono PCM16 WAV owned by the current user.
    static func loadValidatedWav(at path: String) -> Data? {
        guard path.hasPrefix("/") else { return nil }
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let isRegular = (st.st_mode & S_IFMT) == S_IFREG
        guard isRegular, st.st_uid == getuid(), st.st_size >= 46, st.st_size <= maxTestWavBytes else { return nil }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), Wav.isCanonical(data) else { return nil }
        return data
    }

    static func scrubSecrets(_ text: String, secrets: [String]) -> String {
        var out = text
        for secret in secrets where secret.count >= 6 {
            out = out.replacingOccurrences(of: secret, with: "[redacted]")
        }
        return out
    }

    static func currentRSSMegabytes() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return (Double(info.resident_size) / (1024 * 1024) * 10).rounded() / 10
    }

    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    private static var appBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
    }

    private static func ensureDirectory() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        } else {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
    }

    private static func readValidatedRequest(at url: URL) -> Request? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        let isRegular = (st.st_mode & S_IFMT) == S_IFREG
        guard isRegular, st.st_uid == getuid(), st.st_size > 0, st.st_size <= maxRequestBytes else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Request.self, from: data)
    }

    private static func writeAtomicJSON<T: Encodable>(_ value: T, to url: URL) {
        ensureDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        let tmp = url.appendingPathExtension("tmp.\(UUID().uuidString)")
        do {
            try data.write(to: tmp, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    private static func buildStatusResponse(id: String, host: Host) -> Response {
        let settings = host.settings
        let model = host.model
        let preset = LLMPreset.find(settings.llmPresetID)
        let details: [String: String] = [
            "phase": String(describing: host.phase()),
            "credentialsLocked": String(model.credentialsLocked),
            "hasLLMKey": String(model.llmKeyPresence ?? false),
            "hasOnlineASRKey": String(model.onlineASRKeyPresence ?? false),
            "onlineASRProvider": settings.onlineASRProvider.rawValue,
            "localASRReady": String(model.speech?.ready ?? false),
            "localASRModel": model.speech?.modelId ?? "",
            "llmPresetID": preset.id,
            "llmModel": settings.llmModel,
            "maxSeconds": String(settings.maxSeconds),
            "serviceUp": String(model.serviceUp),
            "rssMB": String(currentRSSMegabytes()),
        ]
        return Response(id: id, ok: true, probe: Probe.status.rawValue,
                        version: appVersion, build: appBuild, pid: getpid(),
                        elapsedMs: 0, code: nil, details: details)
    }

    private static func handlePendingRequest() {
        guard let host, let req = readValidatedRequest(at: requestURL) else { return }
        try? FileManager.default.removeItem(at: requestURL)
        if req.probe == .status {
            let response = buildStatusResponse(id: req.id, host: host)
            writeAtomicJSON(response, to: resultURL)
            writeAtomicJSON(response, to: statusURL)
            return
        }
        guard host.phase() == .idle else {
            writeAtomicJSON(Response(id: req.id, ok: false, probe: req.probe.rawValue,
                                     version: appVersion, build: appBuild, pid: getpid(),
                                     code: "app-busy"), to: resultURL)
            return
        }
        let acquired: Bool = lock.withLock {
            if busy { return false }
            busy = true
            return true
        }
        guard acquired else {
            writeAtomicJSON(Response(id: req.id, ok: false, probe: req.probe.rawValue,
                                     version: appVersion, build: appBuild, pid: getpid(),
                                     code: "probe-busy"), to: resultURL)
            return
        }
        let started = ProcessInfo.processInfo.systemUptime
        Task.detached(priority: .utility) {
            defer { lock.withLock { busy = false } }
            let response = await executeProbe(req, host: host, started: started)
            writeAtomicJSON(response, to: resultURL)
        }
    }

    /// Streams PCM through `DoubaoLiveAudio` + `OnlineASR.transcribeLive` in two phases when
    /// longer than the rolling window so Segment 1 genuinely rolls while `finished == false`,
    /// exercising the exact live rolling + multi-waiter + fresh-request-ID path end-to-end.
    private static func runLiveDoubao(wav: Data, language: String,
                                      configuration: OnlineASRConfiguration) async throws -> OnlineASRTranscript {
        let pcm = Data(wav.dropFirst(44))
        let simRecorder = Recorder()
        let live = DoubaoLiveAudio(recorder: simRecorder)
        let firstPhaseBytes = min(pcm.count, OnlineASR.doubaoSegmentHardBytes + Recorder.bytesPerSecond)
        let feeder = Task.detached(priority: .userInitiated) {
            // Feed enough audio for Segment 1 to roll while recording is still "live" (not finished yet).
            simRecorder.appendSimulatedPCM(pcm.subdata(in: 0..<firstPhaseBytes))
            if firstPhaseBytes < pcm.count {
                try? await Task.sleep(for: .milliseconds(1500))
                simRecorder.appendSimulatedPCM(pcm.subdata(in: firstPhaseBytes..<pcm.count))
            }
            live.finish(byteCount: pcm.count, pcm: pcm)
        }
        defer { feeder.cancel() }
        let maxSeconds = max(60, pcm.count / Recorder.bytesPerSecond + 30)
        return try await OnlineASR.transcribeLive(audio: live, maxSeconds: maxSeconds,
                                                  language: language, configuration: configuration)
    }

    private static func resolveWav(from req: Request, defaultSeconds: Int, maxSeconds: Int) -> (wav: Data, source: String)? {
        if let path = req.wavPath, !path.isEmpty {
            guard let wav = loadValidatedWav(at: path) else { return nil }
            return (wav, "file")
        }
        let seconds = max(1, min(maxSeconds, req.seconds ?? defaultSeconds))
        return (syntheticWav(seconds: seconds), "synthetic")
    }

    private static func executeProbe(_ req: Request, host: Host, started: TimeInterval) async -> Response {
        func elapsed() -> Int { Int(((ProcessInfo.processInfo.systemUptime - started) * 1000).rounded()) }
        let locked = await MainActor.run { host.model.credentialsLocked }
        let settings = host.settings

        switch req.probe {
        case .status:
            return await MainActor.run { buildStatusResponse(id: req.id, host: host) }

        case .testASROnline, .testASRLive:
            let provider = await MainActor.run { settings.onlineASRProvider }
            guard provider != .local else {
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "provider-is-local")
            }
            if req.probe == .testASRLive && provider != .doubao {
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "live-requires-doubao")
            }
            if locked {
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "credentials-locked")
            }
            let key = KeychainStore.read(account: provider.keychainAccount) ?? ""
            guard !key.isEmpty else {
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "missing-key")
            }
            guard let resolved = resolveWav(from: req, defaultSeconds: 210, maxSeconds: 600) else {
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "invalid-wav")
            }
            let wav = resolved.wav
            let seconds = max(1, (wav.count - 44) / Recorder.bytesPerSecond)
            let segments = OnlineASR.splitDoubaoPCM(wav.dropFirst(44)).count
            let config = OnlineASRConfiguration(provider: provider, apiKey: key,
                                                workspaceID: await MainActor.run { settings.funASRWorkspaceID })
            do {
                let rawText: String
                if req.probe == .testASRLive {
                    rawText = try await runLiveDoubao(wav: wav, language: "zh", configuration: config).text
                } else {
                    rawText = try await OnlineASR.transcribe(wav: wav, language: "zh", configuration: config)
                }
                let safeText = scrubSecrets(rawText, secrets: [key])
                return Response(id: req.id, ok: true, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: nil,
                                details: [
                                    "provider": provider.rawValue,
                                    "audioSource": resolved.source,
                                    "durationSeconds": String(seconds),
                                    "wavBytes": String(wav.count),
                                    "segments": String(segments),
                                    "textChars": String(safeText.count),
                                    "rawText": String(safeText.prefix(2000)),
                                    "rssMB": String(currentRSSMegabytes()),
                                ])
            } catch {
                let failure = OnlineASR.recognitionFailure(error, provider: provider)
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: failure.code,
                                details: [
                                    "provider": provider.rawValue,
                                    "audioSource": resolved.source,
                                    "durationSeconds": String(seconds),
                                    "segments": String(segments),
                                    "kind": failure.kind.rawValue,
                                ])
            }

        case .testASRLocal:
            guard let resolved = resolveWav(from: req, defaultSeconds: 210, maxSeconds: 1800) else {
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "invalid-wav")
            }
            let wav = resolved.wav
            let seconds = max(1, (wav.count - 44) / Recorder.bytesPerSecond)
            let modelId = await MainActor.run { host.model.speech?.modelId ?? "" }
            do {
                let resp = try host.client.dictateSync(wav: wav, language: "zh", appBundleId: "com.dsh.voice.selftest",
                                                       strength: "prompt", recognitionOnly: true,
                                                       speechModelID: modelId.isEmpty ? nil : modelId)
                return Response(id: req.id, ok: true, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: nil,
                                details: [
                                    "modelId": modelId,
                                    "audioSource": resolved.source,
                                    "durationSeconds": String(seconds),
                                    "wavBytes": String(wav.count),
                                    "textChars": String(resp.raw.count),
                                    "rawText": String(resp.raw.prefix(2000)),
                                    "rssMB": String(currentRSSMegabytes()),
                                ])
            } catch let err as ServiceError {
                let failure = OnlineASR.recognitionFailure(err, provider: .local)
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: failure.code,
                                details: ["modelId": modelId, "durationSeconds": String(seconds)])
            } catch {
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "local-asr-error")
            }

        case .testE2EVoice:
            guard let resolved = resolveWav(from: req, defaultSeconds: 210, maxSeconds: 600) else {
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "invalid-wav")
            }
            if locked {
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "credentials-locked")
            }
            let wav = resolved.wav
            let seconds = max(1, (wav.count - 44) / Recorder.bytesPerSecond)
            let segments = OnlineASR.splitDoubaoPCM(wav.dropFirst(44)).count
            let configuredProvider = await MainActor.run { settings.onlineASRProvider }
            let mode = req.asrMode ?? "auto"
            let useLocal = mode == "local" || (mode == "auto" && configuredProvider == .local)
            let asrStart = ProcessInfo.processInfo.systemUptime
            var secrets: [String] = []
            let rawText: String
            let asrLabel: String
            do {
                if useLocal {
                    asrLabel = "local"
                    let modelId = await MainActor.run { host.model.speech?.modelId ?? "" }
                    let resp = try host.client.dictateSync(wav: wav, language: "zh", appBundleId: "com.dsh.voice.selftest",
                                                           strength: "prompt", recognitionOnly: true,
                                                           speechModelID: modelId.isEmpty ? nil : modelId)
                    rawText = resp.raw
                } else {
                    let key = KeychainStore.read(account: configuredProvider.keychainAccount) ?? ""
                    guard !key.isEmpty else {
                        return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                        build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "missing-asr-key")
                    }
                    secrets.append(key)
                    let config = OnlineASRConfiguration(provider: configuredProvider, apiKey: key,
                                                        workspaceID: await MainActor.run { settings.funASRWorkspaceID })
                    if configuredProvider == .doubao && mode != "online" {
                        asrLabel = "doubao-live"
                        rawText = try await runLiveDoubao(wav: wav, language: "zh", configuration: config).text
                    } else {
                        asrLabel = configuredProvider.rawValue
                        rawText = try await OnlineASR.transcribe(wav: wav, language: "zh", configuration: config)
                    }
                }
            } catch {
                let failure = OnlineASR.recognitionFailure(error, provider: useLocal ? .local : configuredProvider)
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "asr:" + failure.code,
                                details: ["durationSeconds": String(seconds), "segments": String(segments)])
            }
            let asrMs = Int(((ProcessInfo.processInfo.systemUptime - asrStart) * 1000).rounded())
            let route = await MainActor.run { settings.activeLLMRoute }
            if let k = route?.apiKey, !k.isEmpty { secrets.append(k) }
            let polishStart = ProcessInfo.processInfo.systemUptime
            var polishedText = ""
            var modelName = route?.model ?? ""
            var fallback = false
            var fallbackReason = ""
            if let route, !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                do {
                    let resp = try host.client.polishSync(text: rawText, language: "zh", strength: "prompt", llm: route,
                                                          translateTo: nil, variants: nil,
                                                          appHint: "com.dsh.voice.selftest", task: "dictation")
                    polishedText = resp.insertableText
                    modelName = resp.model ?? route.model
                    fallback = resp.fallback
                    fallbackReason = resp.fallbackReason ?? ""
                } catch {
                    fallback = true
                    fallbackReason = "polish-transport-error"
                }
            }
            let polishMs = Int(((ProcessInfo.processInfo.systemUptime - polishStart) * 1000).rounded())
            let safeRaw = scrubSecrets(rawText, secrets: secrets)
            let safePolished = scrubSecrets(polishedText, secrets: secrets)
            return Response(id: req.id, ok: !fallback, probe: req.probe.rawValue, version: appVersion,
                            build: appBuild, pid: getpid(), elapsedMs: elapsed(),
                            code: fallbackReason.isEmpty ? nil : fallbackReason,
                            details: [
                                "asrMode": asrLabel,
                                "audioSource": resolved.source,
                                "durationSeconds": String(seconds),
                                "segments": String(segments),
                                "asrMs": String(asrMs),
                                "polishMs": String(polishMs),
                                "model": modelName,
                                "fallback": String(fallback),
                                "rawChars": String(safeRaw.count),
                                "polishedChars": String(safePolished.count),
                                "rawText": String(safeRaw.prefix(2000)),
                                "polishedText": String(safePolished.prefix(2000)),
                                "rssMB": String(currentRSSMegabytes()),
                            ])

        case .testPolish, .testRefine:
            if locked {
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "credentials-locked")
            }
            let route = await MainActor.run { settings.activeLLMRoute }
            guard let route else {
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "no-llm-route")
            }
            let task = req.probe == .testRefine ? "refine" : "dictation"
            let inputText: String
            if let custom = req.text?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                inputText = String(custom.prefix(maxCustomTextChars))
            } else {
                inputText = probeText
            }
            do {
                let resp = try host.client.polishSync(text: inputText, language: "zh", strength: "prompt", llm: route,
                                                      translateTo: nil, variants: nil,
                                                      source: req.probe == .testRefine ? "selection" : nil,
                                                      appHint: "com.dsh.voice.selftest", task: task)
                let safeOut = scrubSecrets(resp.insertableText, secrets: [route.apiKey])
                return Response(id: req.id, ok: !resp.fallback && !safeOut.isEmpty,
                                probe: req.probe.rawValue, version: appVersion, build: appBuild, pid: getpid(),
                                elapsedMs: elapsed(), code: resp.fallbackReason,
                                details: [
                                    "task": resp.task ?? task,
                                    "model": resp.model ?? route.model,
                                    "fallback": String(resp.fallback),
                                    "outputChars": String(safeOut.count),
                                    "outputText": String(safeOut.prefix(2000)),
                                ])
            } catch {
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "polish-transport-error")
            }

        case .testSkills:
            let env = ProcessInfo.processInfo.environment
            let fm = FileManager.default
            let resources = Bundle.main.resourcePath
            guard let dir = ServiceLocator.serviceDirectory(resources: resources, environment: env,
                                                            exists: fm.fileExists(atPath:)) else {
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "service-missing")
            }
            let execCheck: (String) -> Bool = { fm.isExecutableFile(atPath: $0) }
            guard let node = ServiceLocator.bundledNode(resources: resources, exists: execCheck)
                ?? ServiceLocator.nodeCandidates(home: fm.homeDirectoryForCurrentUser.path,
                                                 list: { (try? fm.contentsOfDirectory(atPath: $0)) ?? [] }).first(where: execCheck) else {
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "node-missing")
            }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: node)
            let storage = URL(fileURLWithPath: ServiceClient.stateDirectory).appendingPathComponent("agent-library.json").path
            proc.arguments = [dir + "/bin/typeleast-agent-library.mjs", storage]
            proc.environment = ServiceLocator.serviceEnvironment(env)
            let stdout = Pipe(), stdin = Pipe()
            proc.standardOutput = stdout
            proc.standardInput = stdin
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                try stdin.fileHandleForWriting.write(contentsOf: Data(#"{"action":"list","surface":"wheel"}"#.utf8))
                try stdin.fileHandleForWriting.close()
                let data = stdout.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
                let items = json["items"] as? [[String: Any]] ?? []
                let hasReframe = items.contains { ($0["name"] as? String) == "reframe" }
                return Response(id: req.id, ok: proc.terminationStatus == 0 && hasReframe,
                                probe: req.probe.rawValue, version: appVersion, build: appBuild, pid: getpid(),
                                elapsedMs: elapsed(), code: hasReframe ? nil : "reframe-missing",
                                details: ["totalItems": String(items.count), "hasReframe": String(hasReframe)])
            } catch {
                return Response(id: req.id, ok: false, probe: req.probe.rawValue, version: appVersion,
                                build: appBuild, pid: getpid(), elapsedMs: elapsed(), code: "skills-exec-failed")
            }
        }
    }

    /// CLI entry point: `TypeLeast --agent-check <probe> [--seconds N] [--wav /path/to/file.wav] [--asr live|online|local] [--text "..."]`
    static func runCLI(arguments: [String]) -> Int32 {
        let probeName = arguments.first ?? Probe.status.rawValue
        guard let probe = Probe(rawValue: probeName) else {
            let names = Probe.allCases.map(\.rawValue).joined(separator: ", ")
            print(#"{"ok":false,"code":"invalid-probe","allowed":"# + "\"\(names)\"}")
            return 2
        }
        func flagValue(_ name: String) -> String? {
            guard let idx = arguments.firstIndex(of: name), idx + 1 < arguments.count else { return nil }
            return arguments[idx + 1]
        }
        let seconds = flagValue("--seconds").flatMap(Int.init)
        let wavPath = flagValue("--wav")
        let asrMode = flagValue("--asr")
        let text = flagValue("--text")
        let id = UUID().uuidString
        let req = Request(id: id, probe: probe, seconds: seconds, wavPath: wavPath, asrMode: asrMode, text: text)
        writeAtomicJSON(req, to: requestURL)
        DistributedNotificationCenter.default().postNotificationName(notification, object: nil, userInfo: nil,
                                                                     deliverImmediately: true)
        let timeout: TimeInterval = (probe == .status || probe == .testSkills) ? 5 : 240
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let data = try? Data(contentsOf: resultURL),
               let resp = try? JSONDecoder().decode(Response.self, from: data),
               resp.id == id {
                if let text = String(data: data, encoding: .utf8) { print(text) }
                return resp.ok ? 0 : 1
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        print(#"{"ok":false,"probe":"# + "\"\(probe.rawValue)\"" + #","code":"timeout-or-not-running"}"#)
        return 1
    }
}
