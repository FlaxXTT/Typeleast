import AppKit
import AVFoundation

/// Evaluated once per successful capture using the recorder's existing device name.
struct MicrophoneHintPolicy {
    private var lastShownName: String?
    private var nextReminderAt: TimeInterval = 0
    private static let reminderInterval: TimeInterval = 60 * 60
    private static let retryInterval: TimeInterval = 15 * 60

    mutating func shouldShow(_ name: String, at now: TimeInterval,
                             drawReminder: () -> Bool = { Int.random(in: 0..<100) == 0 }) -> Bool {
        guard !name.isEmpty else { return false }
        if name == lastShownName {
            guard now >= nextReminderAt else { return false }
            guard drawReminder() else {
                nextReminderAt = now + Self.retryInterval
                return false
            }
        }
        lastShownName = name
        nextReminderAt = now + Self.reminderInterval
        return true
    }
}

/// Stops an unattended recording after prolonged continuous silence.
/// Requires a brief sustained voice burst (>= 200 ms) above threshold to reset the timer
/// so isolated keyboard clicks or mic pops do not keep an abandoned recording alive.
struct SilenceAutoStopPolicy {
    static let defaultTimeoutSeconds: TimeInterval = 120
    static let defaultVoiceThreshold: Float = 0.08
    static let defaultMinVoiceBurst: TimeInterval = 0.20

    let timeoutSeconds: TimeInterval
    let voiceThreshold: Float
    let minVoiceBurst: TimeInterval

    private var startedAt: TimeInterval?
    private var lastVoiceAt: TimeInterval?
    private var voiceBurstStartedAt: TimeInterval?
    private(set) var triggered = false

    init(timeoutSeconds: TimeInterval = defaultTimeoutSeconds,
         voiceThreshold: Float = defaultVoiceThreshold,
         minVoiceBurst: TimeInterval = defaultMinVoiceBurst) {
        self.timeoutSeconds = max(1, timeoutSeconds)
        self.voiceThreshold = voiceThreshold
        self.minVoiceBurst = max(0, minVoiceBurst)
    }

    mutating func reset(at now: TimeInterval) {
        startedAt = now
        lastVoiceAt = now
        voiceBurstStartedAt = nil
        triggered = false
    }

    /// Returns true once when continuous silence reaches `timeoutSeconds`.
    mutating func update(voiceLevel: Float, at now: TimeInterval) -> Bool {
        guard !triggered else { return false }
        if startedAt == nil { reset(at: now) }
        let active = voiceLevel.isFinite && voiceLevel >= voiceThreshold
        if active {
            if voiceBurstStartedAt == nil { voiceBurstStartedAt = now }
            if now - (voiceBurstStartedAt ?? now) >= minVoiceBurst - 1e-6 {
                lastVoiceAt = now
            }
        } else {
            voiceBurstStartedAt = nil
        }
        let anchor = lastVoiceAt ?? startedAt ?? now
        if now - anchor >= timeoutSeconds - 1e-6 {
            triggered = true
            return true
        }
        return false
    }
}

/// Recording, service requests, and insertion. Lifecycle and windows call the narrow entry points.
final class DictationController {
    struct Host {
        let settings: Settings
        let client: ServiceClient
        let model: AppModel
        let beta: BetaController
        let recorder: Recorder
        let recordingBar: RecordingBar
        let idleBar: IdleBar
        let applyState: () -> Void
        let updateIdleBar: () -> Void
        let setHint: (String?, Bool) -> Void
        let hint: () -> String?
        let registerEscape: () -> Void
        let unregisterEscape: () -> Void
        let showSettings: () -> Void
        let scheduleHealthRetry: () -> Void
        var copyRetryResult: (String) -> Void = { Inserter.shared.setString($0) }
        var requestCredentialUnlock: () -> Void = {}
    }
    private let host: Host
    private let historyOverride: HistoryStore?
    private let recognizeOnline: (Data, String, OnlineASRConfiguration) async throws -> String

    init(host: Host, history: HistoryStore? = nil,
         recognizeOnline: @escaping (Data, String, OnlineASRConfiguration) async throws -> String = OnlineASR.transcribe) {
        self.host = host
        historyOverride = history
        self.recognizeOnline = recognizeOnline
    }

    private var history: HistoryStore { historyOverride ?? .shared }
    private var settings: Settings { host.settings }
    private var client: ServiceClient { host.client }
    private var model: AppModel { host.model }
    private var beta: BetaController { host.beta }
    private var betaPending: BetaPending? { beta.pending }
    private var recorder: Recorder { host.recorder }
    private var recordingBar: RecordingBar { host.recordingBar }
    private var idleBar: IdleBar { host.idleBar }
    private var serviceUp: Bool { get { model.serviceUp } set { model.serviceUp = newValue } }
    private func applyState() { host.applyState() }
    private func updateIdleBar() { host.updateIdleBar() }
    private func setHint(_ text: String?, warning: Bool = false) { host.setHint(text, warning) }
    private var hint: String? { host.hint() }
    private func registerEscape() { host.registerEscape() }
    private func unregisterEscape() { host.unregisterEscape() }
    private func scheduleHealthRetry() { host.scheduleHealthRetry() }

    private(set) var phase: AppPhase = .idle {
        didSet {
            model.phase = phase
            if phase == .idle, model.retryingHistoryID != nil { model.retryingHistoryID = nil }
        }
    }
    private(set) var recordingStartedAt: Date?
    private var pendingAppBundleId = ""
    private var pendingField: FocusedField?
    private var progressID = UUID()
    private var captureTake: RecordingBar.Take?
    private var captureRequest: UUID?
    private var heldShortcut = false
    private var speculativeFnPress = false
    private var speculativeCommitWork: DispatchWorkItem?
    private var startFeedbackPlayed = false
    private var dictationTask: Task<Void, Never>?
    private var doubaoCapture: (audio: DoubaoLiveAudio, language: String, scene: String, result: Task<OnlineASRTranscript, Error>)?
    private var pendingAssistant = false
    /// 提示词模式's draft copied from a browser, whose fields Accessibility cannot read.
    private var copiedSelection: String?
    /// A recording cancelled a moment ago, kept until 撤销 sends it on or the toast goes away.
    private var heldRecording: (pcm: Data, seconds: Double, app: String, field: FocusedField?, language: String, keep: Bool, translateTo: String?)?
    private let cancelToast = LearnedToast()
    private let noiseReview = NoiseReviewPanel()
    private let quantityReview = QuantityReviewPanel()
    private var pendingReviewedRequest: ReviewedRequest?
    private var pendingTranslate: String?
    private let translationPanel = SelectionPanel(allowsTextFocus: true)

    struct TranslationPreview {
        let target: String
        let anchor: NSRect

        static func selected(_ field: FocusedField, to target: String) -> Self {
            let anchor = FieldContextReader.caretRect(field) ?? NSRect(origin: NSEvent.mouseLocation, size: .zero)
            return Self(target: target, anchor: anchor)
        }

        static func result(_ outcome: Result<DictateResponse, Error>) -> SelectionBubble {
            switch outcome {
            case .success(let response):
                if !response.fallback, DictationController.hasText(response.insertableText) {
                    return .done(response.insertableText)
                }
                let message = response.fallback
                    ? ServiceError.translationFailed(reason: response.fallbackReason).description
                    : L10n.text("没有识别到内容")
                return .failed(message, partial: response.translationProgress?.text)
            case .failure(let error):
                let serviceError = error as? ServiceError
                if case .translationIncomplete(let partial)? = serviceError {
                    return .failed(serviceError?.description ?? L10n.text("翻译失败"), partial: partial.text)
                }
                return .failed(serviceError?.description ?? L10n.text("翻译失败"), partial: nil)
            }
        }
    }

    private func showTranslation(_ state: SelectionBubble, preview: TranslationPreview, whileRunning generation: UUID? = nil) {
        translationPanel.showBubble(state, target: preview.target, at: preview.anchor, title: SelectionTranslator.featureName, retry: nil) {
            [weak self] in
            guard let self else { return }
            self.translationPanel.hide()
            if self.progressID == generation, self.phase == .thinking { self.cancelDictation() }
        }
    }

    private var tickTimer: Timer?
    private var lastTickedSecond = -1
    private var microphoneHints = MicrophoneHintPolicy()
    private var silenceAutoStop = SilenceAutoStopPolicy()

    func toggleDictation() { toggleDictation(translateTo: nil) }

    func toggleAssistant() { toggleDictation(translateTo:nil,assistant:true) }

    /// `translateTo` only matters when this starts a recording (翻译模式's own hotkey).
    func toggleDictation(translateTo: String?, assistant: Bool = false) {
        switch phase {
        case .idle:
            pendingAssistant = assistant
            pendingTranslate = translateTo
            if translateTo != nil { translationPanel.hide() }
            startRecording()
        case .starting: cancelDictation()
        case .recording: stopRecording()
        case .thinking: NSSound.beep()
        }
    }

    private var assistantKeyLabel: String { L10n.text("继续补充按钮") }

    @discardableResult
    func startHeldShortcut() -> Bool {
        guard phase == .idle, captureRequest == nil else { return false }
        pendingAssistant = false
        pendingTranslate = nil
        heldShortcut = true
        startRecording()
        return true
    }

    func endHeldShortcut() {
        guard heldShortcut else { return }
        heldShortcut = false
        captureRequest = nil
        if phase == .starting { cancelDictation() }
        else if phase == .recording { stopRecording() }
    }

    /// Immediate Fn key-down start: shows the capsule and opens the microphone right away
    /// while deferring chime/mute until key-up (or 220 ms) so Fn chords can cancel silently.
    func startSpeculativeFnRecording() {
        guard phase == .idle else { return }
        pendingAssistant = false
        pendingTranslate = nil
        speculativeFnPress = true
        startFeedbackPlayed = false
        speculativeCommitWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.commitSpeculativeFnRecording()
        }
        speculativeCommitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
        startRecording()
        if phase == .idle {
            speculativeCommitWork?.cancel()
            speculativeCommitWork = nil
            speculativeFnPress = false
        }
    }

    /// Identifies the recording in progress, so a late answer cannot act on a newer one.
    var activeCaptureID: UUID? { phase == .starting || phase == .recording ? progressID : nil }

    func commitSpeculativeFnRecording() {
        speculativeCommitWork?.cancel()
        speculativeCommitWork = nil
        guard speculativeFnPress else { return }
        speculativeFnPress = false
        if phase == .recording && !startFeedbackPlayed {
            triggerStartFeedback()
        }
    }

    func cancelSpeculativeFnStart() {
        speculativeCommitWork?.cancel()
        speculativeCommitWork = nil
        speculativeFnPress = false
        startFeedbackPlayed = false
        heldShortcut = false
        captureRequest = nil
        let take = captureTake
        captureTake = nil
        switch phase {
        case .starting:
            progressID = UUID()
            recorder.cancel()
            unregisterEscape()
            phase = .idle
            pendingAssistant = false
            pendingTranslate = nil
            pendingField = nil
            take?.cancelImmediate()
            setHint(nil)
            applyState()
            updateIdleBar()
        case .recording:
            doubaoCapture?.result.cancel()
            doubaoCapture = nil
            unregisterEscape()
            stopTick()
            recorder.cancel()
            pendingAssistant = false
            OutputMuter.shared.restore()
            phase = .idle
            recordingStartedAt = nil
            pendingField = nil
            take?.cancelImmediate()
            pendingTranslate = nil
            setHint(nil)
            applyState()
            updateIdleBar()
        case .idle, .thinking:
            break
        }
    }

    private var requiresUnlockedCredentialsForDictation: Bool {
        let cloudCleanup = LLMPreset.find(settings.llmPresetID).needsKey
            && !settings.llmModel.isEmpty && LLMPreset.isAllowedBaseURL(settings.llmBaseURL)
        return settings.onlineASRProvider != .local || settings.historyRetention != .never || cloudCleanup
    }

    func startRecording() {
        guard phase == .idle else { return }
        if recorder.demoPCM != nil {
            beginCapture()   // demo input: no microphone involved
            return
        }
        // Hard pre-record gate: never open the microphone or play recording animations while
        // the Touch ID vault is locked and credentials are required for this dictation.
        if model.credentialsLocked && requiresUnlockedCredentialsForDictation {
            heldShortcut = false
            speculativeFnPress = false
            let notice = L10n.text("请先用 Touch ID 解锁钥匙串")
            recordingBar.showResult(notice, warning: true)
            setHint(notice, warning: true)
            applyState()
            host.requestCredentialUnlock()
            return
        }
        switch Recorder.authorizationStatus() {
        case .notDetermined:
            guard captureRequest == nil else { return }
            let request = UUID()
            captureRequest = request
            Recorder.requestMicrophoneAccess { [weak self] granted in
                guard let self, self.captureRequest == request else { return }
                self.captureRequest = nil
                self.model.refreshPermissions()
                if granted {
                    self.beginCapture()
                } else {
                    self.heldShortcut = false
                    self.setHint(L10n.text("录音需要麦克风权限"), warning: true)
                    self.applyState()
                }
            }
        case .denied, .restricted:
            heldShortcut = false
            setHint(L10n.text("麦克风权限被拒绝，请在设置里打开"), warning: true)
            applyState()
            host.showSettings()
        default:
            beginCapture()
        }
    }

    func beginCapture() {
        guard phase == .idle else { return }
        progressID = UUID()
        copiedSelection = nil
        cancelToast.finish()
        // Text still waiting for the user to come back stays in History.
        Delivery.cancelWaiting()
        // Contract: frontmost bundle id is captured BEFORE recording starts.
        pendingAppBundleId = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        pendingField = nil
        let inputUID = settings.inputDeviceUID
        recorder.prepareEngine = { engine in
            AudioInputSelector.apply(deviceID: AudioDevices.deviceID(forUID: inputUID), to: engine)
        }
        recorder.followsDefaultInput = { AudioDevices.deviceID(forUID: inputUID) == nil }
        recorder.maxSeconds = max(5, min(3600, settings.maxSeconds))
        phase = .starting
        idleBar.hide()
        let take = recordingBar.begin(handsFree: !heldShortcut)
        captureTake = take
        recorder.onAutoStop = { [weak self, weak take] in
            guard let self, let take, self.captureTake === take else { return }
            self.stopRecording(auto: true)
        }
        recorder.onInputChanged = { [weak self, weak take] name in
            guard let self, let take, self.captureTake === take, self.phase == .recording else { return }
            if self.microphoneHints.shouldShow(name, at: ProcessInfo.processInfo.systemUptime) {
                self.recordingBar.showMicrophoneHint(name)
            }
        }
        recorder.onInputLost = { [weak self, weak take] in
            guard let self, let take, self.captureTake === take else { return }
            self.stopRecording(inputLost: true)
        }
        registerEscape()
        applyState()
        let token = progressID
        let openingAt = ProcessInfo.processInfo.systemUptime
        recorder.startAsync { [weak self] result in
            guard let self, self.phase == .starting, self.progressID == token else { return }
            let elapsed = String(Int((ProcessInfo.processInfo.systemUptime - openingAt) * 1000))
            switch result {
            case .success:
                DiagnosticsLog.write("recording.device-ready", ["ms": elapsed])
                self.captureDidStart(take)
            case .failure(let error):
                DiagnosticsLog.write("recording.device-failed", ["ms": elapsed])
                self.phase = .idle
                self.pendingAssistant = false
                self.pendingTranslate = nil
                self.unregisterEscape()
                self.captureTake = nil
                self.heldShortcut = false
                take.cancel()
                self.setHint((error as? RecorderError)?.description ?? error.localizedDescription, warning: true)
                self.applyState()
                self.updateIdleBar()
            }
        }
    }

    private func captureDidStart(_ take: RecordingBar.Take) {
        phase = .recording
        if settings.onlineASRProvider == .doubao {
            let audio = DoubaoLiveAudio(recorder: recorder)
            let language = settings.recognitionLanguage(for: model.speech?.modelId)
            let smoothing = settings.doubaoSpeechSmoothing
            let hotwords = settings.doubaoHotwords
            let scene = settings.doubaoASRContext
            let tables = settings.doubaoVocabularyTables
            let maxSeconds = recorder.maxSeconds
            let includeWordTimings = !pendingAssistant && pendingTranslate == nil
            let result = Task.detached(priority: .userInitiated) {
                let key = KeychainStore.read(account: OnlineASRProvider.doubao.keychainAccount) ?? ""
                let config = OnlineASRConfiguration(provider: .doubao, apiKey: key, workspaceID: "",
                                                    doubaoSpeechSmoothing: smoothing, doubaoHotwords: hotwords, doubaoTables: tables,
                                                    includeWordTimings: includeWordTimings, doubaoASRContext: scene)
                return try await OnlineASR.transcribeLive(audio: audio, maxSeconds: maxSeconds,
                                                          language: language, configuration: config)
            }
            doubaoCapture = (audio, language, scene, result)
        }
        // An answer to Prompt Beta: the questions stay visible so the user can answer them one by one.
        if pendingAssistant && betaPending != nil { beta.setBusy(L10n.text("正在听。说完按 {0}。", assistantKeyLabel)) }
        recordingStartedAt = recorder.startedAt ?? Date()
        idleBar.hide()
        recordingBar.limitSeconds = Double(recorder.maxSeconds)
        take.recording(destination: pendingAppBundleId,
                       badge: pendingTranslate.map { L10n.text("翻译") + " →" + $0.uppercased() }
                           ?? (pendingAssistant ? L10n.text("提示词模式") : ""))
        // Defer the optional microphone hint panel until after the capsule's 200 ms expand morph
        // and the background device-name lookup finish, avoiding a frame-1 window creation stall.
        let hintToken = progressID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { [weak self, weak take] in
            guard let self, self.phase == .recording, self.progressID == hintToken,
                  self.captureTake === take else { return }
            let microphone = self.recorder.microphoneName
            if self.microphoneHints.shouldShow(microphone, at: ProcessInfo.processInfo.systemUptime) {
                self.recordingBar.showMicrophoneHint(microphone)
            }
        }
        let localServiceNeeded = settings.onlineASRProvider == .local && !serviceUp
        setHint(localServiceNeeded ? (model.serviceProblem.isEmpty ? L10n.text("本地服务未就绪") : model.serviceProblem) : nil,
                warning: localServiceNeeded)
        startFeedbackPlayed = false
        if !speculativeFnPress {
            triggerStartFeedback()
        }
        registerEscape()
        silenceAutoStop.reset(at: ProcessInfo.processInfo.systemUptime)
        startTick()
        applyState()

        // Read the target field off the main thread while the user is already speaking: to see,
        // on this computer, what precedes the cursor, and as context for the model (only with
        // 参考输入框里的内容 on).
        do {
            let bundle = pendingAppBundleId
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let field = FieldContextReader.capture(bundleId: bundle)
                DispatchQueue.main.async {
                    guard let self, self.phase == .recording, self.captureTake === take else { return }
                    self.pendingField = field
                    // Text selected when 提示词模式 starts is the draft the user is about to revise.
                    guard self.pendingAssistant, self.betaPending == nil else { return }
                    if Self.hasText(field?.selection) {
                        take.badge(L10n.text("提示词模式 · 修改选中内容"))
                    } else if Inserter.readsSelectionByCopy(bundle) {
                        Inserter.shared.copySelection { [weak self] text in
                            guard let self, self.phase == .recording, self.pendingAssistant, self.captureTake === take,
                                  Self.hasText(text) else { return }
                            self.copiedSelection = text.map { String($0.prefix(FieldContextReader.selectionLimit)) }
                            take.badge(L10n.text("提示词模式 · 修改选中内容"))
                        }
                    }
                }
            }
        }
    }

    private func triggerStartFeedback() {
        guard !startFeedbackPlayed else { return }
        startFeedbackPlayed = true
        let started = recordingStartedAt
        let mute = { [weak self] in
            guard let self, self.settings.muteWhileDictating,
                  self.phase == .recording, self.recordingStartedAt == started else { return }
            OutputMuter.shared.muteIfNeeded()
        }
        guard settings.soundEnabled else { mute(); return }
        // The chime plays on the same output device: mute only after it (0.24 s) has played.
        StartChime.play(start: true) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: mute) }
    }

    func stopRecording(auto: Bool = false, silenceTimeout: Bool = false, inputLost: Bool = false) {
        guard phase == .recording else { return }
        speculativeCommitWork?.cancel()
        speculativeCommitWork = nil
        speculativeFnPress = false
        startFeedbackPlayed = false
        let stoppedAt = ProcessInfo.processInfo.systemUptime
        let doubao = doubaoCapture
        doubaoCapture = nil
        let take = captureTake
        heldShortcut = false
        unregisterEscape()
        stopTick()
        OutputMuter.shared.restore()
        let app = pendingAppBundleId
        let field = pendingField
        let language = doubao?.language ?? settings.recognitionLanguage(for: model.speech?.modelId)
        let strength = (!silenceTimeout && pendingAssistant) ? "promptbeta" : "prompt"
        // A new 提示词模式 conversation starts from the selected text, revised by what was said.
        let baseline = silenceTimeout || !pendingAssistant || betaPending != nil ? nil : Self.hasText(field?.selection) ? field?.selection : copiedSelection
        copiedSelection = nil
        pendingAssistant = false
        let translateTo = silenceTimeout ? nil : pendingTranslate
        let keep = keepsRecording(forTranslationTo: translateTo)
        pendingTranslate = nil
        // A recording made while Prompt Beta's questions are open is the answer to them;
        // a translation or silence auto-stop is not, and leaves the questions waiting.
        let betaSession = !silenceTimeout && translateTo == nil && strength == VoiceStrength.promptbeta.rawValue ? betaPending?.sessionId : nil
        if betaSession != nil { beta.setBusy(L10n.text("正在更新…")) }
        do {
            let r = try recorder.finishDetached()
            doubao?.audio.finish(byteCount: r.bytes, pcm: r.pcm)
            playStopSound()
            phase = .thinking
            setHint(silenceTimeout ? L10n.text("长时间无声音，正在保存原文…") : (auto ? Self.limitReachedNotice(seconds: recorder.maxSeconds) : nil))
            applyState()
            sendToServer(audioURL: nil, pcmData: r.pcm, appBundleId: app, language: language, strength: strength,
                         keepAudioPath: nil, keepRetainedAudio: keep, seconds: r.seconds, field: field,
                         insert: !silenceTimeout, deleteWhenDone: !keep, betaSession: betaSession, translateTo: translateTo,
                         baseline: baseline, take: take, liveDoubao: doubao?.result, doubaoScene: doubao?.scene, stoppedAt: stoppedAt,
                         keepRawOnlyInHistory: silenceTimeout)
            if inputLost {
                recordingBar.showMicrophoneHint(L10n.text("前面的内容已保留"), title: L10n.text("麦克风已断开"))
                setHint(L10n.text("麦克风已断开"), warning: true)
            }
        } catch {
            doubao?.result.cancel()
            playStopSound()
            phase = .idle
            recordingStartedAt = nil
            captureTake = nil
            let isEmptySilence: Bool
            if silenceTimeout, case RecorderError.tooShort = error { isEmptySilence = true } else { isEmptySilence = false }
            let msg = isEmptySilence
                ? L10n.text("长时间无声音，已自动结束")
                : inputLost ? L10n.text("麦克风已断开")
                : ((error as? RecorderError)?.description ?? error.localizedDescription)
            if isEmptySilence || inputLost {
                recordingBar.showResult(msg, warning: true)
            } else {
                take?.cancel()
            }
            if betaPending != nil { showBetaQuestions() }
            setHint(msg, warning: true)
            applyState()
            updateIdleBar()
        }
    }

    func cancelDictation() {
        speculativeCommitWork?.cancel()
        speculativeCommitWork = nil
        speculativeFnPress = false
        startFeedbackPlayed = false
        heldShortcut = false
        captureRequest = nil
        let take = captureTake
        captureTake = nil
        switch phase {
        case .starting:
            progressID = UUID()
            recorder.cancel()
            unregisterEscape()
            phase = .idle
            pendingAssistant = false
            pendingTranslate = nil
            pendingField = nil
            take?.cancel()
            setHint(nil)
            applyState()
            updateIdleBar()
        case .recording:
            doubaoCapture?.result.cancel()
            doubaoCapture = nil
            unregisterEscape()
            stopTick()
            // A dictation can be taken back for a few seconds; an assistant answer cannot.
            if !pendingAssistant, let r = try? recorder.finishDetached() {
                heldRecording = (r.pcm, r.seconds, pendingAppBundleId, pendingField, settings.recognitionLanguage(for: model.speech?.modelId),
                                 keepsRecording(forTranslationTo: pendingTranslate), pendingTranslate)
                cancelToast.show(message: L10n.text("转录已取消"),
                                 undo: { [weak self] in self?.resumeHeldRecording() },
                                 expired: { [weak self] in self?.discardHeldRecording() })
                setHint(nil)
            } else {
                recorder.cancel()
                setHint(L10n.text("已取消，录音已删除"))
            }
            pendingAssistant = false
            OutputMuter.shared.restore()
            phase = .idle
            recordingStartedAt = nil
            pendingField = nil
            take?.cancel()
            pendingTranslate = nil
            if betaPending != nil { showBetaQuestions() }
            applyState()
            updateIdleBar()
        case .thinking:
            progressID = UUID()
            dictationTask?.cancel()
            dictationTask = nil
            client.cancelGeneration()
            translationPanel.hide()
            unregisterEscape(); stopTick()
            if let take { take.cancel() } else { recordingBar.cancel() }
            phase = .idle
            if betaPending != nil { showBetaQuestions() }
            setHint(L10n.text("已取消"));applyState();updateIdleBar()
            if let pending = pendingReviewedRequest {
                pendingReviewedRequest = nil
                presentReviewedCandidate(pending)
            }
        case .idle:
            // The text is already in; × only clears what is left of the finale.
            if recordingBar.isPlayingPasteFinale { recordingBar.cancel() }
        }
    }

    /// 撤销 on 「转录已取消」: the kept recording is transcribed as if it had been finished.
    private func resumeHeldRecording() {
        guard let held = heldRecording else { return }
        heldRecording = nil
        guard phase == .idle else { return }
        sendToServer(audioURL: nil, pcmData: held.pcm, appBundleId: held.app, language: held.language, strength: "prompt",
                     keepAudioPath: nil, keepRetainedAudio: held.keep, seconds: held.seconds, field: held.field,
                     insert: true, deleteWhenDone: !held.keep, translateTo: held.translateTo)
    }

    /// Quitting: a recording waiting on 撤销 is deleted now.
    func dropCancelledRecording() { cancelToast.finish() }

    private func discardHeldRecording() {
        heldRecording = nil
    }

    // MARK: server

    private func keepsRecording(forTranslationTo target: String?) -> Bool {
        target == nil && settings.keepAudio24h && settings.historyRetention.seconds != 0
    }

    func retryHistoryEntry(id: String) {
        guard phase == .idle else { return }
        guard let entry = history.entries.first(where: { $0.id == id }) else { return }
        let audio = entry.retryAudioURL()
        if entry.canRetryCleanup || (audio == nil && entry.canRepolishFromRaw) {
            model.retryingHistoryID = id
            sendToServer(audioURL: nil, appBundleId: entry.app ?? "", language: entry.language,
                         strength: entry.strength, keepAudioPath: nil, seconds: entry.seconds, field: nil, insert: false,
                         retryEntryID: id, recoveringFailure: true, recognizedText: entry.raw)
            return
        }
        guard let audio else {
            HubFeedback.shared.show(L10n.text("录音已删除（保留 5 分钟）"))
            return
        }
        if let failure = entry.recognitionFailure, failure.provider != settings.onlineASRProvider {
            HubFeedback.shared.show(L10n.text("请先切回 {0}，再重试这段录音。", failure.provider.label))
            return
        }
        model.retryingHistoryID = id
        sendToServer(audioURL: audio, appBundleId: entry.app ?? "", language: entry.language,
                     strength: entry.strength, keepAudioPath: audio.path, seconds: entry.seconds, field: nil, insert: false,
                     translateTo: entry.translated, retryEntryID: id, recoveringFailure: entry.recognitionFailure != nil)
    }

    static func thinkingActivity(strength: String, translateTo: String?) -> RecordingBarModel.ThinkingActivity {
        if translateTo != nil { return .translation }
        if strength == VoiceStrength.promptbeta.rawValue { return .prompt }
        return .transcription
    }

    private func certificationObserver(generation: UUID) -> () -> Void {
        { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.phase == .thinking, self.progressID == generation else { return }
                self.recordingBar.beginCertification()
            }
        }
    }

    static func limitReachedNotice(seconds: Int) -> String {
        if seconds >= 60 && seconds % 60 == 0 {
            return L10n.text("已到 {0} 分钟上限，正在整理…", seconds / 60)
        }
        return L10n.text("已到 {0} 秒上限，正在整理…", seconds)
    }

    static func cleanupFailureNotice(code: String, offline: Bool) -> String {
        if code == "model-timeout" { return L10n.text("整理超时，请重试") }
        if code == "no-api-key" { return L10n.text("请先配置整理模型的 API Key") }
        if code == "model-error:HTTP_401" || code == "model-error:HTTP_403" {
            return L10n.text("整理模型授权失败，请检查 Key")
        }
        if code == "model-error:HTTP_429" {
            return L10n.text("整理模型请求过于频繁，请稍后重试")
        }
        let networkCodes = ["model-error:ENOTFOUND", "model-error:EAI_AGAIN", "model-error:NETWORK",
                            "model-error:ECONNREFUSED", "model-error:ECONNRESET", "model-error:ETIMEDOUT"]
        if networkCodes.contains(code) {
            return offline ? L10n.text("网络未连接，整理未完成") : L10n.text("无法连接整理模型，整理未完成")
        }
        return L10n.text("整理未完成（{0}）", code)
    }

    static func keepsHistory(translateTo target: String?, response: DictateResponse) -> Bool {
        target == nil && response.translated == nil && response.task != "translation"
    }

    func sendToServer(audioURL: URL?, pcmData: Data? = nil, appBundleId: String, language: String, strength: String,
                      keepAudioPath: String?, keepRetainedAudio: Bool = false, seconds: Double?, field: FocusedField?,
                      insert: Bool, deleteWhenDone: Bool = false, betaSession: String? = nil,
                      translateTo: String? = nil, baseline: String? = nil, take: RecordingBar.Take? = nil,
                      liveDoubao: Task<OnlineASRTranscript, Error>? = nil, doubaoScene: String? = nil, stoppedAt: TimeInterval? = nil,
                      retryEntryID: String? = nil, recoveringFailure: Bool = false, recognizedText: String? = nil,
                      keepRawOnlyInHistory: Bool = false) {
        phase = .thinking
        registerEscape()
        let ordinaryDictation = translateTo == nil && strength != VoiceStrength.promptbeta.rawValue
        // The field's text goes to the model's provider only when the user turned that on.
        let context = settings.readFieldContext ? field?.context.encoded() : nil
        // Read on the main thread, where Settings lives; the key comes from the Keychain.
        let previousBeta = betaSession == nil ? nil : betaPending
        let llm = ordinaryDictation ? settings.cleanupLLMRoute : previousBeta?.llm ?? settings.activeLLMRoute
        let activity = Self.thinkingActivity(strength: strength, translateTo: translateTo)
        if let take { take.processing(activity: activity) }
        else { recordingBar.showThinking(detail: "", activity: activity) }
        idleBar.hide()
        applyState()
        let canFailOver = llm != nil && settings.hasConfiguredBackupProviders
        let effectiveLanguage = previousBeta?.language ?? language
        let variants = previousBeta == nil ? settings.variantsHeader : previousBeta?.variants
        let formulaFormat = settings.formulaFormat
        let ownPrompt = translateTo == nil ? nil : settings.customTranslatePrompt
        let asrProvider = liveDoubao == nil ? settings.onlineASRProvider : .doubao
        let hotwords = asrProvider == .doubao ? settings.doubaoHotwords : ""
        let scene = asrProvider == .doubao ? (doubaoScene ?? settings.doubaoASRContext) : ""
        let spellingTerms: [String]
        if ordinaryDictation {
            let spellingContext = settings.readFieldContext ? field?.context : nil
            let nearby = spellingContext.map { [$0.after, $0.selected, $0.before].joined(separator: "\n") } ?? ""
            let saved = Vocabulary.hotwords(from: hotwords) + settings.vocabularyReplacements.map(\.replacement)
            spellingTerms = DictationSpelling.candidates(saved: saved, context: nearby)
        } else {
            spellingTerms = []
        }
        let usesOnlineASR = asrProvider != .local
        let selectedModel = model.speechCatalog?.activeModelId
        let speechModelID = usesOnlineASR ? nil : (selectedModel?.isEmpty == false ? selectedModel : model.speech?.modelId)
        let progressID = UUID(); self.progressID = progressID
        let observesCleanup = ordinaryDictation && llm != nil
        let onCleanupStart = observesCleanup ? certificationObserver(generation: progressID) : nil
        let onProgress: ((TaskProgress) -> Void)? = ordinaryDictation ? nil : { [weak self] progress in
            DispatchQueue.main.async {
                guard let self, self.phase == .thinking, self.progressID == progressID else { return }
                self.recordingBar.showThinking(detail: progress.label)
            }
        }
        let canPersistAudio = keepRetainedAudio && history.persistenceProblem == nil
        let complete: (Result<DictateResponse, Error>, String, String?) -> Void = { [weak self] outcome, recognizedLanguage, preSealedPath in
            if deleteWhenDone, let audioURL { try? FileManager.default.removeItem(at: audioURL) }
            let resolvedKeepPath = preSealedPath ?? keepAudioPath
            let audioAlreadySealedForNewEntry = preSealedPath != nil
            DispatchQueue.main.async {
                guard let self, self.progressID == progressID else {
                    if let path = resolvedKeepPath, (audioAlreadySealedForNewEntry || !path.hasSuffix(".sealed")) {
                        try? FileManager.default.removeItem(atPath: path)
                    }
                    return
                }
                if liveDoubao != nil, let stoppedAt, case .success(let response) = outcome,
                   !response.insertableText.isEmpty {
                    let ms = Int((ProcessInfo.processInfo.systemUptime - stoppedAt) * 1000)
                    DiagnosticsLog.write("doubao.live-text-ready", ["ms": String(ms)])
                }
                self.dictationTask = nil
                self.withBackupIfNeeded(outcome, generation: progressID, language: recognizedLanguage, strength: strength,
                                        translateTo: translateTo, variants: variants, formulaFormat: formulaFormat, context: context,
                                        baseline: baseline, appBundleId: appBundleId, translatePrompt: ownPrompt,
                                        currentRoute: llm, betaSession: betaSession, preserveTranscriptOnFailure: ordinaryDictation,
                                        spellingTerms: spellingTerms) { resolved, usedRoute in
                let formatted = resolved.map { result in
                    var response = result
                    if !keepRawOnlyInHistory, !spellingTerms.isEmpty, !response.fallback, !response.text.isEmpty {
                        response.text = DictationSpelling.preserving(spellingTerms, in: response.text, recognized: response.raw)
                    }
                    return response
                }
                self.finishRequest(formatted, appBundleId: appBundleId, language: recognizedLanguage, strength: strength,
                                   audioPath: resolvedKeepPath, preSealedAudio: audioAlreadySealedForNewEntry, seconds: seconds, field: field, insert: insert, llm: usedRoute ?? llm, variants: variants,
                                   betaSession: betaSession, betaInfo: previousBeta?.info, translateTo: translateTo, baseline: baseline,
                                   reviewContext: context, reviewTranslatePrompt: ownPrompt,
                                   usesOnlineASR: usesOnlineASR, take: take, failedRecognition: ordinaryDictation ? asrProvider : nil,
                                   speechModelID: speechModelID, retryEntryID: retryEntryID, recoveringFailure: recoveringFailure,
                                   stoppedAt: ordinaryDictation ? stoppedAt : nil,
                                   keepRawOnlyInHistory: keepRawOnlyInHistory)
                }
            }
        }
        let readAudio: () throws -> Data = {
            let data: Data
            if let pcmData {
                data = Wav.wrap(pcm: pcmData)
            } else if let audioURL {
                data = try HistorySeal.readAudio(audioURL)
            } else {
                throw CocoaError(.fileNoSuchFile)
            }
            guard data.count <= Wav.maxBytes else { throw ServiceError.transport(L10n.text("录音超过 128 MiB")) }
            return data
        }
        let sealOffMain: (Data?) -> String? = { cachedWav in
            guard canPersistAudio, keepAudioPath == nil else { return nil }
            guard let bytes = cachedWav ?? (try? readAudio()) else { return nil }
            return HistorySeal.sealDataToTemporaryFile(bytes)
        }
        let client = self.client
        let ticket = client.generationTicket()
        if !usesOnlineASR && !ordinaryDictation {
            DispatchQueue.global(qos: .userInitiated).async {
                var wavBytes: Data?
                let outcome = Result {
                    let bytes = try readAudio()
                    wavBytes = bytes
                    return try client.dictateSync(wav: bytes, language: effectiveLanguage, appBundleId: appBundleId,
                        strength: strength, fieldContext: context, llm: llm, betaSession: betaSession,
                        translateTo: translateTo, variants: variants, formulaFormat: formulaFormat, baseline: baseline,
                        translatePrompt: ownPrompt, hasConfiguredBackups: canFailOver,
                        generationTicket: ticket,
                        onProgress: onProgress, onCleanupStart: onCleanupStart)
                }
                complete(outcome, effectiveLanguage, sealOffMain(wavBytes))
            }
            return
        }
        let workspaceID = settings.funASRWorkspaceID
        let speechSmoothing = settings.doubaoSpeechSmoothing
        let tables = settings.doubaoVocabularyTables
        let recognizeOnline = self.recognizeOnline
        if !ordinaryDictation { recordingBar.showThinking(detail: L10n.text("正在识别…")) }
        dictationTask = Task.detached(priority: .userInitiated) {
            var cachedWav: Data?
            do {
                try Task.checkCancellation()
                let wav = liveDoubao == nil && recognizedText == nil ? try readAudio() : nil
                cachedWav = wav
                var cloudConfiguration: OnlineASRConfiguration?
                var liveRecognition: OnlineASRTranscript?
                let origin = asrProvider.label
                let rawResponse: (String) -> DictateResponse = { text in
                    var response = DictateResponse(text: text, raw: text, fallback: false)
                    response.task = "dictation"
                    response.model = origin
                    return response
                }
                let transcribeRecording = {
                    try Task.checkCancellation()
                    // Use the same bytes for both attempts. For a live stream build/read the WAV only if replay is needed.
                    let audio = try cachedWav ?? readAudio()
                    cachedWav = audio
                    if usesOnlineASR {
                        let configuration = cloudConfiguration ?? OnlineASRConfiguration(provider: asrProvider,
                            apiKey: KeychainStore.read(account: asrProvider.keychainAccount) ?? "", workspaceID: workspaceID,
                            doubaoSpeechSmoothing: speechSmoothing, doubaoHotwords: hotwords, doubaoTables: tables,
                            doubaoASRContext: scene)
                        cloudConfiguration = configuration
                        try Task.checkCancellation()
                        return try await rawResponse(recognizeOnline(audio, effectiveLanguage, configuration))
                    }
                    return try client.dictateSync(wav: audio, language: effectiveLanguage, appBundleId: appBundleId,
                        strength: strength, recognitionOnly: true, speechModelID: speechModelID, generationTicket: ticket)
                }
                let recognize = {
                    guard let liveDoubao else { return try await transcribeRecording() }
                    let transcript = try await withTaskCancellationHandler {
                        try await liveDoubao.value
                    } onCancel: { liveDoubao.cancel() }
                    if let stoppedAt {
                        let ms = Int((ProcessInfo.processInfo.systemUptime - stoppedAt) * 1000)
                        DiagnosticsLog.write("doubao.live-asr-final", ["ms": String(ms)])
                    }
                    liveRecognition = transcript
                    return rawResponse(transcript.text)
                }
                var recognized: DictateResponse
                if let recognizedText {
                    recognized = rawResponse(recognizedText)
                } else if retryEntryID != nil {
                    recognized = try await recognize()
                } else {
                    recognized = try await OnlineASR.retryRecording(provider: asrProvider, initial: recognize,
                        replay: transcribeRecording, onRetry: { attempt, total, code in
                            let offline = code == "offline"
                            let label = offline
                                ? L10n.text("网络未连接，重试 ({0}/{1})", attempt, total)
                                : L10n.text("网络波动，重试 ({0}/{1})", attempt, total)
                            if let take { take.retrying(attempt: attempt, total: total, offline: offline) }
                            else { self.recordingBar.showThinking(detail: label) }
                            DispatchQueue.main.async { [weak self] in
                                self?.setHint(label + " (\(code))", warning: true)
                            }
                        }, onFailure: { code, retrying in
                            let prefix = liveDoubao == nil ? "dictation.asr" : "doubao.live-asr"
                            DiagnosticsLog.write(prefix + (retrying ? "-retry" : "-failed"), ["code": code])
                        })
                    if let take { take.reconnected() }
                }
                let recognizedLanguage = recognized.recognitionLanguage ?? effectiveLanguage
                try Task.checkCancellation()
                if recognized.noiseSuspected || (ordinaryDictation && recognized.raw.isEmpty) {
                    complete(.success(recognized), recognizedLanguage, sealOffMain(cachedWav))
                    return
                }
                if keepRawOnlyInHistory {
                    var rawOnly = recognized
                    rawOnly.text = recognized.raw
                    rawOnly.fallback = true
                    rawOnly.fallbackReason = "silence-timeout"
                    rawOnly.task = "dictation"
                    complete(.success(rawOnly), recognizedLanguage, sealOffMain(cachedWav))
                    return
                }
                if let liveRecognition, let review = DictationSpelling.review(liveRecognition, candidates: spellingTerms),
                   let audio = try? (cachedWav ?? readAudio()), let clip = DictationSpelling.clip(review, from: audio) {
                    cachedWav = audio
                    let started = ProcessInfo.processInfo.systemUptime
                    let key = KeychainStore.read(account: asrProvider.keychainAccount) ?? ""
                    let configuration = OnlineASRConfiguration(provider: asrProvider, apiKey: key, workspaceID: workspaceID)
                    let replay = try? await OnlineASR.replayDoubaoSpelling(wav: clip, language: recognizedLanguage,
                                                                          configuration: configuration)
                    try Task.checkCancellation()
                    let original = recognized.raw
                    if let replay { recognized = rawResponse(DictationSpelling.confirmed(review, replay: replay, in: original)) }
                    DiagnosticsLog.write("dictation.spelling-recheck", [
                        "ms": String(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)),
                        "corrected": String(recognized.raw != original),
                    ])
                }
                let spoken = recognized.raw
                do {
                    var response = try client.polishSync(text: spoken, language: recognizedLanguage, strength: strength,
                        llm: llm, translateTo: translateTo, variants: variants, formulaFormat: formulaFormat,
                        fieldContext: context, betaSession: betaSession, translatePrompt: ownPrompt, baseline: baseline,
                        appHint: appBundleId, generationTicket: ticket, hasConfiguredBackups: canFailOver,
                        protectedTerms: DictationSpelling.anchors(spellingTerms, in: spoken), onCleanupStart: onCleanupStart)
                    if response.model == nil { response.model = recognized.model ?? origin }
                    if ordinaryDictation, response.qualityReview == nil, !response.noiseSuspected {
                        if response.task == nil { response.task = "dictation" }
                        if response.insertableText.isEmpty, !spoken.isEmpty {
                            response.fallback = true
                            response.fallbackReason = "cleanup-unavailable"
                        }
                        if response.raw.isEmpty { response.raw = spoken }
                    }
                    if let transcribe = recognized.ms?.transcribe {
                        response.ms = MSBreakdown(transcribe: transcribe, polish: response.ms?.polish,
                            total: transcribe + (response.ms?.total ?? 0))
                    }
                    complete(.success(response), recognizedLanguage, sealOffMain(cachedWav))
                } catch where ordinaryDictation && !spoken.isEmpty {
                    try Task.checkCancellation()
                    var fallback = recognized
                    fallback.fallback = true
                    fallback.fallbackReason = "cleanup-unavailable"
                    complete(.success(fallback), recognizedLanguage, sealOffMain(cachedWav))
                }
            } catch {
                complete(.failure(error), effectiveLanguage, sealOffMain(cachedWav))
            }
        }
    }

    /// The first route was unavailable. Only now read the previously configured backup keys.
    private func withBackupIfNeeded(_ outcome: Result<DictateResponse, Error>, generation: UUID,
                                    language: String, strength: String, translateTo: String?, variants: String?,
                                    formulaFormat: String? = nil,
                                    context: Data?, baseline: String?, appBundleId: String,
                                    translatePrompt: String?, currentRoute: LLMRoute?, betaSession: String? = nil,
                                    source: String? = nil, originalText: String? = nil, task: String? = nil, betaSkip: Bool = false,
                                    showsCapsule: Bool = true, preserveTranscriptOnFailure: Bool = false,
                                    spellingTerms: [String] = [],
                                    completion: @escaping (Result<DictateResponse, Error>, LLMRoute?) -> Void) {
        guard case .success(let response) = outcome, response.offerFailover else { completion(outcome, nil); return }
        let isAssistant = strength == VoiceStrength.promptbeta.rawValue
        let retrySession = isAssistant ? (response.beta?.sessionId ?? betaSession) : nil
        let text = originalText ?? response.raw
        guard isAssistant ? retrySession != nil : !text.isEmpty else { completion(outcome, nil); return }
        let routes = settings.backupLLMRoutes(excluding: currentRoute)
        guard progressID == generation else { return }
        guard let first = routes.first else { completion(outcome, nil); return }
        if showsCapsule { recordingBar.showThinking(detail: L10n.text("正在切换备用模型…")) }
        let onCleanupStart = showsCapsule && !isAssistant && translateTo == nil ? certificationObserver(generation: generation) : nil
        let ticket = client.generationTicket()
        let resolvedFormulaFormat = formulaFormat ?? settings.formulaFormat
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let retried = Result {
                var answer = try self.client.polishSync(text: text, language: language, strength: strength, llm: first,
                    translateTo: translateTo, variants: variants, formulaFormat: resolvedFormulaFormat, fieldContext: context,
                    betaSession: retrySession, source: source, translatePrompt: translatePrompt, baseline: baseline, appHint: appBundleId,
                    task: task,
                    generationTicket: ticket, llmBackups: Array(routes.dropFirst()), retryInitial: isAssistant && betaSession == nil, betaSkip: betaSkip,
                    protectedTerms: DictationSpelling.anchors(spellingTerms, in: text), onCleanupStart: onCleanupStart)
                if !answer.fallback && answer.beta?.notice == nil { answer.switchedProvider = true }
                return answer
            }
            DispatchQueue.main.async {
                guard self.progressID == generation else { return }
                if preserveTranscriptOnFailure, !response.raw.isEmpty {
                    let answer = try? retried.get()
                    if answer == nil || (answer?.insertableText.isEmpty == true && answer?.qualityReview == nil && answer?.noiseSuspected == false) {
                        completion(outcome, nil)
                        return
                    }
                }
                let selected: LLMRoute?
                if case .success(let answer) = retried, answer.switchedProvider {
                    selected = routes.first { route in
                        guard route.model == answer.model, let url = URL(string: route.baseURL), let host = url.host else { return false }
                        let authority = host + (url.port.map { ":\($0)" } ?? "")
                        return answer.provider == "custom:" + authority
                    } ?? first
                } else { selected = nil }
                completion(retried, selected)
            }
        }
    }

    enum ReviewContinuation: Equatable { case ready, busy, sessionChanged }

    private struct ReviewedRequest {
        let text: String
        let repeated: Bool
        let appBundleId: String
        let language: String
        let strength: String
        let field: FocusedField?
        let insert: Bool
        let llm: LLMRoute?
        let variants: String?
        let betaSession: String?
        let betaInfo: BetaInfo?
        let translateTo: String?
        let baseline: String?
        let context: Data?
        let translatePrompt: String?
        let preview: TranslationPreview?
    }

    /// A non-modal panel can outlive a recording or an assistant round. Never let
    /// its action interrupt a newer task or submit an old answer to a later round.
    static func reviewContinuation(phase: AppPhase, strength: String, translateTo: String?,
                                   originalSession: String?, originalInfo: BetaInfo?,
                                   currentSession: String?, currentInfo: BetaInfo?) -> ReviewContinuation {
        guard phase == .idle else { return .busy }
        if strength == VoiceStrength.promptbeta.rawValue && translateTo == nil {
            guard originalSession == currentSession, originalInfo == currentInfo else { return .sessionChanged }
        }
        return .ready
    }

    /// Each history row owns its own recording. A retry's sealed recording is
    /// copied without decryption; a storage failure must not delete the source.
    static func retainAudioForHistory(_ path: String, canPersist: Bool) -> String? {
        let sealed = path.hasSuffix(".sealed")
        guard canPersist else {
            if !sealed { try? FileManager.default.removeItem(atPath: path) }
            return nil
        }
        if !sealed {
            guard let result = HistorySeal.sealFile(atPath: path) else {
                try? FileManager.default.removeItem(atPath: path)
                return nil
            }
            return result
        }
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
        let target = folder.appendingPathComponent("dsh-voice-retry-\(UUID().uuidString).wav.sealed")
        var copied = false
        do {
            try FileManager.default.copyItem(atPath: path, toPath: target.path)
            copied = true
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            return target.path
        } catch {
            if copied { try? FileManager.default.removeItem(at: target) }
            return nil
        }
    }

    private func presentReviewedCandidate(_ request: ReviewedRequest) {
        noiseReview.show(candidate: request.text, repeated: request.repeated) { [weak self] _ in
            guard let self else { return false }
            switch Self.reviewContinuation(phase: self.phase, strength: request.strength, translateTo: request.translateTo,
                                           originalSession: request.betaSession, originalInfo: request.betaInfo,
                                           currentSession: self.beta.pending?.sessionId, currentInfo: self.beta.pending?.info) {
            case .busy:
                self.setHint(L10n.text("请先完成或取消当前操作。"), warning: true)
                self.applyState()
                return false
            case .sessionChanged:
                self.setHint(L10n.text("原提示词会话已结束，识别原文仍在此窗口。"), warning: true)
                self.applyState()
                return false
            case .ready:
                self.continueReviewedText(request)
                return true
            }
        }
    }

    /// A confirmed ASR candidate is processed as the original task, never
    /// inserted before cleanup or substituted for a pending assistant answer.
    private func continueReviewedText(_ request: ReviewedRequest) {
        phase = .thinking
        registerEscape()
        let activity = Self.thinkingActivity(strength: request.strength, translateTo: request.translateTo)
        recordingBar.showThinking(detail: "", activity: activity)
        idleBar.hide()
        if request.betaSession != nil { beta.setBusy(L10n.text("正在更新…")) }
        setHint(nil)
        applyState()
        pendingReviewedRequest = request
        let generation = UUID(); progressID = generation
        let requestTicket = client.generationTicket()
        let canFailOver = request.llm != nil && settings.hasConfiguredBackupProviders
        let formulaFormat = settings.formulaFormat
        let onCleanupStart = activity == .transcription && request.llm != nil ? certificationObserver(generation: generation) : nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let outcome = Result {
                try self.client.polishSync(text: request.text, language: request.language, strength: request.strength, llm: request.llm,
                                           translateTo: request.translateTo, variants: request.variants, formulaFormat: formulaFormat,
                                           fieldContext: request.context, betaSession: request.betaSession, translatePrompt: request.translatePrompt,
                                           baseline: request.baseline, appHint: request.appBundleId, generationTicket: requestTicket,
                                           hasConfiguredBackups: canFailOver, onCleanupStart: onCleanupStart)
            }
            DispatchQueue.main.async {
                guard self.progressID == generation else { return }
                self.withBackupIfNeeded(outcome, generation: generation, language: request.language, strength: request.strength,
                    translateTo: request.translateTo, variants: request.variants, formulaFormat: formulaFormat, context: request.context,
                    baseline: request.baseline, appBundleId: request.appBundleId, translatePrompt: request.translatePrompt,
                    currentRoute: request.llm, betaSession: request.betaSession, originalText: request.text) { resolved, usedRoute in
                self.pendingReviewedRequest = nil
                if Self.reviewNeedsRetry(resolved) {
                    self.unregisterEscape()
                    self.phase = .idle
                    if request.betaSession != nil, self.beta.pending?.sessionId == request.betaSession { self.beta.setBusy(nil) }
                    self.recordingBar.showResult(L10n.text("处理未完成，请重试或忽略。"), warning: true)
                    self.setHint(L10n.text("处理未完成，请重试或忽略。"), warning: true)
                    self.presentReviewedCandidate(request)
                    self.applyState()
                    self.updateIdleBar()
                    return
                }
                self.finishRequest(resolved, appBundleId: request.appBundleId, language: request.language, strength: request.strength,
                                   audioPath: nil, seconds: nil, field: request.field, insert: request.insert,
                                   llm: usedRoute ?? request.llm, variants: request.variants, betaSession: request.betaSession,
                                   translateTo: request.translateTo, preview: request.preview)
                }
            }
        }
    }

    func reviewHistoryEntry(id: String) {
        guard let entry = HistoryStore.shared.entries.first(where: { $0.id == id }), let review = entry.qualityReview else { return }
        presentQualityReview(entry, review: review, historyID: entry.id, insert: false, field: nil, showsCapsule: false)
    }

    private func presentQualityReview(_ entry: LocalHistoryEntry, review: QualityReview, historyID: String?, insert: Bool,
                                      field: FocusedField?, showsCapsule: Bool, preview: TranslationPreview? = nil) {
        quantityReview.show(id: entry.id, review: review, copiesResult: !insert, isTranslation: entry.task == "translation",
                            showsPreview: preview != nil) { [weak self] choice in
            guard let self else { return false }
            guard self.phase == .idle else {
                self.setHint(L10n.text("请先完成或取消当前操作。"), warning: true)
                self.applyState()
                return false
            }
            let isOriginal: Bool
            let selected: String
            switch choice {
            case .original: isOriginal = true; selected = review.original
            case .candidate(let edited): isOriginal = false; selected = edited
            }
            if let historyID {
                HistoryStore.shared.update(id: historyID) {
                    $0.raw = review.original; $0.text = selected
                    $0.fallback = isOriginal; $0.fallbackReason = isOriginal ? entry.fallbackReason : nil
                    $0.qualityReview = nil
                }
            }
            if let preview {
                let state: SelectionBubble = isOriginal ? .failed(L10n.text("原始识别"), partial: selected) : .done(selected)
                self.showTranslation(state, preview: preview)
                self.setHint(nil)
                self.applyState()
            } else if insert {
                let counts = DictationStats.countWords(selected)
                ActivityLog.shared.record(words: counts.cjk + counts.latin, latinWords: counts.latin, seconds: entry.seconds,
                                          typingSeconds: Double(counts.cjk) + Double(counts.latin) * 1.5)
                self.insertText(selected, fallback: isOriginal, entryId: historyID,
                                appBundleId: entry.app ?? "", field: field, showsCapsule: showsCapsule,
                                offersHistoryRecovery: historyID != nil)
            } else {
                Inserter.shared.setString(selected)
                self.setHint(L10n.text("结果已复制"))
                self.applyState()
            }
            return true
        }
    }

    static func reviewNeedsRetry(_ outcome: Result<DictateResponse, Error>) -> Bool {
        switch outcome {
        case .failure: return true
        case .success(let response):
            if response.qualityReview != nil { return false }
            if response.fallbackReason == "fact-check-unavailable", !response.insertableText.isEmpty { return false }
            return response.fallback || (!response.betaWaiting && response.insertableText.isEmpty)
        }
    }

    private lazy var advisor = ModelAdvisor(client: client)

    func finishRequest(_ outcome: Result<DictateResponse, Error>, appBundleId: String, language: String,
                       strength: String, audioPath: String?, preSealedAudio: Bool = false, seconds: Double?, field: FocusedField?, insert: Bool,
                       llm: LLMRoute? = nil, variants: String? = nil, copyResult: Bool = false,
                       betaSession: String? = nil, betaInfo: BetaInfo? = nil, translateTo: String? = nil, baseline: String? = nil,
                       reviewContext: Data? = nil, reviewTranslatePrompt: String? = nil,
                       usesOnlineASR: Bool = false, take: RecordingBar.Take? = nil, preview: TranslationPreview? = nil,
                       failedRecognition: OnlineASRProvider? = nil, speechModelID: String? = nil,
                       retryEntryID: String? = nil, recoveringFailure: Bool = false, stoppedAt: TimeInterval? = nil,
                       keepRawOnlyInHistory: Bool = false) {
        let insert = insert && preview == nil
        unregisterEscape()
        captureTake = nil
        let generation = progressID
        let showRequestResult: (String, Bool) -> Void = { [weak self] text, warning in
            guard let self, preview == nil, take == nil, self.progressID == generation, self.phase == .idle else { return }
            self.recordingBar.showResult(text, warning: warning)
        }
        var adoptedPreSealedAudio = false
        // Retained audio is sealed before a History row owns it.
        defer {
            if let path = audioPath {
                if preSealedAudio {
                    if !adoptedPreSealedAudio {
                        try? FileManager.default.removeItem(atPath: path)
                    }
                } else if !path.hasSuffix(".sealed") {
                    try? FileManager.default.removeItem(atPath: path)
                }
            }
        }
        phase = .idle
        recordingStartedAt = nil
        pendingField = nil
        defer {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in self?.updateIdleBar() }
        }
        switch outcome {
        case .success(let resp):
            let animatePaste = insert && resp.beta == nil && resp.qualityReview == nil && !resp.noiseSuspected
                && !resp.insertableText.isEmpty && recordingBar.canAnimatePaste
            let keepsHistory = Self.keepsHistory(translateTo: translateTo ?? preview?.target, response: resp)
            let quietNoise = resp.noiseSuspected && keepsHistory && strength != VoiceStrength.promptbeta.rawValue
            func saveToHistory(_ entry: LocalHistoryEntry) -> String? {
                guard keepsHistory else { return nil }
                var entry = entry
                if recoveringFailure, let retryEntryID {
                    guard let previous = history.entries.first(where: { $0.id == retryEntryID }) else { return nil }
                    entry.id = previous.id
                    entry.ts = previous.ts
                    entry.audioPath = previous.audioPath
                    history.update(id: previous.id) { $0 = entry }
                    return entry.id
                }
                if preSealedAudio, let path = audioPath, history.persistenceProblem == nil {
                    entry.audioPath = path
                    adoptedPreSealedAudio = true
                } else {
                    entry.audioPath = audioPath.flatMap { Self.retainAudioForHistory($0, canPersist: history.persistenceProblem == nil) }
                }
                history.add(entry)
                return entry.id
            }
            if !keepRawOnlyInHistory {
                if resp.insertableText.isEmpty && resp.beta == nil && resp.qualityReview == nil && !resp.noiseSuspected {
                    take?.cancel()
                } else if resp.qualityReview == nil && !animatePaste && !quietNoise {
                    take?.done()
                }
            }
            if !usesOnlineASR {
                serviceUp = true
                model.serviceProblem = ""
            }
            if keepRawOnlyInHistory {
                let rawText = resp.noiseSuspected ? "" : resp.raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if rawText.isEmpty {
                    let notice = L10n.text("长时间无声音，已自动结束")
                    if let take { take.failed(notice) }
                    else { showRequestResult(notice, true) }
                    setHint(notice, warning: true)
                    applyState()
                    return
                }
                var entry = LocalHistoryEntry(id: HistoryStore.newID(), ts: Date(), app: appBundleId,
                                              language: language, strength: strength,
                                              raw: rawText, text: rawText, fallback: true,
                                              fallbackReason: "silence-timeout", model: resp.model ?? resp.provider,
                                              msTotal: resp.ms?.total, audioPath: nil, inserted: false,
                                              seconds: seconds)
                entry.task = "dictation"
                entry.variants = variants
                _ = saveToHistory(entry)
                let notice = L10n.text("静音已结束，原文已存历史")
                if let take { take.failed(notice) }
                else { showRequestResult(notice, true) }
                setHint(L10n.text("长时间无声音，已自动结束，原文已保留在历史"), warning: true)
                applyState()
                return
            }
            if let review = resp.qualityReview {
                if preview != nil { translationPanel.hide() }
                // The pending history row has no text: neither the transcript nor
                // the model draft can be pasted through “paste last” before review.
                var entry = LocalHistoryEntry(id: HistoryStore.newID(), ts: Date(), app: appBundleId,
                                              language: language, strength: strength, raw: "", text: "",
                                              fallback: true, fallbackReason: resp.fallbackReason ?? "fact-review", model: resp.model,
                                              msTotal: resp.ms?.total, audioPath: nil, inserted: false, seconds: seconds)
                entry.task = keepsHistory ? resp.task : "translation"
                entry.variants = variants
                entry.qualityReview = review
                let historyID = saveToHistory(entry)
                let notice = L10n.text("整理结果需要核对")
                if let take { take.needsReview(notice) }
                else if preview == nil { recordingBar.showResult(notice, warning: true, requiresReview: true) }
                setHint(notice, warning: true)
                presentQualityReview(entry, review: review, historyID: historyID, insert: insert, field: field,
                                     showsCapsule: take == nil, preview: preview)
                applyState()
                return
            }
            if resp.noiseSuspected {
                if preview != nil { translationPanel.hide() }
                let candidate = resp.noiseCandidate ?? ""
                let repeated = resp.fallbackReason == "recognition-repetition"
                if betaSession != nil, beta.pending?.sessionId == betaSession { beta.setBusy(nil) }
                // A saved recognition candidate is explicitly marked uninserted.
                var entry = LocalHistoryEntry(id: HistoryStore.newID(), ts: Date(), app: appBundleId,
                                              language: language, strength: strength, raw: candidate, text: candidate,
                                              fallback: true, fallbackReason: resp.fallbackReason, model: resp.model,
                                              msTotal: resp.ms?.total, audioPath: nil, inserted: false,
                                              seconds: seconds)
                entry.task = resp.task
                entry.variants = variants
                entry.translated = translateTo
                let historyID = saveToHistory(entry)
                if quietNoise {
                    let notice = historyID != nil
                        ? L10n.text("这段录音没听清，未粘贴。可在历史里查看。")
                        : L10n.text("这段录音没听清，未粘贴。")
                    if let take { take.failed(notice) }
                    else { showRequestResult(notice, true) }
                    setHint(notice, warning: true)
                    applyState()
                    return
                }
                showRequestResult(L10n.text("识别结果待查看，未自动输入"), true)
                setHint(L10n.text("请查看识别原文，或忽略后重新说。"), warning: true)
                presentReviewedCandidate(ReviewedRequest(text: candidate, repeated: repeated, appBundleId: appBundleId,
                    language: language, strength: strength, field: field, insert: insert, llm: llm, variants: variants,
                    betaSession: betaSession, betaInfo: betaInfo, translateTo: translateTo, baseline: baseline,
                    context: reviewContext, translatePrompt: reviewTranslatePrompt, preview: preview))
                applyState()
                return
            }
            if let sessionId = resp.beta?.sessionId, let info = resp.beta {
                beta.accept(info: info, sessionId: sessionId, llm: llm, language: language,
                            variants: variants, appBundleId: appBundleId, field: field, copyResult: copyResult)
                if take == nil { recordingBar.hide() }
                showBetaQuestions()
                setHint(L10n.text("提示词模式：继续补充或生成"))
                applyState()
                return
            }
            // The answer to Prompt Beta's questions: the prompt goes where the request was made.
            var appBundleId = appBundleId, field = field, insert = insert, copied = false
            if let pending = betaPending, strength == VoiceStrength.promptbeta.rawValue, resp.translated == nil {
                appBundleId = pending.appBundleId
                field = pending.field
                if pending.copyResult { insert = false; copied = true }
                beta.clear()
            }
            let heldCleanup = keepsHistory && translateTo == nil && resp.beta == nil
                && strength != VoiceStrength.promptbeta.rawValue && (resp.fallback || (resp.text.isEmpty && !resp.raw.isEmpty))
            let spoken = heldCleanup ? "" : resp.insertableText
            let text = keepsHistory && strength != VoiceStrength.promptbeta.rawValue && resp.beta == nil
                ? Vocabulary.applying(settings.vocabularyReplacements, to: spoken)
                : spoken
            var entry = LocalHistoryEntry(id: HistoryStore.newID(), ts: Date(), app: appBundleId,
                                          language: language, strength: strength,
                                          raw: resp.raw, text: text, fallback: resp.fallback,
                                          fallbackReason: resp.fallbackReason, model: resp.model,
                                          msTotal: resp.ms?.total, audioPath: nil, inserted: false,
                                          seconds: seconds)
            entry.model = resp.model ?? resp.provider
            entry.translated = resp.translated
            entry.corrections = resp.corrections
            entry.intention = resp.intention
            entry.usedBackupModel = resp.switchedProvider ? true : nil
            entry.variants = variants
            entry.task = resp.task
            if heldCleanup {
                entry.fallback = true
                entry.task = "dictation"
                entry.fallbackReason = resp.fallbackReason ?? "cleanup-unavailable"
            }
            let previousEntry = recoveringFailure ? retryEntryID.flatMap { id in history.entries.first(where: { $0.id == id }) } : nil
            let preservePreviousText = heldCleanup && previousEntry?.text.isEmpty == false
            if preservePreviousText {
                let code = resp.fallbackReason ?? "cleanup-unavailable"
                let notice = Self.cleanupFailureNotice(code: code, offline: NetworkReachability.shared.isOffline)
                if let take { take.failed(notice) }
                else {
                    showRequestResult(notice, true)
                    HubFeedback.shared.show(notice)
                }
                setHint(notice, warning: true)
                applyState()
                return
            }
            let historyID = saveToHistory(entry)
            if heldCleanup {
                let code = entry.fallbackReason ?? "cleanup-unavailable"
                let notice = Self.cleanupFailureNotice(code: code, offline: NetworkReachability.shared.isOffline)
                if let take { take.failed(notice) }
                else {
                    showRequestResult(notice, true)
                    HubFeedback.shared.show(notice)
                }
                setHint(notice, warning: true)
                applyState()
                return
            }
            if let preview {
                let state = TranslationPreview.result(outcome)
                if case .failed(let message, _) = state {
                    setHint(message, warning: true)
                } else {
                    setHint(nil)
                }
                showTranslation(state, preview: preview)
                applyState()
                return
            }
            // The end of 提示词模式: which of this app's models suits the finished prompt.
            if strength == VoiceStrength.promptbeta.rawValue, !text.isEmpty, !resp.fallback, resp.translated == nil,
               settings.recommendModel, let route = llm ?? settings.activeLLMRoute {
                advisor.recommend(task: text, appBundleId: appBundleId, field: field, route: route)
            }
            if text.isEmpty {
                showRequestResult(L10n.text("没有识别到内容"), true)
                setHint(L10n.text("没有识别到内容"), warning: true)
                applyState()
                return
            }
            let failedHint: String
            if resp.fallbackReason == "fact-check-unavailable" {
                failedHint = L10n.text("未能核对整理结果，已使用原文。")
            } else {
                failedHint = resp.translated != nil ? L10n.text("翻译失败，已插入原文。") : L10n.text("已用原文（整理失败）")
            }
            setHint(resp.fallback ? failedHint : nil, warning: resp.fallback)
            if insert {
                let counts = DictationStats.countWords(text)
                ActivityLog.shared.record(words: counts.cjk + counts.latin, latinWords: counts.latin, seconds: seconds,
                                          typingSeconds: Double(counts.cjk) + Double(counts.latin) * 1.5)
                let effortHint = !resp.fallback ? resp.effortHint?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
                let deliver = { [weak self] in
                    self?.insertText(text, fallback: resp.fallback, entryId: historyID, appBundleId: appBundleId, field: field,
                                     showsCapsule: take == nil && !animatePaste, offersHistoryRecovery: keepsHistory,
                                     stoppedAt: stoppedAt, effortHint: effortHint)
                }
                // The text never waits for the animation: it lands first and the finale plays beside it.
                deliver()
                if animatePaste { recordingBar.finishWithPasteFinale() }
            } else {
                host.copyRetryResult(text)
                showRequestResult(text, resp.fallback)
                setHint(copied ? L10n.text("提示词已复制") : L10n.text("重试完成，结果已复制"))
                applyState()
            }
        case .failure(let error):
            if let preview { showTranslation(TranslationPreview.result(outcome), preview: preview) }
            let d = error as? ServiceError
            if case .http(410, _, _)? = d, betaPending != nil {
                take?.failed(L10n.text("问题已过期，请重新说需求"))
                dropBeta(notify: false)
                showRequestResult(L10n.text("问题已过期，请重新说需求"), true)
                setHint(L10n.text("问题已过期，请重新说需求"), warning: true)
                applyState()
                return
            }
            DiagnosticsLog.write("dictate.fail", ["error": d?.description ?? error.localizedDescription,
                                                  "ownKey": settings.activeLLMRoute == nil ? "no" : "yes"])
            let classification: (kind: RecognitionFailure, code: String)?
            if let provider = failedRecognition {
                let raw = OnlineASR.recognitionFailure(error, provider: provider)
                if provider != .local && NetworkReachability.shared.isOffline && raw.kind == .temporary {
                    classification = (.temporary, "offline")
                } else {
                    classification = raw
                }
            } else {
                classification = nil
            }
            let kind = classification?.kind
            if d?.serviceUnavailable == true, kind != .configuration {
                serviceUp = false
                scheduleHealthRetry()
            }
            if let provider = failedRecognition, let classification, classification.kind != .cancelled {
                DiagnosticsLog.write("dictation.asr.final-failure", ["code": classification.code, "status": provider.rawValue])
                let retained = saveRecognitionFailure(classification.kind, provider: provider, speechModelID: speechModelID,
                    audioPath: audioPath, preSealedAudio: preSealedAudio, appBundleId: appBundleId, language: language, strength: strength, seconds: seconds,
                    retryEntryID: retryEntryID)
                if retained && preSealedAudio { adoptedPreSealedAudio = true }
                let notice: String
                if classification.code == "offline" {
                    notice = retained
                        ? L10n.text("网络未连接，录音已存历史")
                        : L10n.text("网络未连接，已停止（offline）")
                } else if retained {
                    notice = L10n.text("听写失败，可在历史中重试（{0}）", classification.code)
                } else {
                    notice = "\(classification.kind.message)（\(classification.code)）"
                }
                if let take { take.failed(notice) }
                else { showRequestResult(notice, true) }
                setHint(notice, warning: true)
                applyState()
                return
            }
            let notice = usesOnlineASR || serviceUp ? L10n.text("听写失败") : L10n.text("本地服务未就绪")
            if let take { take.failed(notice) }
            else { showRequestResult(notice, true) }
            if betaPending != nil { showBetaQuestions() }
            setHint(L10n.text("听写失败：") + (d?.description ?? error.localizedDescription), warning: true)
            applyState()
        }
    }

    private func saveRecognitionFailure(_ kind: RecognitionFailure, provider: OnlineASRProvider,
                                        speechModelID: String?, audioPath: String?, preSealedAudio: Bool = false, appBundleId: String,
                                        language: String, strength: String, seconds: Double?, retryEntryID: String?) -> Bool {
        guard settings.historyRetention.seconds != 0 else { return false }
        let failure = FailedDictation(kind: kind, provider: provider)
        if let retryEntryID {
            guard let previous = history.entries.first(where: { $0.id == retryEntryID }) else { return false }
            // A failed retry of an older successful entry leaves its text intact.
            if previous.recognitionFailure != nil {
                history.update(id: retryEntryID) { $0.recognitionFailure = failure }
            }
            return previous.retryAudioURL() != nil
        }
        let retained: String?
        if preSealedAudio, let path = audioPath, settings.keepAudio24h, history.persistenceProblem == nil {
            retained = path
        } else {
            retained = audioPath.flatMap {
                Self.retainAudioForHistory($0, canPersist: settings.keepAudio24h && history.persistenceProblem == nil)
            }
        }
        var entry = LocalHistoryEntry(id: HistoryStore.newID(), ts: Date(), app: appBundleId,
                                      language: language, strength: strength, raw: "", text: "", fallback: false,
                                      fallbackReason: nil, model: speechModelID ?? provider.label, msTotal: nil,
                                      audioPath: retained, inserted: false, seconds: seconds)
        entry.task = "dictation"
        entry.recognitionFailure = failure
        history.add(entry)
        return retained != nil
    }

    // MARK: insertion

    func insertText(_ text: String, fallback: Bool, entryId: String?, appBundleId: String, field: FocusedField?,
                    showsCapsule: Bool = true, offersHistoryRecovery: Bool = true, showsDeliveryErrors: Bool = false,
                    stoppedAt: TimeInterval? = nil, effortHint: String? = nil) {
        let generation = progressID
        let text = Delivery.prepare(text, appBundleId: appBundleId, field: field)
        Delivery.deliver(text, appBundleId: appBundleId, field: field, onWaiting: { [weak self] _ in
            guard let self, self.progressID == generation, self.phase == .idle else { return }
            if showsCapsule { self.recordingBar.showResult(L10n.text("回到原来的位置后自动放入"), warning: false) }
            self.setHint(L10n.text("文字已整理好，回到开始听写的位置后会自动放入。"))
            self.applyState()
        }) { [weak self] outcome in
            guard let self = self else { return }
            if case .pasted(let result) = outcome {
                if let id = entryId { HistoryStore.shared.update(id: id) { $0.inserted = result.ok } }
                if result.ok, let stoppedAt {
                    let ms = Int((ProcessInfo.processInfo.systemUptime - stoppedAt) * 1000)
                    DiagnosticsLog.write("dictation.stop-to-paste", ["ms": String(ms)])
                }
            }
            guard self.progressID == generation, self.phase == .idle else { return }
            switch outcome {
            case .pasted(let result):
                if !result.ok {
                    self.notPasted(entryId, L10n.text("未能写入"), result.message,
                                   showsCapsule: showsCapsule || showsDeliveryErrors, offersHistoryRecovery: offersHistoryRecovery)
                    return
                }
                self.setHint(result == .pasted ? (fallback ? self.hint : nil) : result.message)
                if showsCapsule { self.recordingBar.showResult(text, warning: fallback) }
                if let effortHint, !effortHint.isEmpty, !fallback {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
                        guard self.progressID == generation, self.phase == .idle,
                              NSWorkspace.shared.frontmostApplication?.bundleIdentifier == appBundleId else { return }
                        let title = field?.context.windowTitle ?? ""
                        guard !title.isEmpty else { EffortCaretTag.shared.show(effortHint); return }
                        // The app is busy taking the paste: ask it off the main thread, or the finale stutters.
                        DispatchQueue.global(qos: .userInitiated).async {
                            guard FieldContextReader.windowTitle(ofApp: appBundleId) == title else { return }
                            DispatchQueue.main.async {
                                guard self.progressID == generation, self.phase == .idle else { return }
                                EffortCaretTag.shared.show(effortHint)
                            }
                        }
                    }
                }
                self.applyState()
            case .appChanged:
                self.notPasted(entryId, L10n.text("没有回到原应用"), L10n.text("等了一会儿没有回到原来的应用，未粘贴。"),
                               showsCapsule: showsCapsule || showsDeliveryErrors, offersHistoryRecovery: offersHistoryRecovery)
            case .fieldLost:
                self.notPasted(entryId, L10n.text("没有回到原输入框"), L10n.text("等了一会儿没有回到原来的输入框，未粘贴。"),
                               showsCapsule: showsCapsule || showsDeliveryErrors, offersHistoryRecovery: offersHistoryRecovery)
            case .superseded:
                if let id = entryId { HistoryStore.shared.update(id: id) { $0.inserted = false } }
            }
        }
    }

    /// Nothing was pasted: say why, and how to paste it from History.
    private func notPasted(_ entryId: String?, _ short: String, _ long: String, showsCapsule: Bool, offersHistoryRecovery: Bool) {
        if let id = entryId { HistoryStore.shared.update(id: id) { $0.inserted = false } }
        guard offersHistoryRecovery else {
            if showsCapsule { recordingBar.showResult(short, warning: true) }
            setHint(long, warning: true)
            applyState()
            return
        }
        let paste = settings.hotkeyPasteLast
        let key = paste.enabled ? HotKeyCentre.describe(keyCode: paste.keyCode, modifiers: paste.modifiers) : ""
        if showsCapsule {
            recordingBar.showResult(short + (key.isEmpty ? L10n.text("，未粘贴 · 见历史") : L10n.text("，未粘贴 · 按 ") + key + L10n.text(" 贴到这里")),
                                    warning: true)
        }
        setHint(long + (key.isEmpty ? L10n.text("文字在历史里。") : L10n.text("按 ") + key + L10n.text(" 贴到这里。历史里也有。")),
                warning: true)
        applyState()
    }

    /// "Paste last transcript": re-insert the newest entry at the cursor.
    func pasteLast() {
        guard phase == .idle, let last = history.lastPasteCandidate, !last.displayText.isEmpty else {
            NSSound.beep()
            return
        }
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        insertText(last.displayText, fallback: last.fallback, entryId: nil, appBundleId: app, field: FieldContextReader.capture(bundleId: app))
    }

    // MARK: helpers

    /// One timer for both the menu and the waveform.
    func startTick() {
        stopTick()
        let take = captureTake
        let timer = Timer(timeInterval: VoiceCaptureMeter.interval, repeats: true) { [weak self] _ in
            guard let self, self.phase == .recording, self.captureTake === take else { return }
            let voice = self.recorder.voiceLevel()
            take?.level(voice, elapsed: self.recorder.elapsed)
            if self.recorder.demoPCM == nil,
               self.silenceAutoStop.update(voiceLevel: voice, at: ProcessInfo.processInfo.systemUptime) {
                DiagnosticsLog.write("recording.silence-auto-stop", [
                    "elapsed": String(Int(self.recorder.elapsed.rounded())),
                    "timeout": String(Int(self.silenceAutoStop.timeoutSeconds)),
                ])
                self.stopRecording(auto: true, silenceTimeout: true)
                return
            }
            let second = Int(self.recorder.elapsed)
            if second != self.lastTickedSecond {
                self.lastTickedSecond = second
                self.applyState()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    func stopTick() {
        tickTimer?.invalidate()
        tickTimer = nil
        lastTickedSecond = -1
    }

    private func playStopSound() {
        if settings.soundEnabled { StartChime.play(start: false) }
    }

    // MARK: Prompt Beta

    static func hasText(_ text: String?) -> Bool {
        !(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The onboarding's sample: a prompt starts 提示词模式 as its draft, with nothing said yet.
    /// There is no field to paste into, so the finished prompt is copied.
    func startBreakdown(_ text: String, appBundleId: String) {
        guard phase == .idle else { NSSound.beep(); return }
        guard let route = settings.activeLLMRoute else { setHint(L10n.text("请先配置可用的整理模型。"), warning: true); applyState(); return }
        if betaPending != nil { beta.cancel() }
        sendBetaText(text, session: nil, source: "selection", appBundleId: appBundleId, route: route, language: settings.language,
                     variants: settings.variantsHeader, copyResult: true)
    }

    /// A typed or chosen answer to the open questions (the quick choices in the panel).
    func answerBeta(_ text: String) {
        guard phase == .idle, let pending = betaPending else { return }
        beta.setBusy(L10n.text("正在更新…"))
        sendBetaText(text, session: pending.sessionId, source: nil, appBundleId: pending.appBundleId, route: pending.llm, language: pending.language, variants: pending.variants)
    }

    private func sendBetaText(_ text: String, session: String?, source: String?, appBundleId: String, route: LLMRoute?, language: String,
                              variants: String?, copyResult: Bool = false) {
        phase = .thinking
        registerEscape()
        recordingBar.showThinking(detail: "", activity: .prompt)
        applyState()
        let strength = VoiceStrength.promptbeta.rawValue
        let generation = UUID(); progressID = generation
        let canFailOver = route != nil && settings.hasConfiguredBackupProviders
        let formulaFormat = settings.formulaFormat
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let outcome = Result { try self.client.polishSync(text: text, language: language, strength: strength, llm: route, translateTo: nil, variants: variants, formulaFormat: formulaFormat,
                                                              betaSession: session, source: source, hasConfiguredBackups: canFailOver) }
            DispatchQueue.main.async {
                guard self.progressID == generation else { return }
                self.withBackupIfNeeded(outcome, generation: generation, language: language, strength: strength,
                    translateTo: nil, variants: variants, formulaFormat: formulaFormat, context: nil, baseline: nil,
                    appBundleId: appBundleId, translatePrompt: nil, currentRoute: route, betaSession: session,
                    source: source, originalText: text) { resolved, usedRoute in
                    self.finishRequest(resolved, appBundleId: appBundleId, language: language, strength: strength, audioPath: nil, seconds: nil,
                                       field: nil, insert: false, llm: usedRoute ?? route, variants: variants, copyResult: copyResult)
                }
            }
        }
    }

    func showBetaQuestions() {
        beta.show(hotkey: assistantKeyLabel)
    }

    /// 生成: write the prompt now, with the chosen answers not sent yet; unanswered points stay unconfirmed.
    func finishBetaWithoutAnswers(answer: String? = nil) {
        guard phase == .idle, let pending = betaPending else { return }
        beta.hide()
        phase = .thinking
        registerEscape()
        recordingBar.showThinking(detail: "", activity: .prompt)
        applyState()
        let llm = pending.llm
        let language = pending.language
        let variants = pending.variants
        let generation = UUID(); progressID = generation
        let canFailOver = llm != nil && settings.hasConfiguredBackupProviders
        let formulaFormat = settings.formulaFormat
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let outcome = Result { try self.client.betaSync(sessionId: pending.sessionId, skip: true,
                                                            appBundleId: pending.appBundleId, llm: llm,
                                                            variants: variants, formulaFormat: formulaFormat, answer: answer, hasConfiguredBackups: canFailOver) }
            DispatchQueue.main.async {
                guard self.progressID == generation else { return }
                self.withBackupIfNeeded(outcome, generation: generation, language: language, strength: VoiceStrength.promptbeta.rawValue,
                    translateTo: nil, variants: variants, formulaFormat: formulaFormat, context: nil, baseline: nil,
                    appBundleId: pending.appBundleId, translatePrompt: nil, currentRoute: llm, betaSession: pending.sessionId,
                    originalText: answer ?? "", betaSkip: true) { resolved, usedRoute in
                self.finishRequest(resolved, appBundleId: pending.appBundleId, language: language,
                                   strength: VoiceStrength.promptbeta.rawValue, audioPath: nil, seconds: nil,
                                   field: pending.field, insert: true, llm: usedRoute ?? llm, variants: variants)
                }
            }
        }
    }

    /// Close the questions; the service forgets the session too.
    func dropBeta(notify: Bool) {
        guard betaPending != nil else { return }
        beta.cancel()
        if notify {
            setHint(L10n.text("已取消"))
            applyState()
        }
    }

    // MARK: 翻译 of selected text

    /// The shortcut translates only the selection and shows the result beside it.
    func translateSelection(_ field: FocusedField, to target: String) {
        guard phase == .idle else { NSSound.beep(); return }
        let preview = TranslationPreview.selected(field, to: target)
        translationPanel.hide()
        let text = field.selection
        idleBar.hide()
        recordingBar.flashSelectionCount(for: text)
        guard let route = settings.activeLLMRoute else {
            showTranslation(.failed(L10n.text("请先配置可用的整理模型。"), partial: nil), preview: preview)
            return
        }
        cancelToast.finish()
        phase = .thinking
        registerEscape()
        let language = settings.language, variants = settings.variantsHeader
        let generation = UUID(); progressID = generation
        showTranslation(.loading, preview: preview, whileRunning: generation)
        applyState()
        let ownPrompt = settings.customTranslatePrompt
        let canFailOver = settings.hasConfiguredBackupProviders
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let outcome = Result { try self.client.polishSync(text: text, language: language, strength: "prompt", llm: route,
                                                              translateTo: target, variants: variants, translatePrompt: ownPrompt, hasConfiguredBackups: canFailOver) }
            DispatchQueue.main.async {
                guard self.progressID == generation else { return }
                self.withBackupIfNeeded(outcome, generation: generation, language: language, strength: "prompt",
                    translateTo: target, variants: variants, context: nil, baseline: nil,
                    appBundleId: field.bundleId, translatePrompt: ownPrompt, currentRoute: route, originalText: text, showsCapsule: false) { resolved, usedRoute in
                    self.finishRequest(resolved, appBundleId: field.bundleId, language: language, strength: "prompt", audioPath: nil,
                                       seconds: nil, field: nil, insert: false, llm: usedRoute ?? route, variants: variants,
                                       translateTo: target, preview: preview)
                }
            }
        }
    }

    // MARK: In-place refinement of selected text

    /// Pressing the dictation shortcut with selected text refines wording in place without recording.
    func refineSelection(_ field: FocusedField) {
        guard phase == .idle else { NSSound.beep(); return }
        let text = field.selection
        guard Self.hasText(text) else { return }
        idleBar.hide()
        guard let route = settings.activeLLMRoute else {
            recordingBar.showResult(L10n.text("请先配置可用的整理模型。"), warning: true)
            setHint(L10n.text("请先配置可用的整理模型。"), warning: true)
            applyState()
            return
        }
        cancelToast.finish()
        Delivery.cancelWaiting()
        phase = .thinking
        registerEscape()
        let language = settings.language, variants = settings.variantsHeader
        let context = settings.readFieldContext ? field.context.encoded() : nil
        let generation = UUID(); progressID = generation
        let ticket = client.generationTicket()
        recordingBar.showThinking(detail: "")
        applyState()
        let canFailOver = settings.hasConfiguredBackupProviders
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let outcome = Result {
                try self.client.polishSync(text: text, language: language, strength: "prompt", llm: route,
                                           translateTo: nil, variants: variants, fieldContext: context,
                                           source: "selection", appHint: field.bundleId, task: "refine",
                                           generationTicket: ticket, hasConfiguredBackups: canFailOver)
            }
            DispatchQueue.main.async {
                guard self.progressID == generation else { return }
                self.withBackupIfNeeded(outcome, generation: generation, language: language, strength: "prompt",
                    translateTo: nil, variants: variants, context: context, baseline: nil,
                    appBundleId: field.bundleId, translatePrompt: nil, currentRoute: route,
                    source: "selection", originalText: text, task: "refine", showsCapsule: true) { resolved, usedRoute in
                    let shouldInsert = (try? resolved.get().fallback) != true
                    self.finishRequest(resolved, appBundleId: field.bundleId, language: language, strength: "prompt",
                                       audioPath: nil, seconds: nil, field: field, insert: shouldInsert,
                                       llm: usedRoute ?? route, variants: variants)
                }
            }
        }
    }
}
