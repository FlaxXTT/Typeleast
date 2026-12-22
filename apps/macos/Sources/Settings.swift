import CryptoKit
import Foundation

// Settings.swift - UserDefaults-backed configuration for TypeLeast.

enum PromptKind {
    case asrEngineering, doubaoASRContext, translation, promptClarify, promptBreakdown, promptDraft

    var filename: String {
        switch self {
        case .asrEngineering: return "asr-engineering.md"
        case .doubaoASRContext: return "doubao-asr-context.md"
        case .translation: return "translation-prompt.md"
        case .promptClarify: return "prompt-mode-clarify.md"
        case .promptBreakdown: return "prompt-mode-breakdown.md"
        case .promptDraft: return "prompt-mode-draft.md"
        }
    }

    func defaultText() throws -> String {
        if self == .translation { return Settings.defaultTranslatePrompt }
        if self == .doubaoASRContext { return "" }
        let name = self == .asrEngineering ? "cleanup.md" : filename
        return try String(contentsOf: bundledFile(name), encoding: .utf8)
    }

    private func bundledFile(_ name: String) throws -> URL {
        guard let service = ServiceLocator.serviceDirectory(resources: Bundle.main.resourcePath,
                                                            environment: ProcessInfo.processInfo.environment,
                                                            exists: FileManager.default.fileExists(atPath:)) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return URL(fileURLWithPath: service, isDirectory: true).appendingPathComponent("lib/prompts/" + name)
    }

    func wasBundledDefault(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hash = SHA256.hash(data: Data(trimmed.utf8)).map { String(format: "%02x", $0) }.joined()
        if self == .asrEngineering, hash == "8cf928f110167c30c9ed8d2ccbcf47823ac9335a5fa487a34524825c3a76f85b" {
            return true
        }
        guard let data = try? Data(contentsOf: bundledFile("default-revisions.json")),
              let revisions = try? JSONDecoder().decode([String: [String]].self, from: data) else { return false }
        return revisions[filename]?.contains(hash) == true
    }
}

enum DoubaoASRScene: String, CaseIterable {
    case off, software, research, meeting, custom

    var label: String {
        switch self {
        case .off: return L10n.text("不使用场景提示")
        case .software: return L10n.text("软件开发")
        case .research: return L10n.text("学术研究")
        case .meeting: return L10n.text("会议讨论")
        case .custom: return L10n.text("自定义")
        }
    }

    var context: String {
        switch self {
        case .software: return "这段口述是软件开发讨论，常有中英混说，涉及编程工具、框架、命令或接口。相似发音的工具名称根据句中用途区分。"
        case .research: return "这段口述讨论学术研究，可能混用中文和英文，涉及论文、作者姓名、研究方法、统计术语、数值和单位。"
        case .meeting: return "这段口述来自工作会议，讨论议题、负责人、日期、待办、决定和未决事项。可能出现人名、团队名和项目名。"
        case .off, .custom: return ""
        }
    }
}

/// Each task reads its own document for the next model request.
struct PromptDocument {
    let url: URL

    func read() throws -> String? {
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    func prepare(initialText: () throws -> String) throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            guard !isDirectory.boolValue else { throw CocoaError(.fileWriteFileExists) }
        } else {
            try write(initialText())
        }
    }

    func write(_ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}

enum VoiceLanguage: String, CaseIterable {
    case auto, zh, en, yue, ja, ko
    var label: String {
        switch self {
        case .auto: return L10n.text("自动识别")
        case .zh: return L10n.text("中文")
        case .en: return "English"
        case .yue: return L10n.text("粤语")
        case .ja: return "日本語"
        case .ko: return "한국어"
        }
    }
}

/// 翻译模式 target languages; the raw values are the codes the service knows.
enum TranslateLanguage: String, CaseIterable {
    case en, zh, ja, ko, fr, de, es, pt, it, ru
    var label: String {
        switch self {
        case .en: return "English"
        case .zh: return L10n.text("中文")
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .fr: return "Français"
        case .de: return "Deutsch"
        case .es: return "Español"
        case .pt: return "Português"
        case .it: return "Italiano"
        case .ru: return "Русский"
        }
    }
}

/// How Chinese and English are written in the output (语言变体).
enum ChineseVariant: String, CaseIterable {
    case hans, tw, hk
    var label: String {
        switch self {
        case .hans: return L10n.text("简体")
        case .tw: return L10n.text("繁体（台湾）")
        case .hk: return L10n.text("繁体（香港）")
        }
    }
}

/// How mathematical and scientific formulas are formatted in dictation output (公式格式).
enum FormulaFormat: String, CaseIterable {
    case unicode, latex
    var label: String {
        switch self {
        case .unicode: return L10n.text("Unicode 符号")
        case .latex: return L10n.text("LaTeX 源码")
        }
    }
}

/// The cleanup modes. "prompt" is the historical stored id for 自然整理.
/// Retired prompt tiers read as `.concise`; retired verbatim reads as `.prompt`.
enum VoiceStrength: String, CaseIterable {
    case concise, prompt, promptbeta
    var label: String {
        switch self {
        case .prompt: return L10n.text("自然整理")
        case .concise: return L10n.text("AI 整理")
        case .promptbeta: return L10n.text("提示词 Beta")
        }
    }

    /// The tier a stored value means: the prompt-mode tiers of 1.18 became AI 整理.
    static func stored(_ value: String?) -> VoiceStrength {
        if value == "promptbrief" || value == "promptify" { return .concise }
        if value == "off" { return .prompt }
        return VoiceStrength(rawValue: value ?? "") ?? .prompt
    }
}

enum AppearancePreference: String, CaseIterable {
    case system, light, dark
    var label: String {
        switch self {
        case .system: return L10n.text("跟随系统")
        case .light: return L10n.text("浅色")
        case .dark: return L10n.text("深色")
        }
    }
}

/// How long dictations stay in History.
enum HistoryRetention: String, CaseIterable {
    case forever, year, month, week, day, never
    var label: String {
        switch self {
        case .forever: return L10n.text("永久")
        case .year: return L10n.text("1 年")
        case .month: return L10n.text("1 个月")
        case .week: return L10n.text("1 周")
        case .day: return L10n.text("24 小时")
        case .never: return L10n.text("不保存")
        }
    }

    var seconds: TimeInterval? {
        switch self {
        case .forever: return nil
        case .year: return 365 * 86400
        case .month: return 30 * 86400
        case .week: return 7 * 86400
        case .day: return 86400
        case .never: return 0
        }
    }
}

struct HotKeyBinding: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var enabled: Bool
    var name: String

    /// kVK_Function = 63. Read through FnKeyMonitor, not Carbon (which never fires for it).
    static let fnDefault = HotKeyBinding(keyCode: 63, modifiers: 0, enabled: true, name: "Fn")
    /// Previous default, retained to migrate existing installations.
    static let optionSpaceDefault = HotKeyBinding(keyCode: 49, modifiers: 2048, enabled: true, name: "Option+Space")
    static let unset = HotKeyBinding(keyCode: 0, modifiers: 0, enabled: false, name: "")
    /// kVK_ANSI_V = 9, cmdKey (256) | controlKey (4096): "paste last transcript".
    static let pasteLastDefault = HotKeyBinding(keyCode: 9, modifiers: 256 | 4096, enabled: true, name: "Control+Command+V")
    private static let previousTranslateDefault = HotKeyBinding(keyCode: 49, modifiers: 512 | 2048, enabled: true, name: "Shift+Option+Space")
    static let assistantDefault = FnChord.space.binding
    static let translateDefault = FnChord.leftShift.binding

    var isFn: Bool { keyCode == 63 && modifiers == 0 }
    var fnChord: FnChord? { modifiers == FnChord.modifier ? FnChord(rawValue: keyCode) : nil }
    var wasDefaultTranslate: Bool { hasSameKeys(as: Self.previousTranslateDefault) }

    func hasSameKeys(as other: HotKeyBinding) -> Bool {
        enabled && other.enabled && keyCode == other.keyCode && modifiers == other.modifiers
    }
}

final class Settings {
    static let shared = Settings()
    static let didChange = Notification.Name("DshVoiceSettingsDidChange")

    private let d: UserDefaults
    private let promptDirectory: URL
    private static let legacyTranslatePromptKey = "voice.translatePrompt"

    init(defaults: UserDefaults = .standard,
         promptDirectory: URL = URL(fileURLWithPath: ServiceClient.stateDirectory, isDirectory: true)) {
        d = defaults
        self.promptDirectory = promptDirectory
        if defaults.object(forKey: "ui.practiceGate.v1") == nil {
            let existing = defaults.dictionaryRepresentation().keys.contains { key in
                key.hasPrefix("voice.") || key.hasPrefix("llm.") || key.hasPrefix("ui.onboardingDone") || key.hasPrefix("hk.")
            }
            defaults.set(!existing, forKey: "ui.practiceGate.v1")
        }
        if !defaults.bool(forKey:"voice.unifiedDictation.v1") {
            defaults.set("prompt",forKey:"voice.strength")
            defaults.set(1800,forKey:"voice.maxSeconds")
            defaults.set(true,forKey:"voice.unifiedDictation.v1")
        }
        if !defaults.bool(forKey: "voice.longRecording30m.v1") {
            if defaults.object(forKey: "voice.maxSeconds") == nil || defaults.integer(forKey: "voice.maxSeconds") < 1800 {
                defaults.set(1800, forKey: "voice.maxSeconds")
            }
            defaults.set(true, forKey: "voice.longRecording30m.v1")
        }
        migratePromptKey()
        migrateFnChords()
        removeDuplicateDictationFn()
    }

    private var serviceConfigURL: URL { promptDirectory.appendingPathComponent("config.json") }

    private func readServiceConfig() throws -> [String: Any] {
        do {
            let data = try Data(contentsOf: serviceConfigURL)
            guard let config = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return config
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return [:]
        }
    }

    func readDeepSeekReview() throws -> Bool {
        guard let value = try readServiceConfig()["deepSeekIntentReview"] as? NSNumber,
              CFGetTypeID(value) == CFBooleanGetTypeID() else { return true }
        return value.boolValue
    }

    func saveDeepSeekReview(_ enabled: Bool) throws {
        var config = try readServiceConfig()
        config["deepSeekIntentReview"] = enabled
        let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys])
        try FileManager.default.createDirectory(at: promptDirectory, withIntermediateDirectories: true)
        try data.write(to: serviceConfigURL, options: .atomic)
    }

    private func removeDuplicateDictationFn() {
        let main = hotkeyMain
        let alternate = hotkeyAlt
        if main.enabled && main.isFn && alternate.enabled && alternate.isFn {
            encodeBinding("hk.alt.v2", .unset)
        }
    }

    /// Retire the original alternate dictation default on older installations.
    private func migratePromptKey() {
        guard !d.bool(forKey: "hk.promptKey.v1") else { return }
        d.set(true, forKey: "hk.promptKey.v1")
        let space = HotKeyBinding.optionSpaceDefault
        if (decodeBinding("hk.alt.v2") ?? space).hasSameKeys(as: space) { encodeBinding("hk.alt.v2", .unset) }
    }

    private func migrateFnChords() {
        guard !d.bool(forKey: "hk.fnChords.v2") else { return }
        if decodeBinding("hk.assistant")?.hasSameKeys(as: .optionSpaceDefault) == true {
            encodeBinding("hk.assistant", .assistantDefault)
        }
        if decodeBinding("hk.translate")?.wasDefaultTranslate == true {
            encodeBinding("hk.translate", .translateDefault)
        }
        d.set(true, forKey: "hk.fnChords.v2")
    }

    private func changed() {
        NotificationCenter.default.post(name: Settings.didChange, object: nil)
    }

    private func bool(_ key: String, default value: Bool) -> Bool {
        d.object(forKey: key) == nil ? value : d.bool(forKey: key)
    }

    // MARK: hotkeys

    /// Fn. It is read from modifier changes (FnKeyMonitor) with the
    /// Accessibility grant; Carbon cannot deliver it. Stored under a new key so a
    /// binding saved by an older build does not silently override the new default.
    var hotkeyMain: HotKeyBinding {
        get { decodeBinding("hk.main.v2") ?? HotKeyBinding.fnDefault }
        set { encodeBinding("hk.main.v2", newValue); changed() }
    }

    /// Second binding for keyboards without a usable Fn ("Add another"); none by default.
    var hotkeyAlt: HotKeyBinding {
        get { decodeBinding("hk.alt.v2") ?? HotKeyBinding.unset }
        set { encodeBinding("hk.alt.v2", newValue); changed() }
    }

    /// Skills & MCP invocation (formerly Prompt Beta): Fn + Space by default.
    var hotkeyAssistant: HotKeyBinding {
        get { decodeBinding("hk.assistant") ?? HotKeyBinding.assistantDefault }
        set { encodeBinding("hk.assistant", newValue); changed() }
    }

    /// 翻译模式: dictate, and the cleaned-up text is inserted in the target language.
    var hotkeyTranslate: HotKeyBinding {
        get { decodeBinding("hk.translate") ?? HotKeyBinding.translateDefault }
        set { encodeBinding("hk.translate", newValue); changed() }
    }

    /// Re-insert the most recent transcript ("Paste last transcript").
    var hotkeyPasteLast: HotKeyBinding {
        get { decodeBinding("hk.pasteLast") ?? HotKeyBinding.pasteLastDefault }
        set { encodeBinding("hk.pasteLast", newValue); changed() }
    }

    private func decodeBinding(_ key: String) -> HotKeyBinding? {
        guard let data = d.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(HotKeyBinding.self, from: data)
    }

    private func encodeBinding(_ key: String, _ value: HotKeyBinding) {
        if let data = try? JSONEncoder().encode(value) { d.set(data, forKey: key) }
    }

    // MARK: dictation

    var onlineASRProvider: OnlineASRProvider {
        get { OnlineASRProvider(rawValue: d.string(forKey: "voice.onlineASRProvider") ?? "") ?? .local }
        set { d.set(newValue.rawValue, forKey: "voice.onlineASRProvider"); changed() }
    }

    var meetingASRProvider: OnlineASRProvider {
        get { OnlineASRProvider(rawValue: d.string(forKey: "meeting.asrProvider") ?? "") ?? .local }
        set { d.set(newValue.rawValue, forKey: "meeting.asrProvider"); changed() }
    }

    var doubaoSpeechSmoothing: Bool {
        get { bool("voice.doubaoSpeechSmoothing", default: true) }
        set { d.set(newValue, forKey: "voice.doubaoSpeechSmoothing"); changed() }
    }

    var doubaoHotwordTableID: String {
        get { d.string(forKey: "voice.doubaoHotwordTableID") ?? "" }
        set { d.set(newValue, forKey: "voice.doubaoHotwordTableID"); changed() }
    }

    var doubaoReplacementTableID: String {
        get { d.string(forKey: "voice.doubaoReplacementTableID") ?? "" }
        set { d.set(newValue, forKey: "voice.doubaoReplacementTableID"); changed() }
    }

    var doubaoVocabularyTables: DoubaoVocabularyTables {
        DoubaoVocabularyTables(hotwords: doubaoHotwordTableID, replacements: doubaoReplacementTableID)
    }

    var doubaoHotwords: String {
        get { d.string(forKey: "voice.doubaoHotwords") ?? "" }
        set { d.set(newValue, forKey: "voice.doubaoHotwords"); changed() }
    }

    var vocabularyReplacements: [VocabularyRule] {
        get {
            guard let data = d.data(forKey: "voice.vocabularyReplacements") else { return [] }
            return (try? JSONDecoder().decode([VocabularyRule].self, from: data)) ?? []
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            d.set(data, forKey: "voice.vocabularyReplacements")
            changed()
        }
    }

    var funASRWorkspaceID: String {
        get { d.string(forKey: "voice.funASRWorkspaceID") ?? "" }
        set { d.set(newValue, forKey: "voice.funASRWorkspaceID"); changed() }
    }

    var interfaceLanguage: String {
        get { L10n.normalized(d.string(forKey: L10n.preferenceKey)) }
        set { d.set(L10n.normalized(newValue), forKey: L10n.preferenceKey); changed() }
    }

    var language: String {
        get { VoiceLanguage(rawValue: d.string(forKey: "voice.language") ?? "auto")?.rawValue ?? "auto" }
        set { d.set(newValue, forKey: "voice.language"); changed() }
    }

    // Fun-ASR previously showed automatic detection even when an older model's
    // language hint was stored. Its explicit hint must therefore be a new choice,
    // not a silent migration of that hidden value.
    var funRecognitionLanguage: String {
        get {
            let value = d.string(forKey: "voice.funRecognitionLanguage") ?? "auto"
            return ["auto", "zh", "en", "ja"].contains(value) ? value : "auto"
        }
        set {
            d.set(["auto", "zh", "en", "ja"].contains(newValue) ? newValue : "auto", forKey: "voice.funRecognitionLanguage")
            changed()
        }
    }

    func recognitionLanguage(for modelId: String?) -> String {
        if onlineASRProvider != .local { return language }
        guard let modelId, !modelId.isEmpty else { return "auto" }
        return modelId == "mlx-fun-asr-nano-bf16" ? funRecognitionLanguage : language
    }

    var translateTarget: String {
        get { (TranslateLanguage(rawValue: d.string(forKey: "voice.translateTarget") ?? "") ?? .en).rawValue }
        set { d.set(newValue, forKey: "voice.translateTarget"); changed() }
    }

    var zhVariant: String {
        get { (ChineseVariant(rawValue: d.string(forKey: "voice.zhVariant") ?? "") ?? .hans).rawValue }
        set { d.set(newValue, forKey: "voice.zhVariant"); changed() }
    }

    /// Sent with every request ("zh=tw"); nil for simplified Chinese.
    var variantsHeader: String? { zhVariant == ChineseVariant.hans.rawValue ? nil : "zh=" + zhVariant }

    var formulaFormat: String {
        get { (FormulaFormat(rawValue: d.string(forKey: "voice.formulaFormat") ?? "") ?? .unicode).rawValue }
        set { d.set(newValue, forKey: "voice.formulaFormat"); changed() }
    }

    var strength: String {
        get { VoiceStrength.stored(d.string(forKey: "voice.strength")).rawValue }
        set { d.set(newValue, forKey: "voice.strength"); changed() }
    }

    /// The service's default translation prompt, shown for editing (a service test keeps them equal).
    static let defaultTranslatePrompt = "Translate academic and research content into {{to}} using precise disciplinary terminology and a formal scholarly register. Preserve the scope, uncertainty, complexity, and logical force of claims without simplifying or strengthening them. Treat quantitative expressions and author-year citations as protected source spans: copy formulas, statistical labels, values, brackets, ASCII punctuation, and author strings exactly as written, including forms such as `β = 0.42`, `95% CI [0.10, 0.74]`, `p < 0.05`, and `Smith et al. (2021)`; translate only the surrounding prose. Keep scientific notation, symbols, references, bibliographic data, abbreviations, and named methods accurate, using established target-language terminology where available outside those protected spans.\n{{title_prompt}}{{summary_prompt}}{{terms_prompt}}"

    private func promptDocument(_ kind: PromptKind) -> PromptDocument {
        PromptDocument(url: promptDirectory.appendingPathComponent(kind.filename))
    }

    func preparePrompt(_ kind: PromptKind) throws -> URL {
        let document = promptDocument(kind)
        try document.prepare {
            if kind == .translation, let legacy = d.string(forKey: Self.legacyTranslatePromptKey),
               !legacy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return legacy }
            return try kind.defaultText()
        }
        if kind == .asrEngineering, let text = try document.read(), kind.wasBundledDefault(text) {
            try document.write(kind.defaultText())
        }
        if kind == .translation { d.removeObject(forKey: Self.legacyTranslatePromptKey) }
        return document.url
    }

    func restorePrompt(_ kind: PromptKind) throws {
        try promptDocument(kind).write(kind.defaultText())
        if kind == .translation { d.removeObject(forKey: Self.legacyTranslatePromptKey) }
    }

    var doubaoASRScene: DoubaoASRScene {
        get { DoubaoASRScene(rawValue: d.string(forKey: "voice.doubaoASRScene") ?? "") ?? .custom }
        set { d.set(newValue.rawValue, forKey: "voice.doubaoASRScene"); changed() }
    }

    /// The custom file is independent of the picker, and saves take effect on the next dictation.
    var doubaoASRContext: String {
        let scene = doubaoASRScene
        if scene != .custom { return scene.context }
        return (try? promptDocument(.doubaoASRContext).read()) ?? ""
    }

    /// Read the latest editor save. Older preferences are used until the translation document is created.
    var customTranslatePrompt: String? {
        let value: String?
        do {
            value = try promptDocument(.translation).read() ?? d.string(forKey: Self.legacyTranslatePromptKey)
        } catch {
            return nil
        }
        let text = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let text, !text.isEmpty, text != Self.defaultTranslatePrompt else { return nil }
        return text
    }

    /// After 提示词模式 delivers a prompt, recommend one of the current app's models.
    var recommendModel: Bool {
        get { bool("voice.recommendModel", default: true) }
        set { d.set(newValue, forKey: "voice.recommendModel"); changed() }
    }

    /// Selecting text with the mouse offers a 「翻译」 button; the translation shows in a bubble.
    var selectionTranslate: Bool {
        get { bool("voice.selectionTranslate", default: true) }
        set { d.set(newValue, forKey: "voice.selectionTranslate"); changed() }
    }

    /// Empty uses locale default ("en" for English UI, follows shortcut for Chinese UI).
    /// "follow" explicitly follows the translation shortcut target.
    var selectionTranslateTarget: String {
        get {
            let raw = d.string(forKey: "voice.selectionTranslateTarget") ?? ""
            if raw == "follow" { return "follow" }
            return TranslateLanguage(rawValue: raw)?.rawValue ?? ""
        }
        set {
            let key = "voice.selectionTranslateTarget"
            if newValue == "follow" {
                d.set("follow", forKey: key)
            } else if let language = TranslateLanguage(rawValue: newValue) {
                d.set(language.rawValue, forKey: key)
            } else {
                d.removeObject(forKey: key)
            }
            changed()
        }
    }

    var selectionTranslateTargetPickerValue: String {
        get {
            let raw = selectionTranslateTarget
            if !raw.isEmpty { return raw }
            return L10n.language == "en" ? TranslateLanguage.en.rawValue : "follow"
        }
        set { selectionTranslateTarget = newValue }
    }

    func preferredSelectionTranslateTarget(uiLanguage: String) -> String {
        let target = selectionTranslateTarget
        if target == "follow" { return translateTarget }
        if !target.isEmpty { return target }
        return uiLanguage == "en" ? TranslateLanguage.en.rawValue : translateTarget
    }

    var preferredSelectionTranslateTarget: String {
        preferredSelectionTranslateTarget(uiLanguage: L10n.language)
    }

    /// What Quick Translate does when highlighted text is already in the preferred language:
    /// "skip" hides the floating button, "auto" flips Chinese ⇄ English, or any TranslateLanguage code.
    var selectionSameLanguageFallback: String {
        get {
            let raw = d.string(forKey: "voice.selectionSameLanguageFallback") ?? ""
            if raw == "skip" || raw == "auto" || TranslateLanguage(rawValue: raw) != nil { return raw }
            return ""
        }
        set {
            let key = "voice.selectionSameLanguageFallback"
            if newValue == "skip" || newValue == "auto" || TranslateLanguage(rawValue: newValue) != nil {
                d.set(newValue, forKey: key)
            } else {
                d.removeObject(forKey: key)
            }
            changed()
        }
    }

    func effectiveSelectionSameLanguageFallback(uiLanguage: String) -> String {
        let raw = selectionSameLanguageFallback
        if !raw.isEmpty { return raw }
        return uiLanguage == "en" ? "skip" : "auto"
    }

    var effectiveSelectionSameLanguageFallback: String {
        get { effectiveSelectionSameLanguageFallback(uiLanguage: L10n.language) }
        set { selectionSameLanguageFallback = newValue }
    }

    /// Read the text around the cursor at dictation start and send it as context.
    var readFieldContext: Bool {
        // Off by default (as on Windows): when on, text near the cursor and the window
        // title go to the cleanup model's provider with each dictation.
        get { bool("voice.fieldContext", default: false) }
        set { d.set(newValue, forKey: "voice.fieldContext"); changed() }
    }

    // MARK: audio

    var soundEnabled: Bool {
        get { bool("voice.sound", default: true) }
        set { d.set(newValue, forKey: "voice.sound"); changed() }
    }

    var muteWhileDictating: Bool {
        get { bool("voice.muteOthers", default: false) }
        set { d.set(newValue, forKey: "voice.muteOthers"); changed() }
    }

    var inputDeviceUID: String {
        get { d.string(forKey: "voice.inputDevice") ?? "" }
        set { d.set(newValue, forKey: "voice.inputDevice"); changed() }
    }

    var maxSeconds: Int {
        get { d.object(forKey: "voice.maxSeconds") == nil ? 1800 : d.integer(forKey: "voice.maxSeconds") }
        set { d.set(newValue, forKey: "voice.maxSeconds"); changed() }
    }

    // MARK: general

    var appearance: AppearancePreference {
        get { AppearancePreference(rawValue: d.string(forKey: "ui.appearance") ?? "") ?? .system }
        set { d.set(newValue.rawValue, forKey: "ui.appearance"); changed() }
    }

    /// "Show app in dock". On by default so the main window is one click away.
    var showInDock: Bool {
        get { bool("ui.showInDock", default: true) }
        set { d.set(newValue, forKey: "ui.showInDock"); changed() }
    }

    /// A Node.js chosen by the user; empty means "find it automatically".
    var nodePath: String {
        get { d.string(forKey: "service.nodePath") ?? "" }
        set { d.set(newValue.trimmingCharacters(in: .whitespaces), forKey: "service.nodePath"); changed() }
    }

    /// A huggingface.co mirror for the one-time model download; empty means huggingface.co.
    /// Where updates are downloaded from: auto, github or mirror (UpdateSources).
    var updateSource: String {
        get { d.string(forKey: "voice.updateSource").flatMap { UpdateSources.modes.contains($0) ? $0 : nil } ?? "auto" }
        set { d.set(newValue, forKey: "voice.updateSource"); changed() }
    }

    var modelMirror: String {
        get { d.string(forKey: "service.modelMirror") ?? "" }
        set { d.set(newValue.trimmingCharacters(in: .whitespaces), forKey: "service.modelMirror"); changed() }
    }

    /// "Show voice bar on desktop": a small resting bar at the bottom of the screen.
    ///
    /// Off by default (new key, so the earlier default-on does not carry over): it
    /// floats above every window and swallows clicks on the spot it covers, which
    /// interferes with normal work. People who want it turn it on in Settings.
    var showIdleBar: Bool {
        get { bool("ui.showIdleBar.v2", default: false) }
        set { d.set(newValue, forKey: "ui.showIdleBar.v2"); changed() }
    }

    var launchAtLogin: Bool {
        get { d.bool(forKey: "voice.launchAtLogin") }
        set { d.set(newValue, forKey: "voice.launchAtLogin"); changed() }
    }

    var needsPractice: Bool { d.bool(forKey: "ui.practiceGate.v1") && !onboardingDone }

    var onboardingDone: Bool {
        get { d.bool(forKey: "ui.onboardingDone.v1") }
        set { d.set(newValue, forKey: "ui.onboardingDone.v1"); if newValue { d.set(false, forKey: "ui.practiceGate.v1") }; changed() }
    }

    var recordingReadyHintShown: Bool {
        get { d.bool(forKey: "app-onboarding.onboardingCompletedFloatingBarStart") }
        set { d.set(newValue, forKey: "app-onboarding.onboardingCompletedFloatingBarStart") }
    }

    var recordingReminderLastShown: Date? {
        get { d.object(forKey: "ui.recordingReminderLastShown") as? Date }
        set { d.set(newValue, forKey: "ui.recordingReminderLastShown") }
    }

    var recommendedRecordingHintShown: Bool {
        get { d.bool(forKey: "ui.recommendedRecordingHintShown") }
        set { d.set(newValue, forKey: "ui.recommendedRecordingHintShown") }
    }

    /// Whether to build the pill panel shortly after launch.
    ///
    /// The panel costs ~35 MB resident and is only needed once dictation starts.
    /// Warming it early keeps the first recording's waveform frame complete;
    /// turning this off keeps idle memory at the floor and accepts that the very
    /// first recording may show the pill one frame late.
    var warmUpPill: Bool {
        get { d.object(forKey: "voice.warmUpPill") as? Bool ?? true }
        set { d.set(newValue, forKey: "voice.warmUpPill"); changed() }
    }

    // MARK: history

    var historyRetention: HistoryRetention {
        get { HistoryRetention(rawValue: d.string(forKey: "history.retention") ?? "") ?? .forever }
        set { d.set(newValue.rawValue, forKey: "history.retention"); changed() }
    }

    /// Keep the recording for five minutes (HistoryStore.audioLifetime) so History can retry
    /// with the same audio. The stored key keeps its old name.
    var keepAudio24h: Bool {
        get { bool("voice.keepAudio24h.v2", default: true) }
        set { d.set(newValue, forKey: "voice.keepAudio24h.v2"); changed() }
    }
}
