import Foundation

enum TranslationShortcutAction: Equatable {
    case speech(target: String)
    case selectedText(target: String)

    static func resolve(selection: String?, speechTarget: String, selectionTarget: String,
                        sameLanguageFallback: String = "auto") -> Self {
        guard let selection, DictationController.hasText(selection) else { return .speech(target: speechTarget) }
        let fallback = (sameLanguageFallback == "skip" && speechTarget != selectionTarget) ? speechTarget : sameLanguageFallback
        return .selectedText(target: SelectionTranslator.target(for: selection, preferred: selectionTarget,
                                                                sameLanguageFallback: fallback))
    }
}

// UI and hotkey entry points remain stable; the controller owns the recording lifecycle.
extension AppDelegate {
    var cloudCleanupNeedsCredentials: Bool {
        LLMPreset.find(settings.llmPresetID).needsKey && !settings.llmModel.isEmpty
            && LLMPreset.isAllowedBaseURL(settings.llmBaseURL)
    }

    var dictationNeedsCredentials: Bool {
        settings.onlineASRProvider != .local || settings.historyRetention != .never
            || (settings.dictationCleanupEnabled && cloudCleanupNeedsCredentials)
    }

    func toggleDictation() {
        if onboarding.handleShortcut(.dictation) { return }
        guard !settings.needsPractice else { showOnboarding(); return }
        afterCredentialUnlockIfNeeded(phase == .idle && dictationNeedsCredentials) { [weak self] in
            self?.dictation.toggleDictation()
        }
    }
    func toggleDictation(translateTo: String?) {
        guard !onboarding.isKeyWindow else { return }
        guard !settings.needsPractice else { showOnboarding(); return }
        let needsCredentials = settings.onlineASRProvider != .local || cloudCleanupNeedsCredentials
        afterCredentialUnlockIfNeeded(phase == .idle && needsCredentials) { [weak self] in
            self?.dictation.toggleDictation(translateTo: translateTo)
        }
    }
    func stopRecording(auto: Bool = false) { dictation.stopRecording(auto: auto) }
    func cancelDictation() { if onboarding.isKeyWindow { onboarding.practice.cancel() } else { dictation.cancelDictation() } }
    func pasteLast() { guard !onboarding.isKeyWindow else { return }; guard !settings.needsPractice else { showOnboarding(); return }; dictation.pasteLast() }
    func finishBetaWithoutAnswers(answer: String?) { dictation.finishBetaWithoutAnswers(answer: answer) }
    func dropBeta(notify: Bool) { dictation.dropBeta(notify: notify) }
}
