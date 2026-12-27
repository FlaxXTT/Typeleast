import AppKit
import AVFoundation
import Carbon.HIToolbox
import LocalAuthentication
import ServiceManagement
import UniformTypeIdentifiers

// AppDelegate.swift - lifecycle, hotkeys, windows and the actions the UI calls.
// DictationController owns recording, service requests and insertion.
// The local service is started and watched by ServiceManager.swift.
// The app never activates itself during dictation; only opening its own windows does.

final class AppDelegate: NSObject, NSApplicationDelegate, MenuActionTarget, AppActions {
    let menuController = MenuController()
    let mainMenu = MainMenu()
    let recorder = Recorder(metersVoice: true)
    /// Floating capsule shown while listening and thinking.
    let recordingBar = RecordingBar()
    private lazy var recordingHints = RecordingHints(settings: settings) { [weak self] in self?.phase == .idle }
    private var wasDictationIdle = true
    let selectionTranslator = SelectionTranslator()
    private var readingShortcutSelection = false
    /// Resting bar at the bottom of the screen ("show voice bar").
    let idleBar = IdleBar()
    let settings = Settings.shared
    let client = ServiceClient.shared
    let model = AppModel(loadCacheImmediately: false)
    lazy var updates = UpdateController(host: .init(
        busyReason: { [weak self] in
            guard let self else { return nil }
            return UpdateController.blockingReason(practiceBusy: self.onboarding.practice.busy,
                phase: self.phase, promptPending: self.betaPending != nil, meetingBusy: self.model.meeting.busy)
        },
        dialogWindow: { [weak self] in
            self?.hub.updateDialogWindow ?? NSApp.keyWindow ?? NSApp.mainWindow
        },
        showAvailable: { [weak self] in self?.menuController.setUpdateAvailable($0) },
        willQuit: { [weak self] in
            self?.recorder.cancel()
            self?.hub.prepareForUpdate()
        }))
    lazy var hub = HubWindowController(model: model)
    lazy var onboarding = OnboardingWindowController(model: model)
    lazy var dictation = DictationController(host: .init(
        settings: settings, client: client, model: model, beta: beta,
        recorder: recorder, recordingBar: recordingBar, idleBar: idleBar,
        applyState: { [weak self] in self?.applyState() },
        updateIdleBar: { [weak self] in self?.updateIdleBar() },
        setHint: { [weak self] in self?.setHint($0, warning: $1) },
        hint: { [weak self] in self?.hint },
        registerEscape: { [weak self] in self?.registerEscape() },
        unregisterEscape: { [weak self] in self?.unregisterEscape() },
        showSettings: { [weak self] in self?.hub.show(page: .settings) },
        scheduleHealthRetry: { [weak self] in self?.scheduleHealthRetry() },
        requestCredentialUnlock: { [weak self] in self?.unlockCredentials() }))
    var phase: AppPhase { dictation.phase }
    var betaPending: BetaPending? { beta.pending }
    /// A test run beside the real app leaves the global hotkeys and Fn to it.
    var skipGlobalHotkeys = false
    private let instanceLock = InstanceLock()
    private let betaPanel = BetaPanel()
    private let skillInvocation = SkillInvocationPanel()
    private var skillInvocationWhileHeld = false
    lazy var beta: BetaController = {
        betaPanel.onContinue = { [weak self] in self?.dictation.toggleAssistant() }
        betaPanel.onSkip = { [weak self] in self?.finishBetaWithoutAnswers(answer: $0) }
        betaPanel.onAnswer = { [weak self] in self?.dictation.answerBeta($0) }
        betaPanel.onCancel = { [weak self] in self?.dropBeta(notify: true) }
        return BetaController(host: .init(
            show: { [weak self] info, key, anchor in self?.betaPanel.show(info: info, hotkey: key, anchor: anchor) },
            hide: { [weak self] in self?.betaPanel.hide() },
            busy: { [weak self] in self?.betaPanel.setBusy($0) },
            cancel: { [client] pending in
                DispatchQueue.global(qos: .utility).async {
                    _ = try? client.betaSync(sessionId: pending.sessionId, skip: false,
                                            appBundleId: pending.appBundleId, llm: pending.llm)
                }
            }))
    }()
    var escRegistered = false
    var serviceUp: Bool { get { model.serviceUp } set { model.serviceUp = newValue } }
    var hint: String?
    var hintWarning = false
    var launchedAsLoginItem = false
    /// Re-checks the local service every few seconds while it looks down, so one
    /// failed check at launch (the service still starting) is never final.
    var healthRetryTimer: Timer?
    /// Polls quickly while the speech model loads or downloads, for the progress bar.
    private var progressPoll: DispatchWorkItem?
    private var pendingCredentialAction: (() -> Void)?
    private var pendingShortcut: (slot: String, work: DispatchWorkItem)?
    private var heldShortcutSlot: String?
    private var fnPressSpeculative = false
    private var pendingSelectionRefine: FocusedField?
    /// A Fn recording in a browser whose selection is still to be read once Fn is up.
    private var pendingBrowserSelection: BrowserSelectionCheck?
    private struct BrowserSelectionCheck {
        let bundle: String
        let pid: pid_t
        let capture: UUID
        let pressedAt: TimeInterval
    }
    private let healthRefresh = CoalescingRefresh<(HealthResponse, SpeechModelCatalog?, Bool)>()

    // MARK: lifecycle

    func applicationWillFinishLaunching(_ notification: Notification) {
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           event.eventID == AEEventID(kAEOpenApplication),
           event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem) {
            launchedAsLoginItem = true
        }
    }

    static let showHubNotification = Notification.Name("com.dsh.voice.showHub")

    func applicationDidFinishLaunching(_ notification: Notification) {
        // One TypeLeast at a time: two would fight over the hotkeys, the microphone and
        // the service. A second launch shows the first one's window and quits. A test run
        // with its own TYPELEAST_HOME may run beside it, without the global hotkeys.
        let isolatedTestRun = !(ProcessInfo.processInfo.environment["TYPELEAST_HOME"] ?? "").isEmpty
        if !isolatedTestRun, !instanceLock.acquire() {
            DistributedNotificationCenter.default().postNotificationName(AppDelegate.showHubNotification, object: nil,
                                                                         userInfo: nil, deliverImmediately: true)
            NSApp.terminate(nil)
            return
        }
        skipGlobalHotkeys = isolatedTestRun
        if !isolatedTestRun { DistributedNotificationCenter.default().addObserver(forName: AppDelegate.showHubNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reopenHub()
        } }
        #if TYPELEAST_DEV
        let environment = ProcessInfo.processInfo.environment
        let opensHome = environment["TYPELEAST_DEMO_WAV"] == nil && environment["TYPELEAST_SELFCHECK"] != "1"
        #else
        let opensHome = true
        #endif
        NSApp.appearance = configuredAppearance
        model.credentialsLocked = KeychainStore.requiresUnlock
        if opensHome, settings.onboardingDone, !launchedAsLoginItem { hub.openMainWindow() }
        if model.credentialsLocked, opensHome {
            authenticateCredentials(allowBiometryRecovery: false, interactive: false) { [weak self] _ in
                self?.beginUserCacheLoad(opensHome: opensHome)
            }
        } else {
            beginUserCacheLoad(opensHome: opensHome)
        }
    }

    private func beginUserCacheLoad(opensHome: Bool) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Resolve the legacy handoff before the history cache accesses its key.
            KeychainHandoff.restoreIfPresent()
            let history = HistoryStore.shared
            let activity = ActivityLog.shared
            if !activity.isStarted, history.persistenceProblem == nil {
                activity.seedIfNeeded(from: history.entries.filter { !$0.displayText.isEmpty }.map {
                    let counts = DictationStats.countWords($0.displayText)
                    return (date: $0.ts, words: counts.cjk + counts.latin)
                })
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.model.finishUserCacheLoad()
                self.hub.userCacheDidLoad()
                self.finishLaunch(opensHome: opensHome)
            }
        }
    }

    private func authenticateCredentials(allowBiometryRecovery: Bool, interactive: Bool = true,
                                         completion: @escaping (Bool) -> Void) {
        guard !model.credentialsUnlocking else { return }
        model.credentialsUnlocking = true
        model.credentialUnlockError = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await TouchIDVault.shared.unlock(allowBiometryRecovery: allowBiometryRecovery, interactive: interactive)
            } catch {
                let failure = error as NSError
                DiagnosticsLog.write("keychain.touch-id.fail", ["status": String(TouchIDVault.status(error)), "code": String(failure.code)])
                if interactive {
                    switch (error as? LAError)?.code {
                    case .userCancel, .systemCancel, .appCancel: break
                    case .biometryLockout:
                        self.model.credentialUnlockError = L10n.text("macOS 已锁定 Touch ID。点击解锁，按系统提示恢复。")
                    default: self.model.credentialUnlockError = L10n.text("Touch ID 解锁失败，请重试。")
                    }
                }
            }
            self.model.credentialsUnlocking = false
            let unlocked = TouchIDVault.shared.isUnlocked
            self.model.credentialsLocked = !unlocked
            if unlocked {
                DiagnosticsLog.write("keychain.touch-id.unlocked")
                self.model.refreshLLMKeyPresence()
                self.model.refreshOnlineASRKeyPresence()
            }
            AgentDiagnostics.publishStatusSnapshot()
            completion(unlocked)
        }
    }

    func unlockCredentials() {
        requestCredentialUnlock(allowBiometryRecovery: true)
    }

    private func requestCredentialUnlock(allowBiometryRecovery: Bool, completion: ((Bool) -> Void)? = nil) {
        guard phase == .idle else { completion?(false); return }
        guard model.userCacheReady else {
            if pendingCredentialAction == nil {
                pendingCredentialAction = { [weak self] in
                    self?.requestCredentialUnlock(allowBiometryRecovery: allowBiometryRecovery, completion: completion)
                }
            } else {
                completion?(false)
            }
            return
        }
        guard model.credentialsLocked else { completion?(true); return }
        guard !model.credentialsUnlocking else { completion?(false); return }
        authenticateCredentials(allowBiometryRecovery: allowBiometryRecovery) { [weak self] unlocked in
            guard let self, unlocked else { completion?(false); return }
            HistoryStore.shared.retryAfterUnlock()
            self.model.reloadHistory()
            self.applyState()
            completion?(true)
        }
    }

    func afterCredentialUnlockIfNeeded(_ needsCredentials: Bool, unavailable: (() -> Void)? = nil,
                                       perform action: @escaping () -> Void) {
        if !needsCredentials || !model.credentialsLocked { action(); return }
        let target = NSWorkspace.shared.frontmostApplication?.processIdentifier
        requestCredentialUnlock(allowBiometryRecovery: true) { [weak self] unlocked in
            guard let self else { unavailable?(); return }
            guard unlocked else {
                let notice = L10n.text("请先用 Touch ID 解锁钥匙串")
                self.recordingBar.showResult(notice, warning: true)
                self.setHint(notice, warning: true)
                self.applyState()
                unavailable?()
                return
            }
            // An authentication sheet may outlive the document originally selected.
            guard self.phase == .idle,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == target else {
                unavailable?()
                return
            }
            action()
        }
    }

    private func reopenHub() { hub.reopenMainWindow() }

    private func finishLaunch(opensHome: Bool) {
        model.actions = self
        menuController.target = self
        mainMenu.openSettings = { [weak self] in self?.menuOpenHub(.settings) }
        mainMenu.checkForUpdates = { [weak self] in self?.menuCheckForUpdates() }
        mainMenu.quit = { [weak self] in self?.menuQuit() }
        let bar = mainMenu.build()
        NSApp.mainMenu = bar.menu
        NSApp.windowsMenu = bar.windows
        NSApp.applicationIconImage = AppMark.image(size: 512)
        applyGeneralSettings()
        registerHotKeys()
        updates.scheduleChecks()

        FnKeyMonitor.shared.onPress = { [weak self] _ in self?.fnPressed() ?? false }
        FnKeyMonitor.shared.onPressSpoiled = { [weak self] in self?.fnPressSpoiled() }
        FnKeyMonitor.shared.onPressEnd = { [weak self] in self?.fnPressEnded() }
        FnKeyMonitor.shared.onTap = { [weak self] source in self?.fnTapped(sourceAtPress: source) }
        recordingBar.onCancel = { [weak self] in self?.cancelDictation() }
        recordingBar.onDismiss = { [weak self] in self?.updateIdleBar() }
        recordingBar.onStop = { [weak self] in self?.stopRecording() }
        startSelectionTranslator()
        idleBar.onClick = { [weak self] in self?.toggleDictation() }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(onSettingsChanged), name: Settings.didChange, object: nil)
        center.addObserver(self, selector: #selector(onHistoryChanged), name: HistoryStore.didChange, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(onWake), name: NSWorkspace.didWakeNotification, object: nil)
        // Granting Accessibility happens in System Settings; the app learns about it
        // when the user switches apps again.
        workspace.addObserver(self, selector: #selector(onAppActivated),
                              name: NSWorkspace.didActivateApplicationNotification, object: nil)
        if !skipGlobalHotkeys { recordingHints.start() }

        HistoryStore.shared.pruneAudio()
        // Retry recordings live five minutes: look once a minute, so none outlasts six.
        let audioTimer = Timer(timeInterval: 60, repeats: true) { _ in HistoryStore.shared.pruneAudio() }
        RunLoop.main.add(audioTimer, forMode: .common)
        HistoryStore.shared.applyRetention(settings.historyRetention)
        if !skipGlobalHotkeys {
            AgentDiagnostics.install(host: .init(settings: settings, client: client, model: model,
                                                 phase: { [weak self] in self?.phase ?? .idle }))
        }
        applyState()
        startService()
        let pendingAction = pendingCredentialAction
        pendingCredentialAction = nil
        pendingAction?()

        if settings.warmUpPill && !settings.needsPractice {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.recordingBar.warmUp()
                EffortCaretTag.shared.warmUp()
            }
        }
        StartChime.warmUp()

        #if TYPELEAST_DEV
        // Development builds only: these hooks let the environment drive the app (paste a
        // WAV into the front app, read the Keychain for a model check), so a release has none.
        // Demo mode for screen recordings: a synthetic-voice WAV replaces the
        // microphone and one dictation starts by itself after a short delay, into
        // whatever app is in front. No window of TypeLeast is shown.
        if let demoPath = ProcessInfo.processInfo.environment["TYPELEAST_DEMO_WAV"],
           let wav = FileManager.default.contents(atPath: demoPath), Wav.isCanonical(wav) {
            recorder.demoPCM = wav.subdata(in: 44 ..< wav.count)
            let delay = Double(ProcessInfo.processInfo.environment["TYPELEAST_DEMO_DELAY"] ?? "") ?? 4
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.toggleDictation() }
            return
        }

        if ProcessInfo.processInfo.environment["TYPELEAST_SELFCHECK"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.runSelfCheck() }
            return
        }
        #endif
        if !settings.onboardingDone {
            showOnboarding()
        } else if !launchedAsLoginItem, !opensHome {
            hub.openMainWindow()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // A demo recording shows only the voice bar over another app.
        if recorder.demoPCM != nil { return false }
        reopenHub()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) { hub.applicationDidBecomeActive() }

    func applicationDidHide(_ notification: Notification) { hub.applicationDidHide() }


    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        Inserter.shared.finishTemporaryPaste()
        recordingHints.stop()
        HubFeedback.shared.dismissAll()
        model.meeting.cancel()
        recorder.cancel()
        dictation.dropCancelledRecording()
        onboarding.practice.cancel()
        OutputMuter.shared.restoreSync()
        recordingBar.hide()
        idleBar.hide()
        FnKeyMonitor.shared.stop()
        HotKeyCentre.shared.unregisterAll()
        ServiceManager.shared.stop()
        // Retry recordings do not outlive the app.
        if model.userCacheReady { HistoryStore.shared.pruneAudio(olderThan: 0) }
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    #if TYPELEAST_DEV
    /// Non-invasive launch diagnostics (used by build/acceptance checks). Development builds only.
    func runSelfCheck() {
        // Own-API-key diagnostics, run inside the real bundle (where App Transport
        // Security and the app's Keychain identity apply). The key comes from the
        // environment and is never printed.
        if let base = ProcessInfo.processInfo.environment["TYPELEAST_LLMCHECK_URL"] {
            let env = ProcessInfo.processInfo.environment
            // "@keychain" uses the key saved for the current preset without printing it, and only
            // toward the address that preset already sends it to: never to an address from the environment.
            let keyArg = env["TYPELEAST_LLMCHECK_KEY"] ?? ""
            let sameAddress = base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == settings.llmBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let key = keyArg == "@keychain" ? (sameAddress ? settings.llmAPIKey : "") : keyArg
            if keyArg == "@keychain", !sameAddress { print("LLMCHECK key=refused (address differs from the saved preset)") }
            print("LLMCHECK key=" + (key.isEmpty ? "missing" : "present(" + String(key.count) + " chars)"))
            let route = LLMRoute(baseURL: base, model: env["TYPELEAST_LLMCHECK_MODEL"] ?? "test", apiKey: key)
            do {
                let ids = try client.listModelsSync(route: route)
                print("LLMCHECK listModels=ok count=" + String(ids.count))
            } catch {
                print("LLMCHECK listModels=error " + ((error as? ServiceError)?.description ?? String(describing: error)))
            }
            do {
                let result = try client.testLLMSync(route: route)
                print("LLMCHECK test=" + (result.ok ? "ok" : "fail") + " code=" + (result.code ?? "-") + " ms=" + String(Int(result.ms ?? 0)))
            } catch {
                print("LLMCHECK test=error " + ((error as? ServiceError)?.description ?? String(describing: error)))
            }
            // Optional: one real dictation of a WAV file through this route.
            if let wavPath = env["TYPELEAST_LLMCHECK_WAV"], let wav = FileManager.default.contents(atPath: wavPath) {
                let started = Date()
                do {
                    let r = try client.dictateSync(wav: wav, language: "auto", appBundleId: "com.apple.Notes",
                                                   strength: env["TYPELEAST_LLMCHECK_STRENGTH"] ?? "prompt", llm: route,
                                                   translateTo: env["TYPELEAST_LLMCHECK_TRANSLATE"],
                                                   variants: env["TYPELEAST_LLMCHECK_VARIANTS"])
                    print("LLMCHECK dictate provider=" + (r.provider ?? "?") + " model=" + (r.model ?? "?")
                          + " translated=" + (r.translated ?? "-")
                          + " fallback=" + String(r.fallback) + (r.fallbackReason.map { " reason=" + $0 } ?? "")
                          + " ms=" + String(Int(Date().timeIntervalSince(started) * 1000)))
                    print("LLMCHECK dictate raw=" + r.raw)
                    print("LLMCHECK dictate text=" + r.text.replacingOccurrences(of: "\n", with: " / "))
                    // Prompt Beta: answer the questions with a second WAV, or skip them.
                    if let session = r.beta?.sessionId, !r.betaQuestions.isEmpty {
                        print("LLMCHECK beta questions=" + r.betaQuestions.joined(separator: " | "))
                        let next: DictateResponse
                        if let answerPath = env["TYPELEAST_LLMCHECK_ANSWER_WAV"],
                           let answer = FileManager.default.contents(atPath: answerPath) {
                            next = try client.dictateSync(wav: answer, language: "auto", appBundleId: "com.apple.Notes",
                                                          strength: "promptbeta", llm: route, betaSession: session)
                            print("LLMCHECK beta answer raw=" + next.raw)
                        } else {
                            next = try client.betaSync(sessionId: session, skip: true, appBundleId: "com.apple.Notes", llm: route)
                            print("LLMCHECK beta skipped")
                        }
                        print("LLMCHECK beta fallback=" + String(next.fallback) + (next.fallbackReason.map { " reason=" + $0 } ?? "")
                              + " issues=" + String(next.beta?.issues ?? -1) + " patched=" + String(next.beta?.patched ?? false)
                              + " ms=" + String(Int(Date().timeIntervalSince(started) * 1000)))
                        print("LLMCHECK beta text=" + next.text.replacingOccurrences(of: "\n", with: " / "))
                    }
                } catch {
                    print("LLMCHECK dictate=error " + ((error as? ServiceError)?.description ?? String(describing: error)))
                }
            }
            let probe = "selfcheck-probe"
            let wrote = KeychainStore.write("probe-value", account: probe)
            let readBack = KeychainStore.read(account: probe) == "probe-value"
            KeychainStore.write("", account: probe)
            print("LLMCHECK keychain.write=" + String(wrote) + " read=" + String(readBack)
                  + " status=" + String(KeychainStore.lastStatus))
        }
        let button = menuController.statusItem.button
        print("SELFCHECK activationPolicy=" + String(NSApp.activationPolicy().rawValue) + " (0=regular 1=accessory 2=prohibited)")
        print("SELFCHECK bundleID=" + (Bundle.main.bundleIdentifier ?? "?"))
        print("SELFCHECK statusItemButtonExists=" + String(button != nil))
        print("SELFCHECK hotkey.main=" + (HotKeyCentre.shared.status["main"] ?? "?"))
        print("SELFCHECK hotkey.alt=" + (HotKeyCentre.shared.status["alt"] ?? "?"))
        print("SELFCHECK hotkey.pasteLast=" + (HotKeyCentre.shared.status["pasteLast"] ?? "?"))
        print("SELFCHECK fnMonitor=" + String(FnKeyMonitor.shared.isRunning))
        print("SELFCHECK accessibilityTrusted=" + String(AXIsProcessTrusted()))
        // The local service is the one thing that silently breaks the whole app, so
        // the self-check reports what was found and whether it answers.
        let manager = ServiceManager.shared
        print("SELFCHECK node=" + (manager.node.map { $0.version } ?? "none"))
        print("SELFCHECK serviceBundled=" + String(manager.serviceDirectory != nil))
        print("SELFCHECK service.state=" + String(describing: manager.state))
        print("SELFCHECK port.published=" + (client.publishedPort().map(String.init) ?? "nil"))
        print("SELFCHECK port.inUse=" + client.baseURL.absoluteString)
        if let health = try? client.healthSync() {
            print("SELFCHECK health.ok=" + String(health.ok) + " service=" + (health.service ?? "?")
                  + " version=" + (health.version ?? "?") + " speech=" + (health.speech?.phase ?? "?"))
        } else {
            print("SELFCHECK health.ok=false (unreachable)")
        }
        print("SELFCHECK serviceUp=" + String(serviceUp))
        print("SELFCHECK rssKB=" + String(AppDelegate.residentMemoryKB()))
        fflush(stdout)
        NSApp.terminate(nil)
    }
    #endif

    static func residentMemoryKB() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Int(info.resident_size / 1024) : -1
    }

    // MARK: hotkeys

    func registerHotKeys() {
        guard !skipGlobalHotkeys else { return }
        pendingShortcut?.work.cancel()
        pendingShortcut = nil
        if heldShortcutSlot != nil { heldShortcutSlot = nil; dictation.endHeldShortcut() }
        let centre = HotKeyCentre.shared
        var fnWanted = false
        var chords: [FnChord: () -> Void] = [:]
        var problems: [String: String] = [:]
        var taken = Set<String>()
        // A combination already used by an earlier slot, or refused by macOS (another app has it),
        // is shown beside that shortcut instead of failing silently.
        func register(_ slot: String, _ binding: HotKeyBinding, _ action: @escaping () -> Void) {
            let combo = String(binding.keyCode) + "-" + String(binding.modifiers)
            if binding.enabled && taken.contains(combo) {
                centre.unregister(slot: slot)
                problems[slot] = L10n.text("和其他快捷键重复")
                return
            }
            if binding.isFn || binding.fnChord != nil {
                centre.unregister(slot: slot)
                guard binding.enabled else { return }
                if let chord = binding.fnChord {
                    chords[chord] = action
                } else if slot == "main" || slot == "alt" {
                    fnWanted = true
                } else {
                    problems[slot] = L10n.text("Fn 单键用于听写")
                    return
                }
                taken.insert(combo)
                return
            }
            if binding.modifiers & FnChord.modifier != 0 {
                centre.unregister(slot: slot)
                if binding.enabled { problems[slot] = L10n.text("Fn 组合键仅支持左 Shift 或空格") }
                return
            }
            let dictationShortcut = slot == "main" || slot == "alt"
            let release: (() -> Void)? = dictationShortcut ? { [weak self] in self?.dictationShortcutReleased(slot) } : nil
            if centre.register(slot: slot, binding: binding, onRelease: release, action: { [weak self] in
                if dictationShortcut { self?.dictationShortcutPressed(slot) } else { action() }
            }) { taken.insert(combo) }
            else if binding.enabled { problems[slot] = L10n.text("被占用，请换一个") }
        }
        for (slot, binding) in [("main", settings.hotkeyMain), ("alt", settings.hotkeyAlt)] {
            register(slot, binding) { [weak self] in self?.hotkeyPressed() }
        }
        register("pasteLast", settings.hotkeyPasteLast) { [weak self] in self?.pasteLast() }
        register("translate", settings.hotkeyTranslate) { [weak self] in self?.translateHotkeyPressed() }
        let skillShortcut = settings.hotkeyAssistant
        register("invoke", skillShortcut) { [weak self] in
            self?.invokeSkillShortcut(whileHeld: skillShortcut.fnChord == .space)
        }
        let fnMonitor = FnKeyMonitor.shared
        fnMonitor.onSpaceRelease = { [weak self] in
            guard let self else { return }
            self.onboarding.practice.releaseSkill()
            guard self.skillInvocationWhileHeld else { return }
            self.skillInvocationWhileHeld = false
            self.skillInvocation.finishShortcut()
        }
        fnMonitor.onSpaceCancel = { [weak self] in
            guard let self else { return }
            if self.onboarding.practice.showingSkill { self.onboarding.practice.cancel() }
            guard self.skillInvocationWhileHeld else { return }
            self.skillInvocationWhileHeld = false
            self.skillInvocation.close()
        }
        fnMonitor.configure(bareFn: fnWanted, chords: chords)
        model.hotkeyProblems = problems
    }

    private func invokeSkillShortcut(whileHeld: Bool) {
        if onboarding.handleShortcut(.skill, held: whileHeld) { return }
        if skillInvocation.isOpen {
            if !whileHeld { skillInvocation.close() }
            return
        }
        guard phase == .idle, !Inserter.isSecureInputEnabled() else { return }
        let frontmost = NSWorkspace.shared.frontmostApplication
        guard let app = frontmost, let bundle = app.bundleIdentifier, bundle != Bundle.main.bundleIdentifier,
              !FieldContextReader.isBlocked(bundleId: bundle) else {
            recordingBar.showResult(L10n.text("请先点一下要写入的对话框。"), warning: true)
            return
        }
        skillInvocationWhileHeld = whileHeld
        skillInvocation.show(targetName: frontmost?.localizedName ?? frontmost?.bundleIdentifier,
            targetIcon: frontmost?.icon, waitsForShortcutRelease: whileHeld, onSettings: { [weak self] in
                self?.hub.show(page: .settings)
                self?.model.settingsCategory = .tools
            }, onError: { [weak self] message in
                self?.recordingBar.showResult(message, warning: true)
            }, onInvoke: { [weak self] invocation in
                guard let self, self.phase == .idle else { return }
                guard !app.isTerminated else {
                    self.recordingBar.showResult(L10n.text("原应用已关闭。"), warning: true)
                    return
                }
                let process = app.processIdentifier
                let generation = self.skillInvocation.generation
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != process {
                    app.activate(options: [])
                }
                Task { @MainActor [weak self] in
                    // Activation may complete on the next event turn when coming from another app.
                    for _ in 0..<16 {
                        guard let self, self.phase == .idle, !self.skillInvocation.isOpen,
                              self.skillInvocation.generation == generation else { return }
                        if app.isTerminated { break }
                        if NSWorkspace.shared.frontmostApplication?.processIdentifier == process {
                            guard !Inserter.isSecureInputEnabled() else { return }
                            let field: FocusedField?
                            if invocation.isMCP {
                                let secure = await Task.detached(priority: .userInitiated) {
                                    FieldContextReader.hasSecureFocus(processID: process)
                                }.value
                                guard !secure, !Inserter.isSecureInputEnabled(), self.phase == .idle,
                                      !self.skillInvocation.isOpen, self.skillInvocation.generation == generation else { return }
                                field = nil
                            } else {
                                field = FieldContextReader.capture(bundleId: bundle)
                            }
                            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == process else { return }
                            self.dictation.insertText(invocation.text, fallback: false, entryId: nil, appBundleId: bundle, field: field,
                                                      showsCapsule: false, offersHistoryRecovery: false, showsDeliveryErrors: true)
                            return
                        }
                        try? await Task.sleep(for: .milliseconds(25))
                    }
                    guard let self, self.phase == .idle, !self.skillInvocation.isOpen,
                          self.skillInvocation.generation == generation else { return }
                    self.recordingBar.showResult(L10n.text("未能回到原来的对话框。"), warning: true)
                }
            })
    }

    private func currentSelectedField(waitForExpose: Bool) -> FocusedField? {
        guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier,
              bundle != Bundle.main.bundleIdentifier, !FieldContextReader.isBlocked(bundleId: bundle) else {
            return nil
        }
        guard let field = FieldContextReader.capture(bundleId: bundle, requiringSelection: true, waitForExpose: waitForExpose),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
            return nil
        }
        return field
    }

    private func triggerSelectionRefine(_ field: FocusedField) {
        afterCredentialUnlockIfNeeded(cloudCleanupNeedsCredentials) { [weak self] in
            self?.dictation.refineSelection(field)
        }
    }

    /// Fn or a shortcut: refine selected text in place, or toggle dictation (press to start, press to stop).
    func hotkeyPressed() {
        if onboarding.handleShortcut(.dictation) { return }
        guard phase == .idle, !settings.needsPractice else {
            toggleDictation()
            return
        }
        guard !readingShortcutSelection else { return }
        if let field = currentSelectedField(waitForExpose: true) {
            triggerSelectionRefine(field)
            return
        }
        if let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier,
           bundle != Bundle.main.bundleIdentifier, !FieldContextReader.isBlocked(bundleId: bundle),
           Inserter.readsSelectionByCopy(bundle) {
            let pid = app.processIdentifier
            readingShortcutSelection = true
            Inserter.shared.copySelection(whileFrontmost: pid) { [weak self] text in
                guard let self else { return }
                self.readingShortcutSelection = false
                guard self.phase == .idle, !self.onboarding.isKeyWindow, !self.settings.needsPractice,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                if let text, DictationController.hasText(text),
                   let field = FieldContextReader.frontmostApp(bundleId: bundle, selection: text) {
                    self.triggerSelectionRefine(field)
                } else {
                    self.toggleDictation()
                }
            }
            return
        }
        toggleDictation()
    }

    private func beginHeldDictation() -> Bool {
        guard !settings.needsPractice, !onboarding.isKeyWindow else { return false }
        return dictation.startHeldShortcut()
    }

    private func dictationShortcutPressed(_ slot: String) {
        guard pendingShortcut == nil, heldShortcutSlot == nil else { return }
        guard phase == .idle, !settings.needsPractice, !onboarding.isKeyWindow else {
            hotkeyPressed()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingShortcut?.slot == slot else { return }
            self.pendingShortcut = nil
            self.heldShortcutSlot = slot
            self.afterCredentialUnlockIfNeeded(self.dictationNeedsCredentials, unavailable: { [weak self] in
                if self?.heldShortcutSlot == slot { self?.heldShortcutSlot = nil }
            }) { [weak self] in
                guard let self, self.heldShortcutSlot == slot else { return }
                if !self.beginHeldDictation() { self.heldShortcutSlot = nil }
            }
        }
        pendingShortcut = (slot, work)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func dictationShortcutReleased(_ slot: String) {
        if heldShortcutSlot == slot {
            heldShortcutSlot = nil
            dictation.endHeldShortcut()
        } else if pendingShortcut?.slot == slot {
            pendingShortcut?.work.cancel()
            pendingShortcut = nil
            hotkeyPressed()
        }
    }

    /// The translation shortcut takes the selection first, or toggles spoken translation.
    func translateHotkeyPressed() {
        if onboarding.handleShortcut(.translation) { return }
        guard phase == .idle, !settings.needsPractice else {
            toggleDictation(translateTo: settings.translateTarget)
            return
        }
        guard !readingShortcutSelection else { return }
        guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier,
              bundle != Bundle.main.bundleIdentifier, !FieldContextReader.isBlocked(bundleId: bundle) else {
            performTranslationShortcut(selection: nil)
            return
        }
        if let field = FieldContextReader.capture(bundleId: bundle, requiringSelection: true) {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return }
            performTranslationShortcut(selection: field)
            return
        }
        guard Inserter.readsSelectionByCopy(bundle) else {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return }
            performTranslationShortcut(selection: nil)
            return
        }

        let pid = app.processIdentifier
        readingShortcutSelection = true
        Inserter.shared.copySelection(whileFrontmost: pid) { [weak self] text in
            guard let self else { return }
            self.readingShortcutSelection = false
            guard self.phase == .idle, !self.onboarding.isKeyWindow,
                  !self.settings.needsPractice, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            let field = text.flatMap { FieldContextReader.frontmostApp(bundleId: bundle, selection: $0) }
            self.performTranslationShortcut(selection: field)
        }
    }

    private func performTranslationShortcut(selection: FocusedField?) {
        switch TranslationShortcutAction.resolve(selection: selection?.selection, speechTarget: settings.translateTarget,
                                                 selectionTarget: settings.preferredSelectionTranslateTarget,
                                                 sameLanguageFallback: settings.effectiveSelectionSameLanguageFallback) {
        case .speech(let target):
            toggleDictation(translateTo: target)
        case .selectedText(let target):
            if let selection {
                afterCredentialUnlockIfNeeded(cloudCleanupNeedsCredentials) { [weak self] in
                    self?.dictation.translateSelection(selection, to: target)
                }
            }
        }
    }

    /// Quick Translate: the button and bubble next to a mouse selection.
    func startSelectionTranslator() {
        selectionTranslator.enabled = { [weak self] in
            guard let self else { return false }
            return self.settings.selectionTranslate && self.phase == .idle && !self.settings.needsPractice
        }
        selectionTranslator.preferredTarget = { [weak self] in self?.settings.preferredSelectionTranslateTarget ?? "en" }
        selectionTranslator.sameLanguageFallback = { [weak self] in self?.settings.effectiveSelectionSameLanguageFallback ?? "auto" }
        selectionTranslator.translate = { [weak self] text, target, cancellation, done in
            guard let self else { return }
            self.afterCredentialUnlockIfNeeded(self.cloudCleanupNeedsCredentials, unavailable: {
                done(.failure(ServiceError.translationFailed(reason: "keychain-unavailable")))
            }) { [weak self] in
                self?.translateQuickSelection(text, target: target, cancellation: cancellation, done: done)
            }
        }
        selectionTranslator.start()
    }

    private func translateQuickSelection(_ text: String, target: String, cancellation: ServiceRequestCancellation,
                                         done: @escaping (Result<String, Error>) -> Void) {
        guard let route = settings.activeLLMRoute else {
            return done(.failure(ServiceError.translationFailed(reason: "no-api-key")))
        }
        let language = self.settings.language, variants = self.settings.variantsHeader, ownPrompt = self.settings.customTranslatePrompt
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try self.client.polishSync(text: text, language: language, strength: "prompt", llm: route,
                                                             translateTo: target, variants: variants, translatePrompt: ownPrompt,
                                                             cancellation: cancellation) }
            DispatchQueue.main.async {
                switch result {
                // A failed translation comes back as the original text: say so instead of showing it.
                case .success(let response) where !response.fallback && !response.insertableText.isEmpty:
                    done(.success(response.insertableText))
                case .success(let response):
                    DiagnosticsLog.write("translation.fail", ["reason": response.fallbackReason ?? "empty-output"])
                    if let partial = response.translationProgress {
                        done(.failure(ServiceError.translationIncomplete(partial)))
                    } else {
                        done(.failure(ServiceError.translationFailed(reason: response.fallbackReason)))
                    }
                case .failure(let error): done(.failure(error))
                }
            }
        }
    }

    /// Immediate Fn key-down trigger when macOS 🌐 is set to "Do Nothing".
    /// Starts dictation on press; if the user completes a chord (Fn+Space / Fn+Left Shift / Fn+key),
    /// `fnPressSpoiled()` cancels the speculative capture silently before the chord runs.
    func fnPressed() -> Bool {
        guard !onboarding.isKeyWindow, !settings.needsPractice, !skillInvocation.isOpen else { return false }
        pendingBrowserSelection = nil
        switch phase {
        case .idle:
            guard !(dictationNeedsCredentials && model.credentialsLocked) else { return false }
            if let field = currentSelectedField(waitForExpose: false) {
                fnPressSpeculative = true
                pendingSelectionRefine = field
                return true
            }
            let app = NSWorkspace.shared.frontmostApplication
            fnPressSpeculative = true
            pendingSelectionRefine = nil
            dictation.startSpeculativeFnRecording()
            // Browsers only give up a selection to ⌘C, which has to wait for Fn to come up.
            // The capsule answers the press now; a selection found later swaps to refining it.
            if let app, let bundle = app.bundleIdentifier, bundle != Bundle.main.bundleIdentifier,
               !FieldContextReader.isBlocked(bundleId: bundle), Inserter.readsSelectionByCopy(bundle),
               let capture = dictation.activeCaptureID {
                pendingBrowserSelection = BrowserSelectionCheck(bundle: bundle, pid: app.processIdentifier, capture: capture,
                                                                pressedAt: ProcessInfo.processInfo.systemUptime)
            }
            return true
        case .starting, .recording:
            fnPressSpeculative = false
            dictation.toggleDictation()
            return true
        case .thinking:
            NSSound.beep()
            return true
        }
    }

    func fnPressSpoiled() {
        guard fnPressSpeculative else { return }
        fnPressSpeculative = false
        pendingSelectionRefine = nil
        pendingBrowserSelection = nil
        dictation.cancelSpeculativeFnStart()
    }

    func fnPressEnded() {
        guard fnPressSpeculative else { return }
        fnPressSpeculative = false
        if let field = pendingSelectionRefine {
            pendingSelectionRefine = nil
            triggerSelectionRefine(field)
            return
        }
        // Held past a tap, Fn was held to talk: never drop that speech for a selection.
        if let check = pendingBrowserSelection,
           FnTapDetector.inDecisionWindow(from: check.pressedAt, to: ProcessInfo.processInfo.systemUptime) {
            readBrowserSelection(check)
            return
        }
        pendingBrowserSelection = nil
        dictation.commitSpeculativeFnRecording()
    }

    /// The recording keeps running while the browser answers; the start chime follows its own
    /// 220 ms timer, so a selection is normally found before anything is heard.
    private func readBrowserSelection(_ check: BrowserSelectionCheck) {
        Inserter.shared.copySelection(whileFrontmost: check.pid) { [weak self] text in
            guard let self, self.pendingBrowserSelection?.capture == check.capture else { return }
            self.pendingBrowserSelection = nil
            guard self.dictation.activeCaptureID == check.capture else { return }
            guard let text, DictationController.hasText(text),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == check.pid,
                  let field = FieldContextReader.frontmostApp(bundleId: check.bundle, selection: text) else {
                self.dictation.commitSpeculativeFnRecording()
                return
            }
            self.dictation.cancelSpeculativeFnStart()
            self.triggerSelectionRefine(field)
        }
    }

    /// A clean Fn tap. Stopping is immediate; starting waits a moment, and if the
    /// keyboard input source changed across the tap, the 🌐 key was switching 中/英
    /// for the system and the microphone stays closed.
    func fnTapped(sourceAtPress: String?) {
        if onboarding.handleShortcut(.dictation) { return }
        guard phase == .idle else { hotkeyPressed(); return }
        let delay = FnTapGate.currentDelay
        if delay <= 0 {
            if FnTapGate.shouldStart(sourceAtPress: sourceAtPress, sourceAfter: InputSourceProbe.currentID()) {
                hotkeyPressed()
            } else {
                setHint(L10n.text("🌐 切换了输入法，未听写。请把「按下 🌐 键时」设为「无操作」"))
                applyState()
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, self.phase == .idle else { return }
            if FnTapGate.shouldStart(sourceAtPress: sourceAtPress, sourceAfter: InputSourceProbe.currentID()) {
                self.hotkeyPressed()
            } else {
                self.setHint(L10n.text("🌐 切换了输入法，未听写。请把「按下 🌐 键时」设为「无操作」"))
                self.applyState()
            }
        }
    }

    func registerEscape() {
        guard !escRegistered else { return }
        escRegistered = HotKeyCentre.shared.register(slot: "esc",
            binding: HotKeyBinding(keyCode: 53, modifiers: 0, enabled: true, name: "Esc")) { [weak self] in
                self?.cancelDictation()
        }
    }

    func unregisterEscape() {
        guard escRegistered else { return }
        HotKeyCentre.shared.unregister(slot: "esc")
        escRegistered = false
    }

    // MARK: settings that change the app itself

    private var configuredAppearance: NSAppearance? {
        switch settings.appearance {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    func applyGeneralSettings() {
        HubThemeReveal.apply(configuredAppearance, in: hub.themeTransitionWindow,
                             additionalWindows: [hub.settingsThemeTransitionWindow].compactMap { $0 },
                             showsHome: model.page == .home || model.page == .settings)
        let policy: NSApplication.ActivationPolicy = settings.showInDock ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
            if policy == .regular { NSApp.applicationIconImage = AppMark.image(size: 512) }
        }
        updateIdleBar()
    }

    func updateIdleBar() {
        idleBar.hint = L10n.text("按 ") + model.hotkeyLabel + L10n.text(" 开始听写")
        if !settings.needsPractice && settings.showIdleBar && phase == .idle && !recordingBar.isVisible {
            idleBar.show()
        } else {
            idleBar.hide()
        }
    }

    // MARK: notifications

    @objc func onSettingsChanged() {
        ServiceManager.shared.setLocalASREnabled(settings.onlineASRProvider == .local)
        applyState()
    }

    @objc func onHistoryChanged() {
        applyState()
    }

    @objc func onWake() {
        refreshHealth()
        // Asleep, the five-minute check did not run: drop what expired meanwhile.
        HistoryStore.shared.pruneAudio()
    }

    @objc func onAppActivated(_ note: Notification) {
        EffortCaretTag.shared.hide()
        let trusted = AXIsProcessTrusted()
        if !skipGlobalHotkeys {
            FnKeyMonitor.shared.refreshEventSource()
            recordingHints.foregroundChanged()
        }
        if trusted != model.accessibilityTrusted {
            model.accessibilityTrusted = trusted
            if trusted, let h = hint, h.contains(L10n.text("辅助功能")) { setHint(L10n.text("辅助功能已允许，可以自动粘贴")) }
            applyState()
        }
    }

    // MARK: state

    func applyState() {
        let idle = phase == .idle
        if wasDictationIdle && !idle, !skipGlobalHotkeys { recordingHints.recordingStarted() }
        wasDictationIdle = idle
        var s = MenuState()
        s.phase = phase
        s.strength = settings.strength
        s.elapsed = dictation.recordingStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        s.hint = hint
        s.hintWarning = hintWarning
        s.serviceUp = serviceUp
        // Permission refresh happens at activation, window entry and explicit
        // permission actions, not on the recording timer's menu redraws.
        s.accessibilityTrusted = model.accessibilityTrusted
        s.hotkeySummary = model.hotkeyLabel
        let paste = settings.hotkeyPasteLast
        s.pasteLastSummary = paste.enabled ? HotKeyCentre.describe(keyCode: paste.keyCode, modifiers: paste.modifiers) : ""
        s.hasLast = HistoryStore.shared.lastPasteCandidate?.displayText.isEmpty == false
        menuController.apply(s)
    }

    func setHint(_ text: String?, warning: Bool = false) {
        let text = text ?? (HistoryStore.shared.persistenceProblem == nil ? nil : L10n.text("历史无法读写，文件已保留。请检查文件权限。"))
        hint = text
        hintWarning = warning
        model.hint = text ?? ""
    }

    // MARK: health (single check; no polling)

    func refreshHealth(includeCatalog: Bool = false) {
        let shouldFetchCatalog = includeCatalog || model.speechCatalog == nil
        healthRefresh.request(work: { [client] in
            let health = try client.healthSync()
            let catalog = shouldFetchCatalog ? (try? client.speechModelsSync()) : nil
            return (health, catalog, shouldFetchCatalog)
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let (h, catalog, fetchedCatalog)):
                let previousSpeech = self.model.health?.speech
                if self.serviceUp != h.ok { self.serviceUp = h.ok }
                if self.model.health != h { self.model.health = h }
                if fetchedCatalog {
                    if self.model.speechCatalog != catalog { self.model.speechCatalog = catalog }
                } else if var existing = self.model.speechCatalog {
                    // Keep live download/load progress in sync without re-scanning model files on disk every second.
                    if existing.operation != h.speech?.operation {
                        existing.operation = h.speech?.operation
                        self.model.speechCatalog = existing
                    }
                    let wasRunning = previousSpeech?.operation?.running == true
                    let isRunning = h.speech?.operation?.running == true
                    let installStateChanged = (wasRunning && !isRunning)
                        || previousSpeech?.modelId != h.speech?.modelId
                        || (previousSpeech?.phase != h.speech?.phase && (h.speech?.phase == "ready" || h.speech?.phase == "error"))
                    if installStateChanged {
                        self.refreshHealth(includeCatalog: true)
                    }
                }
                let problem = AppDelegate.speechProblem(h.speech)
                if self.model.serviceProblem != problem { self.model.serviceProblem = problem }
                if h.ok, let hint = self.hint, hint.contains(L10n.text("语音模型")) { self.setHint(nil) }
                self.applyState()
                // While the model loads or downloads, follow its progress via lightweight /health polling.
                let phase = h.speech?.phase ?? ""
                if phase == "loading" || phase == "downloading" || h.speech?.operation?.running == true {
                    if self.progressPoll == nil {
                        let poll = DispatchWorkItem { [weak self] in
                            self?.progressPoll = nil
                            self?.refreshHealth(includeCatalog: false)
                        }
                        self.progressPoll = poll
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: poll)
                    }
                } else {
                    self.progressPoll?.cancel()
                    self.progressPoll = nil
                }
            case .failure(let error):
                let desc = (error as? ServiceError)?.description ?? error.localizedDescription
                DiagnosticsLog.write("health.fail", ["error": desc, "url": self.client.baseURL.absoluteString])
                self.serviceUp = false
                self.model.health = nil
                self.model.speechCatalog = nil
                self.model.serviceProblem = self.model.serviceSummary
                self.progressPoll?.cancel()
                self.progressPoll = nil
                self.applyState()
                self.scheduleHealthRetry()
            }
        }
    }

    private func invalidateHealthRefresh() {
        healthRefresh.invalidate()
        progressPoll?.cancel()
        progressPoll = nil
        if serviceUp { serviceUp = false }
        if model.health != nil { model.health = nil }
        if model.speechCatalog != nil { model.speechCatalog = nil }
    }

    /// What to tell the user about the recogniser, or "" when it is ready.
    static func speechProblem(_ speech: SpeechStatus?) -> String {
        switch speech?.phase ?? "" {
        case "ready", "disabled": return ""
        case "missing-model": return L10n.text("请选择并安装语音模型。")
        case "downloading":
            return L10n.text("正在下载语音模型") + (speech?.downloadFraction.map { "：" + String(Int($0 * 100)) + "%" } ?? "…")
        case "loading": return L10n.text("正在加载语音模型…")
        case "error": return L10n.text("语音模型出错：") + (speech?.error ?? L10n.text("原因未知"))
        default: return L10n.text("语音识别未就绪")
        }
    }

    // MARK: local service

    func startService() {
        let manager = ServiceManager.shared
        manager.nodePathOverride = settings.nodePath
        manager.modelMirror = settings.modelMirror
        manager.setLocalASREnabled(settings.onlineASRProvider == .local)
        manager.onChange = { [weak self] state in
            guard let self = self else { return }
            if !state.isRunning { self.invalidateHealthRefresh() }
            self.model.serviceState = state
            self.model.nodeDescription = manager.node.map { $0.version + " · " + $0.path } ?? ""
            if case .running = state { self.refreshHealth() } else { self.model.serviceProblem = self.model.serviceSummary }
            self.applyState()
        }
        manager.start()
    }

    func restartService() {
        invalidateHealthRefresh()
        let manager = ServiceManager.shared
        manager.nodePathOverride = settings.nodePath
        manager.modelMirror = settings.modelMirror
        setHint(L10n.text("正在重启本地服务…"))
        manager.restart()
        applyState()
    }

    func downloadModels() {
        model.settingsCategory = .models
        hub.show(page: .settings)
    }

    /// Let the user point at a Node.js binary (for unusual installs).
    func chooseNode() {
        let panel = NSOpenPanel()
        panel.title = L10n.text("选择 Node.js（node 程序）")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/usr/local/bin")
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            settings.nodePath = url.path
            restartService()
        }
    }

    /// While the service looks down, check again every 15 s; stop as soon as it answers.
    func scheduleHealthRetry() {
        guard healthRetryTimer == nil else { return }
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if self.serviceUp {
                self.healthRetryTimer?.invalidate()
                self.healthRetryTimer = nil
            } else {
                self.refreshHealth()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        healthRetryTimer = timer
    }

    func menuOpened() { refreshHealth() }

    // MARK: AppActions (called from the windows)

    func breakdownSample() {
        dictation.startBreakdown(L10n.text("你是一名资深产品经理。请为一款面向大学生的记账 App 写一份需求文档，包含目标用户、核心功能、首版范围和成功指标。语气专业但易读，控制在 1500 字以内。"), appBundleId: "tutorial")
    }

    func checkForUpdates(interactive: Bool) { updates.check(interactive: interactive) }

    func copyEntry(id: String, raw: Bool) {
        guard let e = HistoryStore.shared.entries.first(where: { $0.id == id }) else { return }
        let text = raw ? (e.raw.isEmpty ? e.text : e.raw) : e.displayText
        Inserter.shared.setString(text)
    }

    func reviewEntry(id: String) { dictation.reviewHistoryEntry(id: id) }

    func retryEntry(id: String) {
        dictation.retryHistoryEntry(id: id)
    }

    func deleteEntry(id: String) {
        let history = HistoryStore.shared
        guard history.removeWithUndo(id: id) else { return }
        if model.selectedHistoryID == id { model.selectedHistoryID = nil }
        HubFeedback.shared.show(L10n.text("记录已删除"),
                                undo: { history.undoRemoval(id: id) },
                                expired: { history.finishRemoval(id: id) })
    }

    func exportHistoryJSON() {
        let entries = HistoryStore.shared.entries
        guard !entries.isEmpty else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "typeleast-history-\(formatter.string(from: Date())).json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try HistoryStore.exportJSON(entries)
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            HubFeedback.shared.show(L10n.text("已导出历史为 JSON"))
        } catch {
            HubFeedback.shared.show(L10n.text("导出失败"))
        }
    }

    func clearHistory() {
        HubFeedback.shared.dismissAll()
        HistoryStore.shared.clear()
        ActivityLog.shared.clear()
    }

    /// Reset a sticky denial, ask macOS to prompt, and open the settings pane.
    func requestAccessibility() {
        let reset = Inserter.resetAccessibilityDecision()
        let trusted = Inserter.requestAccessibilityPrompt()
        model.accessibilityTrusted = trusted
        if trusted {
            setHint(L10n.text("辅助功能已允许，可以自动粘贴"))
            FnKeyMonitor.shared.stop()
            registerHotKeys()
        } else {
            setHint(reset ? L10n.text("请在「辅助功能」里打开 TypeLeast") : L10n.text("请手动在「辅助功能」里打开 TypeLeast"), warning: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Inserter.openAccessibilitySettings() }
        }
        applyState()
    }

    func requestMicrophone() {
        Recorder.requestMicrophoneAccess { [weak self] _ in
            self?.model.refreshPermissions()
        }
    }

    func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func openMicrophoneSettings() { Inserter.openMicrophoneSettings() }

    func recheckHealth() { refreshHealth(includeCatalog: true) }

    func openSetupSettings() { hub.show(page: .settings) }

    func showOnboarding() {
        onboarding.onFinish = { [weak self] exit in
            guard let self else { return }
            self.finishOnboarding()
            if exit == .tryDictation {
                self.recordingHints.openRecommendation("com.apple.TextEdit", onFailure: {
                    HubFeedback.shared.show(L10n.text("未能打开文本编辑。你可以在任一空白输入框里试试听写。"))
                })
            }
        }
        onboarding.show()
    }

    func finishOnboarding() {
        settings.onboardingDone = true
        model.refreshPermissions()
        registerHotKeys()
        hub.openMainWindow()
        recordingBar.resetAfterOnboarding()
        if !skipGlobalHotkeys { recordingHints.permissionsChanged() }
    }

    func openRecommendedApp(_ bundle: String) { recordingHints.openRecommendation(bundle) }

    // MARK: MenuActionTarget

    func menuToggleDictation() { toggleDictation() }
    func menuCancelDictation() { cancelDictation() }
    func menuPasteLast() { pasteLast() }
    func menuOpenHub(_ page: HubPage) {
        hub.show(page: page)
    }
    func menuRequestAccessibility() { requestAccessibility() }
    func menuRestartService() { restartService() }
    func menuCheckForUpdates() { checkForUpdates(interactive: true) }

    func menuQuit() {
        if hub.dismissSettingsIfVisible() { return }
        recorder.cancel()
        NSApp.terminate(nil)
    }
}
