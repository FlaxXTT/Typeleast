import CryptoKit
import Foundation

// ServiceClient.swift - HTTP client for the TypeLeast local service
// (service/ in this repository: local speech recognition plus cleanup with the
// user's own model). The app starts that service itself (ServiceManager.swift).
// Foundation only: shared by the app target and the test-harness target.

// MARK: - Errors

final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

enum ServiceError: Error, CustomStringConvertible, Equatable {
    case noToken(String)
    case transport(String)
    case http(status: Int, code: String?, message: String)
    case decoding(String)
    /// The service answered, but the translation model did not deliver a usable result.
    case translationFailed(reason: String?)
    case translationIncomplete(TranslationProgress)
    /// Something answers on the service's port but could not prove it is the service this app started.
    case untrusted

    var description: String {
        switch self {
        case .noToken(let p): return "token unavailable: " + p
        case .transport(let m): return "service unreachable: " + m
        case .http(let s, let c, let m): return "HTTP " + String(s) + " " + (c ?? "") + " " + m
        case .decoding(let m): return "bad response: " + m
        case .translationFailed(let reason):
            switch reason {
            case "model-timeout": return L10n.text("翻译模型响应超时，请稍后重试或更换模型。")
            case "model-error:NETWORK": return L10n.text("无法连接翻译模型，请检查网络后重试。")
            case "model-error:HTTP_401", "model-error:HTTP_403", "no-api-key":
                return L10n.text("翻译模型授权失败，请检查 API Key 和访问权限。")
            case "model-error:HTTP_429": return L10n.text("翻译模型请求过于频繁，请稍后重试。")
            case "model-max-tokens": return L10n.text("译文超过模型输出上限，请缩短原文或更换模型。")
            case "fact-review": return L10n.text("译文未通过事实核对，请重试或更换模型。")
            case "cancelled": return L10n.text("翻译已取消。")
            default: return L10n.text("翻译失败，请重试或检查模型设置。")
            }
        case .translationIncomplete(let progress):
            return L10n.text("已翻译 {0}/{1} 批。请重试。", progress.completed, progress.total)
        case .untrusted: return "the local service could not prove its identity"
        }
    }

    /// Frozen contract: /health non-200 or any transport error means "service not running".
    var serviceUnavailable: Bool {
        switch self {
        case .noToken, .transport, .untrusted: return true
        case .http(let s, _, _): return s == 401 || s == 403 || s == 404 || s >= 500
        case .decoding, .translationFailed, .translationIncomplete: return false
        }
    }

    var statusCode: Int? {
        if case .http(let s, _, _) = self { return s }
        return nil
    }

    var isUnauthorized: Bool { statusCode == 401 }
}

@inline(__always)
func lenient<T: Decodable, K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ t: T.Type, _ k: K) -> T? {
    (try? c.decodeIfPresent(t, forKey: k)) ?? nil
}

struct SpeechModelOperation: Codable, Equatable {
    var modelId: String
    var phase: String
    var received: Double
    var total: Double
    var error: String?
    var running: Bool { ["downloading", "waiting", "loading", "committing"].contains(phase) }
    var problem: String {
        switch error {
        case "checksum-mismatch": return L10n.text("文件校验失败，请重新下载。")
        case "download-failed": return L10n.text("下载失败。请检查网络或镜像后重试。")
        case "model-not-installed": return L10n.text("模型文件不完整，请重新下载。")
        case "model-load-failed": return L10n.text("模型加载失败，请重试。")
        case "ENOSPC": return L10n.text("磁盘空间不足。请释放空间后重试。")
        case "EACCES", "EPERM": return L10n.text("无法保存模型设置。请检查文件权限。")
        default: return L10n.text("模型操作失败，请重试。")
        }
    }
}
struct SpeechModelOption: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var modelBytes: Double
    var sourceUrl: String
    var licenseUrl: String
    var canSetLanguage: Bool
    var installed: Bool
    var family: String?
    var precision: String?
    var category: String?
    var registered: Bool?
    var downloadable: Bool?
}
struct SpeechStorageItem: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var bytes: Double
    var partialBytes: Double
    var active: Bool
    var legacy: Bool
}

struct SpeechModelCatalog: Codable, Equatable {
    var activeModelId: String
    var models: [SpeechModelOption]
    var storage: [SpeechStorageItem]?
    var operation: SpeechModelOperation?
    var notice: String?
}

struct SpeechStatus: Codable, Equatable {
    var providerId: String?
    var modelId: String?
    var modelName: String?
    var displayName: String { (modelName?.isEmpty == false ? modelName : nil) ?? L10n.text("未选择语音模型") }
    var canSetLanguage: Bool?
    var languages: [String]?
    var operation: SpeechModelOperation?
    var notice: String?
    var ready: Bool?
    /// loading | ready | missing-model | downloading | error
    var phase: String?
    var error: String?
    /// Bytes so far while the models download.
    var downloadReceived: Double?
    var downloadTotal: Double?
    /// Size of the whole model set, for "下载语音模型（241 MB）".
    var modelBytes: Double?

    enum CodingKeys: String, CodingKey { case providerId, ready, phase, error, download, modelBytes, modelId, modelName, canSetLanguage, operation, notice, languages }
    enum DownloadKeys: String, CodingKey { case received, total }
    init() {}
    init(providerId: String?, ready: Bool?, phase: String?) {
        self.providerId = providerId
        self.ready = ready
        self.phase = phase
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        providerId = lenient(c, String.self, .providerId)
        modelId = lenient(c, String.self, .modelId)
        modelName = lenient(c, String.self, .modelName)
        canSetLanguage = lenient(c, Bool.self, .canSetLanguage)
        languages = lenient(c, [String].self, .languages)
        operation = lenient(c, SpeechModelOperation.self, .operation)
        notice = lenient(c, String.self, .notice)
        ready = lenient(c, Bool.self, .ready)
        phase = lenient(c, String.self, .phase)
        error = lenient(c, String.self, .error)
        modelBytes = lenient(c, Double.self, .modelBytes)
        if let d = try? c.nestedContainer(keyedBy: DownloadKeys.self, forKey: .download) {
            downloadReceived = lenient(d, Double.self, .received)
            downloadTotal = lenient(d, Double.self, .total)
        }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(providerId, forKey: .providerId)
        try c.encodeIfPresent(modelId, forKey: .modelId)
        try c.encodeIfPresent(modelName, forKey: .modelName)
        try c.encodeIfPresent(canSetLanguage, forKey: .canSetLanguage)
        try c.encodeIfPresent(languages, forKey: .languages)
        try c.encodeIfPresent(operation, forKey: .operation)
        try c.encodeIfPresent(notice, forKey: .notice)
        try c.encodeIfPresent(ready, forKey: .ready)
        try c.encodeIfPresent(phase, forKey: .phase)
        try c.encodeIfPresent(error, forKey: .error)
        try c.encodeIfPresent(modelBytes, forKey: .modelBytes)
    }

    var modelsMissing: Bool { phase == "missing-model" }
    var downloading: Bool { phase == "downloading" }
    /// 0...1 while downloading, else nil.
    var downloadFraction: Double? {
        guard downloading, let r = downloadReceived, let t = downloadTotal, t > 0 else { return nil }
        return min(1, max(0, r / t))
    }

    var summary: String {
        let p = providerId ?? "?"
        let r = (ready ?? false) ? "ready" : "not-ready"
        if let ph = phase, !ph.isEmpty { return p + " / " + r + " / " + ph }
        return p + " / " + r
    }
}

struct HealthResponse: Codable, Equatable {
    var ok: Bool = false
    /// "typeleast" for this project's service.
    var service: String?
    var version: String?
    var provider: String?
    var model: String?
    var speech: SpeechStatus?
    var pid: Int?

    enum CodingKeys: String, CodingKey { case ok, service, version, provider, model, speech, pid }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = lenient(c, Bool.self, .ok) ?? false
        service = lenient(c, String.self, .service)
        version = lenient(c, String.self, .version)
        provider = lenient(c, String.self, .provider)
        model = lenient(c, String.self, .model)
        speech = lenient(c, SpeechStatus.self, .speech)
        pid = lenient(c, Int.self, .pid)
    }

    var speechReady: Bool { speech?.ready ?? false }
}

// MARK: - Response models (frozen contract)

/// ms is either a number (history) or an object {transcribe,polish,total} (dictate).
struct MSBreakdown: Codable, Equatable {
    var transcribe: Double?
    var polish: Double?
    var total: Double?
    var raw: [String: Double]?

    enum CodingKeys: String, CodingKey { case transcribe, polish, total }
    init() {}
    init(transcribe: Double?, polish: Double?, total: Double?) {
        self.transcribe = transcribe
        self.polish = polish
        self.total = total
    }
    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let n = try? single.decode(Double.self) {
            total = n
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        transcribe = lenient(c, Double.self, .transcribe)
        polish = lenient(c, Double.self, .polish)
        total = lenient(c, Double.self, .total)
        if let dyn = try? decoder.container(keyedBy: DynKey.self) {
            var m: [String: Double] = [:]
            for k in dyn.allKeys {
                if let v = try? dyn.decode(Double.self, forKey: k) { m[k.stringValue] = v }
            }
            if !m.isEmpty { raw = m }
        }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(transcribe, forKey: .transcribe)
        try c.encodeIfPresent(polish, forKey: .polish)
        try c.encodeIfPresent(total, forKey: .total)
    }
    var summary: String {
        guard let t = total else { return "-" }
        return String(format: "%.0fms", t)
    }
}

struct DynKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init?(stringValue: String) { self.stringValue = stringValue; self.intValue = nil }
    init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
}

/// Prompt Beta: questions to answer before the prompt is written, or what the review did.
struct BetaInfo: Codable, Equatable {
    var sessionId: String?
    var questions: [String]?
    var confirmed: [String]?
    /// 拆解提示词: the selected prompt's core goals, before its details (confirmed).
    var goals: [String]?
    var round: Int?
    var ready: Bool?
    var notice: String?
    var issues: Int?
    var patched: Bool?
}

/// The model 提示词模式 recommends, from the current app's official page.
struct ModelRecommendation: Codable, Equatable {
    var app: String
    var model: String
    var reason: String
    var source: String
    /// Advice only. Absent or unknown values never imply a particular setting.
    var thinking: String? = nil
    var effort: String? = nil
    var effortReason: String? = nil
    var capabilitySource: String? = nil
    var capabilityModelSource: String? = nil
    var capabilityBasis: String? = nil
    var capabilityVerifiedAt: String? = nil

    enum CodingKeys: String, CodingKey {
        case app, model, reason, source, thinking, effort, effortReason, capabilitySource, capabilityModelSource, capabilityBasis, capabilityVerifiedAt
    }

    init(app: String, model: String, reason: String, source: String, thinking: String? = nil,
         effort: String? = nil, effortReason: String? = nil, capabilitySource: String? = nil,
         capabilityModelSource: String? = nil, capabilityBasis: String? = nil, capabilityVerifiedAt: String? = nil) {
        self.app = app; self.model = model; self.reason = reason; self.source = source
        self.thinking = thinking; self.effort = effort; self.effortReason = effortReason
        self.capabilitySource = capabilitySource
        self.capabilityModelSource = capabilityModelSource; self.capabilityBasis = capabilityBasis
        self.capabilityVerifiedAt = capabilityVerifiedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = try c.decode(String.self, forKey: .app)
        model = try c.decode(String.self, forKey: .model)
        reason = try c.decode(String.self, forKey: .reason)
        source = try c.decode(String.self, forKey: .source)
        thinking = lenient(c, String.self, .thinking)
        effort = lenient(c, String.self, .effort)
        effortReason = lenient(c, String.self, .effortReason)
        capabilitySource = lenient(c, String.self, .capabilitySource)
        capabilityModelSource = lenient(c, String.self, .capabilityModelSource)
        capabilityBasis = lenient(c, String.self, .capabilityBasis)
        capabilityVerifiedAt = lenient(c, String.self, .capabilityVerifiedAt)
    }

    /// Link only to the reviewed official pages; never trust arbitrary response URLs.
    private static let trustedSources: Set<String> = [
        "https://code.claude.com/docs/en/model-config",
        "https://help.openai.com/en/articles/20001516-managing-usage-with-gpt-6-astra-in-work-and-codex",
        "https://developers.openai.com/api/docs/models/gpt-6-astra",
        "https://developers.openai.com/api/docs/models/gpt-6.1-sol"
    ]
    private func trustedURL(_ raw: String?) -> URL? {
        guard let raw, Self.trustedSources.contains(raw) else { return nil }
        return URL(string: raw)
    }
    var capabilitySourceURL: URL? { trustedURL(capabilitySource) }
    var capabilityModelSourceURL: URL? { trustedURL(capabilityModelSource) }
    private var hasSourceEvidence: Bool {
        ["live-official", "verified-reference"].contains(capabilityBasis ?? "") && capabilitySourceURL != nil
    }
    var capabilityDate: String? {
        guard capabilityBasis == "verified-reference", let date = capabilityVerifiedAt,
              date.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        return date
    }

    var thinkingLabel: String {
        guard hasSourceEvidence else { return L10n.text("以目标应用设置为准") }
        switch thinking {
        case "on": return L10n.text("开启思考")
        case "off": return L10n.text("关闭思考")
        case "adaptive": return L10n.text("自适应思考")
        default: return L10n.text("以目标应用设置为准")
        }
    }

    var effortLabel: String {
        guard hasSourceEvidence else { return L10n.text("以目标应用设置为准") }
        switch effort {
        case "low": return L10n.text("低")
        case "medium": return L10n.text("中")
        case "high": return L10n.text("高")
        default: return L10n.text("以目标应用设置为准")
        }
    }

    var hasSupportedAdvice: Bool {
        hasSourceEvidence && (["on", "off", "adaptive"].contains(thinking ?? "") || ["low", "medium", "high"].contains(effort ?? ""))
    }
}

struct ModelRecommendationReply: Codable, Equatable {
    var recommendation: ModelRecommendation?
    var notice: String?
    var app: String?
}

/// A term the cleanup model corrected, kept in History for the description of the user's work.
struct TermCorrection: Codable, Equatable {
    var from: String
    var to: String
    var reason: String?
}

struct TaskProgress: Codable {
    var stage: String
    var completed: Int
    var total: Int
    var sourceCharacters: Int?
    var sourceWords: Int?
    var cleanupModelStarted: Bool { stage == "generating" || stage == "reviewing" }
    var label: String {
        switch stage {
        case "recognizing": return L10n.text("正在识别…")
        case "preparing": return L10n.text("正在理解全文…")
        case "generating": return total > 1 ? "thinking \(completed)/\(total)" : "thinking"
        case "checking": return L10n.text("正在检查完整性…")
        case "translating":
            if let characters = sourceCharacters, let words = sourceWords {
                return L10n.text("正在翻译…") + "  " + L10n.text("原文：{0} 字符 · {1} 词", characters, words)
            }
            return L10n.text("正在翻译…")
        default: return L10n.text("正在处理…")
        }
    }
}

/// A potential change to a spoken quantity that needs an explicit choice.
struct QualityReviewIssue: Codable, Equatable {
    var kind: String
    var source: String
    var candidate: String
}

struct QualityReview: Codable, Equatable {
    var kind: String
    var original: String
    var candidate: String
    var issues: [QualityReviewIssue]? = nil
}

struct TranslationProgress: Codable, Equatable {
    let text: String
    let completed: Int
    let total: Int
}

struct DictateResponse: Codable, Equatable {
    var task: String? = nil
    var requestId: String?
    var text: String = ""
    var raw: String = ""
    var fallback: Bool = false
    var fallbackReason: String?
    var offerFailover: Bool = false
    var switchedProvider: Bool = false
    /// A suspiciously noisy recording is held for explicit review, never pasted automatically.
    var noiseSuspected: Bool = false
    var noiseCandidate: String?
    var recognitionLanguage: String?
    var qualityReview: QualityReview?
    var model: String?
    var provider: String?
    var ms: MSBreakdown?
    var beta: BetaInfo?
    /// What the cleanup model corrected and understood; stored in History, never inserted.
    var corrections: [TermCorrection]?
    var intention: String?
    /// 翻译模式: the target language the text was written in.
    var translated: String?
    var translationProgress: TranslationProgress?
    /// Optional concise English effort recommendation for AI agent destinations (e.g. "Effort · High").
    var effortHint: String? = nil
    /// Prompt Beta asked questions: nothing to insert yet.
    var betaWaiting: Bool { beta?.sessionId?.isEmpty == false }
    var betaQuestions: [String] { beta?.sessionId == nil ? [] : (beta?.questions ?? []) }

    enum CodingKeys: String, CodingKey {
        case task, requestId, text, raw, fallback, fallbackReason, offerFailover, switchedProvider, noiseSuspected, noiseCandidate, recognitionLanguage, qualityReview, model, provider, ms, beta, translated, translationProgress, corrections, intention, effortHint
    }
    init() {}
    init(text: String, raw: String, fallback: Bool) {
        self.text = text
        self.raw = raw
        self.fallback = fallback
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        task = lenient(c, String.self, .task)
        requestId = lenient(c, String.self, .requestId)
        text = lenient(c, String.self, .text) ?? ""
        raw = lenient(c, String.self, .raw) ?? ""
        fallback = lenient(c, Bool.self, .fallback) ?? false
        fallbackReason = lenient(c, String.self, .fallbackReason)
        offerFailover = lenient(c, Bool.self, .offerFailover) ?? false
        switchedProvider = lenient(c, Bool.self, .switchedProvider) ?? false
        noiseSuspected = lenient(c, Bool.self, .noiseSuspected) ?? false
        noiseCandidate = lenient(c, String.self, .noiseCandidate)
        recognitionLanguage = lenient(c, String.self, .recognitionLanguage)
        qualityReview = lenient(c, QualityReview.self, .qualityReview)
        model = lenient(c, String.self, .model)
        provider = lenient(c, String.self, .provider)
        ms = lenient(c, MSBreakdown.self, .ms)
        beta = lenient(c, BetaInfo.self, .beta)
        translated = lenient(c, String.self, .translated)
        translationProgress = lenient(c, TranslationProgress.self, .translationProgress)
        corrections = lenient(c, [TermCorrection].self, .corrections).map { Array($0.prefix(40)) }
        intention = lenient(c, String.self, .intention)
        effortHint = lenient(c, String.self, .effortHint)
    }

    /// When fallback is true the service has ALREADY substituted the raw transcript into
    /// "text". Guard anyway against a service that only flips the flag.
    var insertableText: String {
        if betaWaiting || noiseSuspected || qualityReview != nil { return "" }
        if !text.isEmpty { return text }
        return raw
    }
}

struct PromptsChatItem: Codable, Equatable, Identifiable {
    var id: String
    var slug: String
    var title: String
    var description: String
    var contentPreview: String
    var category: String
    var tags: [String]
    var author: String
    var votes: Int
    var link: String
}

struct PromptsChatSearchResponse: Codable, Equatable {
    var query: String
    var effectiveQuery: String
    var count: Int
    var prompts: [PromptsChatItem]
}

struct PromptsChatDetail: Codable, Equatable, Identifiable {
    var id: String
    var slug: String
    var title: String
    var description: String
    var content: String
    var category: String
    var tags: [String]
    var author: String
    var link: String
}

struct ApiErrorBody: Codable, Equatable {
    var error: String?
    var code: String?
    enum CodingKeys: String, CodingKey { case error, code }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        error = lenient(c, String.self, .error)
        code = lenient(c, String.self, .code)
    }
}

// MARK: - Client

final class ServiceRequestCancellation {
    private let lock = NSLock()
    private var cancelled = false
    private var task: URLSessionTask?

    func start(_ next: URLSessionTask) throws {
        try lock.withLock {
            guard !cancelled else { throw URLError(.cancelled) }
            task = next
            next.resume()
        }
    }

    func cancel() {
        let current = lock.withLock {
            cancelled = true
            return task
        }
        current?.cancel()
    }
}

final class ServiceClient {
    static let shared: ServiceClient = {
        let client = ServiceClient(managedChild: true)
        client.secureTransport = true
        client.profileFilter = { candidate in
            guard !candidate.isEmpty else { return "" }
            let current = { HistoryStore.shared.profileForDispatch(candidate) }
            return Thread.isMainThread ? current() : DispatchQueue.main.sync(execute: current)
        }
        return client
    }()

    init(managedChild: Bool = false) { self.managedChild = managedChild }
    /// Revalidate saved review/failover copies when a new request is dispatched.
    var secureTransport = false
    var profileFilter: (String) -> String = { $0 }

    /// The service's state folder: ~/Library/Application Support/TypeLeast
    /// (TYPELEAST_HOME overrides it, as it does for the service).
    static var stateDirectory: String {
        if let override = ProcessInfo.processInfo.environment["TYPELEAST_HOME"], !override.isEmpty { return override }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("TypeLeast", isDirectory: true).path
    }

    /// Base URL of the local service.
    ///
    /// The service binds an **OS-assigned port that changes on every start**. The
    /// app learns it from the service's ready line (ServiceManager calls `usePort`),
    /// Standalone developer clients may use the runtime file. Managed app clients
    /// never accept a replacement endpoint from that file. Until a port is known this points at port 1,
    /// where nothing listens.
    var baseURL: URL {
        get { proofLock.withLock { endpointURL } }
        set { proofLock.withLock { endpointURL = newValue; verifiedBase = nil; endpointEpoch += 1 } }
    }
    private var endpointURL = URL(string: "http://127.0.0.1:1")!
    private var endpointEpoch = 0
    private var managedChild = false

    /// Descriptor published by the service: `{ port, pid, version, startedAt }`.
    var runtimePath: String = (ServiceClient.stateDirectory as NSString).appendingPathComponent("runtime.json")

    /// Last port discovery outcome, for diagnostics in the menu.
    private(set) var lastDiscoveredPort: Int?
    var tokenPath: String = (ServiceClient.stateDirectory as NSString).appendingPathComponent("api-token")
    /// Test seam: when set, the token file is not read.
    var tokenOverride: String?
    var healthTimeout: TimeInterval = 3
    private let generationLock = NSLock()
    private var generationEpoch = 0
    private var generationTasks: [UUID:URLSessionDataTask] = [:]
    private func epoch() -> Int { generationLock.lock();defer {generationLock.unlock()};return generationEpoch }
    /// Capture before dispatching work so a cancellation cannot be missed while it is queued.
    func generationTicket() -> Int { epoch() }
    func cancelGeneration() {
        generationLock.lock();generationEpoch += 1;let tasks = Array(generationTasks.values);generationLock.unlock()
        for task in tasks { task.cancel() }
    }
    var dictateTimeout: TimeInterval = 600

    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpShouldUsePipelining = false
        cfg.httpMaximumConnectionsPerHost = 2
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }()

    private final class Box {
        var data: Data?
        var response: HTTPURLResponse?
        var error: Error?
    }

    // MARK: token (contract 1: read at request time)

    func loadToken() -> String? {
        if let t = tokenOverride {
            let v = t.trimmingCharacters(in: .whitespacesAndNewlines)
            return v.isEmpty ? nil : v
        }
        guard let raw = try? String(contentsOfFile: tokenPath, encoding: .utf8) else { return nil }
        let v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    func tokenFileExists() -> Bool { FileManager.default.fileExists(atPath: tokenPath) }

    // MARK: port discovery

    /// Port the service published, or nil when the file is absent or malformed.
    func publishedPort() -> Int? {
        guard let data = FileManager.default.contents(atPath: runtimePath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let port = json["port"] as? Int,
              port > 0, port < 65_536
        else { return nil }
        return port
    }

    /// Point `baseURL` at the published port.
    /// @returns true when a port was published and applied.
    @discardableResult
    func discoverBaseURL() -> Bool {
        // A writable runtime file is discovery for standalone developer clients only.
        // Production endpoints come exclusively from the current child's private pipe.
        proofLock.withLock {
            guard !managedChild, let port = publishedPort() else { return false }
            lastDiscoveredPort = port
            endpointURL = URL(string: "http://127.0.0.1:" + String(port))!
            verifiedBase = nil; endpointEpoch += 1
            return true
        }
    }

    /// Point `baseURL` at a port the service reported (its ready line).
    func usePort(_ port: Int) {
        guard port > 0, port < 65_536 else { return }
        proofLock.withLock {
            lastDiscoveredPort = port
            endpointURL = URL(string: "http://127.0.0.1:" + String(port))!
            verifiedBase = nil; endpointEpoch += 1
        }
    }

    /// The service this app started has stopped: point nowhere and forget that its port
    /// proved itself. Another program may take that port before the service is back, so
    /// whatever answers there next must answer the challenge again.
    func invalidatePort() {
        proofLock.withLock {
            verifiedBase = nil
            endpointURL = URL(string: "http://127.0.0.1:1")!
            endpointEpoch += 1
        }
    }

    /// Run one request, and on a transport failure re-read the published port and
    /// retry exactly once.
    ///
    /// A transport failure here almost always means "the service restarted and got
    /// a new port", so one rediscovery recovers without restarting the app.
    /// A decoding or HTTP error is a real answer and is not retried.
    private func withPortRetry<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as ServiceError {
            guard case .transport(let message) = error, message != "cancelled" else { throw error }
            let before = baseURL
            guard discoverBaseURL(), baseURL != before else { throw error }
            return try body()
        }
    }

    // MARK: plumbing

    private func makeRequest(path: String, method: String, token: String,
                             headers: [String: String] = [:], body: Data? = nil,
                             timeout: TimeInterval, proofEndpoint: URL? = nil) throws -> URLRequest {
        let base = try proofLock.withLock { () throws -> URL in
            if let proofEndpoint { return proofEndpoint }
            if managedChild && (proofKeyValue == nil || (!secureTransport && verifiedBase != endpointURL)) { throw ServiceError.untrusted }
            return endpointURL
        }
        guard let url = URL(string: base.absoluteString + path) else {
            throw ServiceError.transport("bad url " + baseURL.absoluteString + path)
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let b = body {
            req.httpBody = b
            req.setValue(String(b.count), forHTTPHeaderField: "Content-Length")
        }
        return req
    }

    @discardableResult
    private func performSync(_ request: URLRequest, timeout: TimeInterval, generation: Int? = nil,
                             cancellation: ServiceRequestCancellation? = nil) throws -> (Data, HTTPURLResponse) {
        let identity = proofLock.withLock { (proofKeyValue, endpointEpoch) }
        let requestID = UUID().uuidString
        var wire = request
        var channelKey: SymmetricKey?
        if secureTransport {
            guard let secret = identity.0, let bytes = Data(hexString: secret), bytes.count == 32,
                  let url = request.url else { throw ServiceError.untrusted }
            let key = SymmetricKey(data: bytes); channelKey = key
            let headers = Dictionary(uniqueKeysWithValues: (request.allHTTPHeaderFields ?? [:]).map { ($0.key.lowercased(), $0.value) })
            let payload: [String: Any] = ["method": request.httpMethod ?? "GET", "path": url.path + (url.query.map { "?" + $0 } ?? ""),
                                          "headers": headers, "body": (request.httpBody ?? Data()).base64EncodedString()]
            let encoded = try JSONSerialization.data(withJSONObject: payload)
            let sealed = try AES.GCM.seal(encoded, using: key, authenticating: Data("typeleast-v1:request:\(requestID)".utf8))
            guard let combined = sealed.combined else { throw ServiceError.untrusted }
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            components.path = "/secure"; components.query = nil
            guard let secureURL = components.url else { throw ServiceError.untrusted }
            wire = URLRequest(url: secureURL); wire.httpMethod = "POST"; wire.timeoutInterval = timeout
            wire.setValue(requestID, forHTTPHeaderField: "x-typeleast-request")
            wire.setValue("application/octet-stream", forHTTPHeaderField: "content-type")
            wire.httpBody = combined
        }
        let (data, r) = try sendSync(wire, timeout: timeout, generation: generation, cancellation: cancellation)
        if let key = channelKey {
            do {
                guard r.statusCode == 200,
                      proofLock.withLock({ endpointEpoch == identity.1 && proofKeyValue == identity.0 }) else { throw ServiceError.untrusted }
                let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key,
                                            authenticating: Data("typeleast-v1:response:\(requestID)".utf8))
                guard let object = try JSONSerialization.jsonObject(with: clear) as? [String: Any],
                      let status = object["status"] as? Int, (100...599).contains(status),
                      let encoded = object["body"] as? String, let body = Data(base64Encoded: encoded),
                      let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil) else { throw ServiceError.untrusted }
                return (body, response)
            } catch { throw ServiceError.untrusted }
        }
        return (data, r)
    }

    private func sendSync(_ request: URLRequest, timeout: TimeInterval, generation: Int? = nil,
                          cancellation: ServiceRequestCancellation? = nil) throws -> (Data, HTTPURLResponse) {
        let sem = DispatchSemaphore(value: 0)
        let box = Box()
        let task = session.dataTask(with: request) { d, r, e in
            box.data = d
            box.response = r as? HTTPURLResponse
            box.error = e
            sem.signal()
        }
        let taskID = UUID()
        if let generation {
            generationLock.lock()
            guard generation == generationEpoch else { generationLock.unlock(); throw ServiceError.transport("cancelled") }
            generationTasks[taskID] = task;generationLock.unlock()
        }
        defer { generationLock.lock();generationTasks[taskID] = nil;generationLock.unlock() }
        if let cancellation { try cancellation.start(task) }
        else { task.resume() }
        if sem.wait(timeout: .now() + timeout + 5) == .timedOut {
            task.cancel()
            throw ServiceError.transport("timeout after " + String(format: "%.0fs", timeout))
        }
        if let e = box.error { throw ServiceError.transport(e.localizedDescription) }
        guard let r = box.response else { throw ServiceError.transport("no response") }
        return (box.data ?? Data(), r)
    }

    private func httpError(_ resp: HTTPURLResponse, _ data: Data) -> ServiceError {
        let body = (try? JSONDecoder().decode(ApiErrorBody.self, from: data)) ?? ApiErrorBody()
        return .http(status: resp.statusCode, code: body.code, message: body.error ?? "")
    }

    /// Contract: token is read at request time; after a 401 re-read it once and retry.
    func withTokenRetry<T>(_ op: (String) throws -> T) throws -> T {
        guard let t1 = loadToken() else { throw ServiceError.noToken(tokenPath) }
        do {
            try ensureVerified(token: t1)
            return try op(t1)
        } catch let e as ServiceError where e.isUnauthorized {
            guard let t2 = loadToken(), t2 != t1 else { throw e }
            try ensureVerified(token: t2)
            return try op(t2)
        }
    }

    // MARK: service identity

    /// The secret this app gave the service it started (hex), or nil when it started none
    /// (tests, a service run by hand): then nothing is checked.
    var proofKey: String? {
        get { proofLock.withLock { proofKeyValue } }
        set { proofLock.withLock {
            proofKeyValue = newValue; verifiedBase = nil; endpointEpoch += 1
            if newValue != nil { managedChild = true }
        } }
    }
    private var proofKeyValue: String?
    private var verifiedBase: URL?
    private let proofLock = NSLock()

    /// HMAC-SHA256(key, challenge) in hex, as the service computes it.
    static func proof(key: String, challenge: String) -> String? {
        guard let keyData = Data(hexString: key) else { return nil }
        let mac = HMAC<SHA256>.authenticationCode(for: Data(challenge.utf8), using: SymmetricKey(data: keyData))
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    /// Before anything (an API key above all) goes to a port read from runtime.json, the
    /// listener there must answer a fresh challenge with the secret only our own child has.
    private func ensureVerified(token: String) throws {
        if secureTransport {
            guard proofLock.withLock({ proofKeyValue != nil }) else { throw ServiceError.untrusted }
            return
        }
        let (key, base, epoch, managed) = proofLock.withLock { (proofKeyValue, endpointURL, endpointEpoch, managedChild) }
        guard let key else { if managed { throw ServiceError.untrusted }; return }
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw ServiceError.untrusted }
        let challenge = bytes.map { String(format: "%02x", $0) }.joined()
        let req = try makeRequest(path: "/api/voice-polish/health", method: "GET", token: token,
                                  headers: ["x-typeleast-challenge": challenge], timeout: healthTimeout, proofEndpoint: base)
        let (data, resp) = try performSync(req, timeout: healthTimeout)
        guard resp.statusCode == 200 else { throw httpError(resp, data) }
        let answer = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["proof"] as? String
        guard let answer, let expected = ServiceClient.proof(key: key, challenge: challenge),
              answer.count == expected.count, answer.lowercased() == expected else { throw ServiceError.untrusted }
        try proofLock.withLock {
            guard endpointEpoch == epoch, endpointURL == base, proofKeyValue == key else { throw ServiceError.untrusted }
            verifiedBase = base
        }
    }

    // MARK: endpoints

    func healthSync() throws -> HealthResponse {
        try withPortRetry { try healthOnce() }
    }

    func healthOnce() throws -> HealthResponse {
        try withTokenRetry { token in
            let req = try makeRequest(path: "/api/voice-polish/health", method: "GET",
                                      token: token, timeout: healthTimeout)
            let (data, resp) = try performSync(req, timeout: healthTimeout)
            guard resp.statusCode == 200 else { throw httpError(resp, data) }
            do { return try JSONDecoder().decode(HealthResponse.self, from: data) }
            catch { throw ServiceError.decoding(String(describing: error)) }
        }
    }

    /// Upper bound for the encoded field context header; the service refuses anything larger.
    static let maxContextHeaderBytes = 8 * 1024

    /// Field context travels as base64(JSON) in `x-voice-context`: header values must be
    /// ASCII, and the WAV body stays a plain WAV so the frozen body contract is untouched.
    static func encodeContextHeader(_ json: Data?) -> String? {
        guard let json = json, !json.isEmpty else { return nil }
        let encoded = json.base64EncodedString()
        return encoded.utf8.count <= maxContextHeaderBytes ? encoded : nil
    }

    /// The user's own model route travels as base64(JSON) in `x-voice-llm`. It carries the
    /// API key, so it only ever goes to the local service on 127.0.0.1, which uses it
    /// for that one request and stores nothing.
    static func encodeRouteHeader(_ route: LLMRoute?) -> String? {
        guard let route = route, let json = try? JSONEncoder().encode(route) else { return nil }
        return json.base64EncodedString()
    }

    /// `profile`: the description of the user's work learned from History, sent with every
    /// dictation; the service keeps no copy.
    func dictateSync(wav: Data, language: String, appBundleId: String, strength: String,
                     fieldContext: Data? = nil, llm: LLMRoute? = nil, betaSession: String? = nil,
                     translateTo: String? = nil, variants: String? = nil, profile: String = "", baseline: String? = nil, translatePrompt: String? = nil, hasConfiguredBackups: Bool = false,
                     skipCleanup: Bool = false, shortCleanup: ShortDictationCleanup? = nil,
                     recognitionOnly: Bool = false, speechModelID: String? = nil, generationTicket: Int? = nil,
                     onProgress: ((TaskProgress) -> Void)? = nil, onCleanupStart: (() -> Void)? = nil) throws -> DictateResponse {
        let generation = generationTicket ?? epoch()
        return try withPortRetry { try dictateOnce(wav: wav, language: language, appBundleId: appBundleId,
                                            strength: strength, fieldContext: fieldContext,
                                            llm: llm, betaSession: betaSession,
                                            translateTo: translateTo, variants: variants, profile: profile, baseline: baseline, translatePrompt: translatePrompt, hasConfiguredBackups: hasConfiguredBackups,
                                            skipCleanup: skipCleanup, shortCleanup: shortCleanup, recognitionOnly: recognitionOnly, speechModelID: speechModelID, onProgress: onProgress,
                                            onCleanupStart: onCleanupStart, generation: generation) }
    }

    /// The body of /dictate: a JSON object (its length in x-voice-meta-bytes), then the WAV.
    /// `baseline`: 提示词模式's draft, the text that was selected when it started.
    static func dictateBody(wav: Data, profile: String, baseline: String? = nil, translatePrompt: String? = nil,
                            hasConfiguredBackups: Bool = false, skipCleanup: Bool = false,
                            shortCleanup: ShortDictationCleanup? = nil) -> (body: Data, metaBytes: Int) {
        var meta: [String: Any] = [:]
        if !profile.isEmpty { meta["profile"] = profile }
        if let baseline, !baseline.isEmpty { meta["baseline"] = baseline }
        if let translatePrompt, !translatePrompt.isEmpty { meta["translatePrompt"] = translatePrompt }
        if hasConfiguredBackups { meta["hasConfiguredBackups"] = true }
        if skipCleanup { meta["skipCleanup"] = true }
        if let shortCleanup { meta["shortCleanup"] = shortCleanup.requestObject }
        guard !meta.isEmpty, let json = try? JSONSerialization.data(withJSONObject: meta) else { return (wav, 0) }
        return (json + wav, json.count)
    }

    func polishSync(text: String, language: String, strength: String, llm: LLMRoute?, translateTo: String?, variants: String?, profile: String = "", fieldContext: Data? = nil, betaSession: String? = nil, source: String? = nil, translatePrompt: String? = nil, baseline: String? = nil, appHint: String? = nil, generationTicket: Int? = nil, llmBackups: [LLMRoute] = [], hasConfiguredBackups: Bool = false, retryInitial: Bool = false, betaSkip: Bool = false, skipCleanup: Bool = false, shortCleanup: ShortDictationCleanup? = nil, protectedTerms: [String] = [], cancellation: ServiceRequestCancellation? = nil, onCleanupStart: (() -> Void)? = nil) throws -> DictateResponse {
        let generation = generationTicket ?? epoch()
        return try withPortRetry { try withTokenRetry { token in
            var body: [String: Any] = ["text": text, "language": language, "strength": strength, "task": translateTo == nil ? (strength == "promptbeta" ? "assistant" : "dictation") : "translation"]
            let requestID = onCleanupStart == nil ? nil : UUID().uuidString
            if let requestID { body["requestId"] = requestID }
            if let llm, let data = try? JSONEncoder().encode(llm), let route = try? JSONSerialization.jsonObject(with: data) { body["llm"] = route }
            if !llmBackups.isEmpty, let data = try? JSONEncoder().encode(llmBackups), let routes = try? JSONSerialization.jsonObject(with: data) { body["llmBackups"] = routes }
            if hasConfiguredBackups { body["hasConfiguredBackups"] = true }
            if retryInitial { body["retryInitial"] = true }
            if betaSkip { body["betaSkip"] = true }
            if skipCleanup { body["skipCleanup"] = true }
            if let shortCleanup { body["shortCleanup"] = shortCleanup.requestObject }
            if !protectedTerms.isEmpty { body["protectedTerms"] = protectedTerms }
            if let fieldContext, let context = try? JSONSerialization.jsonObject(with: fieldContext) { body["fieldContext"] = context }
            if let translateTo { body["translateTo"] = translateTo }
            if let variants { body["variants"] = variants }
            if let betaSession { body["betaSession"] = betaSession }
            if let baseline, !baseline.isEmpty { body["baseline"] = baseline }
            if let appHint, !appHint.isEmpty { body["appHint"] = appHint }
            if let source { body["source"] = source }
            let currentProfile = profileFilter(profile)
            if !currentProfile.isEmpty { body["profile"] = currentProfile }
            if let translatePrompt, !translatePrompt.isEmpty { body["translatePrompt"] = translatePrompt }
            let req = try makeRequest(path: "/api/voice-polish/polish", method: "POST", token: token,
                                      headers: ["content-type": "application/json"], body: JSONSerialization.data(withJSONObject: body), timeout: dictateTimeout)
            let timer = requestID.flatMap { watchTaskProgress(requestID: $0, token: token, generation: generation, onCleanupStart: onCleanupStart) }
            defer { timer?.cancel() }
            let (data, response) = try performSync(req, timeout: dictateTimeout, generation: generation, cancellation: cancellation)
            guard response.statusCode == 200 else { throw httpError(response, data) }
            return try JSONDecoder().decode(DictateResponse.self, from: data)
        } }
    }

    /// Prompt Beta: write the prompt now (skip), with `answer` (chosen but not yet sent), or forget
    /// the questions (cancel).
    func betaSync(sessionId: String, skip: Bool, appBundleId: String, llm: LLMRoute?,
                  variants: String? = nil, answer: String? = nil, llmBackups: [LLMRoute] = [], hasConfiguredBackups: Bool = false, generationTicket: Int? = nil) throws -> DictateResponse {
        let generation = generationTicket ?? epoch()
        return try withPortRetry { try withTokenRetry { token in
            var headers = ["content-type": "application/json", "x-voice-app": appBundleId]
            if let variants { headers["x-voice-variants"] = variants }
            if let route = ServiceClient.encodeRouteHeader(llm) { headers["x-voice-llm"] = route }
            var fields: [String: Any] = ["sessionId": sessionId]
            if skip, let answer, !answer.isEmpty { fields["answer"] = answer }
            if hasConfiguredBackups { fields["hasConfiguredBackups"] = true }
            if !llmBackups.isEmpty, let data = try? JSONEncoder().encode(llmBackups), let routes = try? JSONSerialization.jsonObject(with: data) { fields["llmBackups"] = routes }
            let body = try JSONSerialization.data(withJSONObject: fields)
            let path = "/api/voice-polish/assistant/" + (skip ? "finish" : "cancel")
            let req = try makeRequest(path: path, method: "POST", token: token, headers: headers, body: body,
                                      timeout: max(dictateTimeout, 300))
            let (data, resp) = try performSync(req, timeout: max(dictateTimeout, 300),generation:skip ? generation : nil)
            guard resp.statusCode == 200 else { throw httpError(resp, data) }
            if !skip { return DictateResponse() }
            do { return try JSONDecoder().decode(DictateResponse.self, from: data) }
            catch { throw ServiceError.decoding(String(describing: error)) }
        } }
    }

    private func dictateOnce(wav: Data, language: String, appBundleId: String, strength: String,
                             fieldContext: Data?, llm: LLMRoute?, betaSession: String?,
                             translateTo: String?, variants: String?, profile: String, baseline: String?, translatePrompt: String?, hasConfiguredBackups: Bool, skipCleanup: Bool, shortCleanup: ShortDictationCleanup?,
                             recognitionOnly: Bool, speechModelID: String?, onProgress: ((TaskProgress) -> Void)?, onCleanupStart: (() -> Void)?, generation: Int) throws -> DictateResponse {
        try withTokenRetry { token in
            let requestID = UUID().uuidString
            var headers: [String: String] = [
                "content-type": "audio/wav",
                "x-request-id": requestID,
                "x-voice-language": language,
                "x-voice-app": appBundleId,
                "x-voice-strength": strength,
                "x-voice-task": translateTo == nil ? (strength == "promptbeta" ? "assistant" : "dictation") : "translation",
            ]
            if let context = ServiceClient.encodeContextHeader(fieldContext) {
                headers["x-voice-context"] = context
            }
            if let route = ServiceClient.encodeRouteHeader(llm) {
                headers["x-voice-llm"] = route
            }
            if let betaSession { headers["x-voice-beta-session"] = betaSession }
            if let translateTo { headers["x-voice-translate"] = translateTo }
            if let variants { headers["x-voice-variants"] = variants }
            if recognitionOnly { headers["x-voice-recognition-only"] = "1" }
            if let speechModelID, !speechModelID.isEmpty { headers["x-voice-speech-model"] = speechModelID }
            // Prompt Beta makes up to four model calls in one request.
            let timeout = strength == "promptbeta" ? max(dictateTimeout, 300) : dictateTimeout
            let payload = ServiceClient.dictateBody(wav: wav, profile: profileFilter(profile), baseline: baseline, translatePrompt: translatePrompt, hasConfiguredBackups: hasConfiguredBackups, skipCleanup: skipCleanup, shortCleanup: shortCleanup)
            headers["x-voice-meta-bytes"] = String(payload.metaBytes)
            let req = try makeRequest(path: "/api/voice-polish/dictate", method: "POST",
                                      token: token, headers: headers, body: payload.body, timeout: timeout)
            let timer = recognitionOnly ? nil : watchTaskProgress(requestID: requestID, token: token, generation: generation,
                                                                  onProgress: onProgress, onCleanupStart: onCleanupStart)
            defer { timer?.cancel() }
            let (data, resp) = try performSync(req, timeout: timeout,generation:generation)
            guard resp.statusCode == 200 else { throw httpError(resp, data) }
            do { return try JSONDecoder().decode(DictateResponse.self, from: data) }
            catch { throw ServiceError.decoding(String(describing: error)) }
        }
    }

    private func watchTaskProgress(requestID: String, token: String, generation: Int,
                                   onProgress: ((TaskProgress) -> Void)? = nil,
                                   onCleanupStart: (() -> Void)?) -> DispatchSourceTimer? {
        guard onProgress != nil || onCleanupStart != nil else { return nil }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "TypeLeast.progress"))
        if onCleanupStart != nil {
            timer.schedule(deadline: .now() + .milliseconds(60), repeating: .milliseconds(120), leeway: .milliseconds(15))
        } else {
            timer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1))
        }
        var reportedCleanup = false
        timer.setEventHandler { [weak self, weak timer] in
            guard let self, let timer, !timer.isCancelled,
                  let poll = try? self.makeRequest(path: "/api/voice-polish/tasks/progress?id=" + requestID,
                                                   method: "GET", token: token, timeout: 3),
                  let (data, response) = try? self.performSync(poll, timeout: 3, generation: generation),
                  response.statusCode == 200, !timer.isCancelled,
                  let progress = try? JSONDecoder().decode(TaskProgress.self, from: data) else { return }
            onProgress?(progress)
            if let onCleanupStart, !reportedCleanup, progress.cleanupModelStarted {
                reportedCleanup = true
                if onProgress == nil { timer.cancel() }
                onCleanupStart()
            }
        }
        timer.resume()
        return timer
    }

    /// One request of the meeting job (see Meeting.swift).
    func sendMeeting<T>(path: String, body: Data?, headers: [String: String], timeout: TimeInterval, decode: (Data) throws -> T) throws -> T {
        try withPortRetry { try withTokenRetry { token in
            let req = try makeRequest(path: "/api/voice-polish" + path, method: body == nil ? "GET" : "POST", token: token, headers: headers, body: body, timeout: timeout)
            let (data, response) = try performSync(req, timeout: timeout)
            guard (200..<300).contains(response.statusCode) else { throw httpError(response, data) }
            return try decode(data)
        } }
    }

    func speechModelsSync() throws -> SpeechModelCatalog {
        try withPortRetry { try withTokenRetry { token in
            let req = try makeRequest(path: "/api/voice-polish/models", method: "GET", token: token, timeout: healthTimeout)
            let (data, response) = try performSync(req, timeout: healthTimeout)
            guard response.statusCode == 200 else { throw httpError(response, data) }
            return try JSONDecoder().decode(SpeechModelCatalog.self, from: data)
        } }
    }

    func setLocalASREnabledSync(_ enabled: Bool) throws {
        try withPortRetry { try withTokenRetry { token in
            let body = try JSONEncoder().encode(["enabled": enabled])
            let request = try makeRequest(path: "/api/voice-polish/models/local-asr", method: "PUT", token: token,
                headers: ["content-type": "application/json"], body: body, timeout: healthTimeout)
            let (data, response) = try performSync(request, timeout: healthTimeout)
            guard response.statusCode == 200 else { throw httpError(response, data) }
        } }
    }

    func localModelActionSync(path: String, body: [String: Any]) throws -> Data {
        try withPortRetry { try withTokenRetry { token in
            let payload = try JSONSerialization.data(withJSONObject: body)
            let request = try makeRequest(path: "/api/voice-polish/models/" + path, method: "POST", token: token,
                headers: ["content-type": "application/json"], body: payload, timeout: 60)
            let (data, response) = try performSync(request, timeout: 60)
            guard response.statusCode == 200 || response.statusCode == 202 else { throw httpError(response, data) }
            return data
        } }
    }

    func searchPromptsChatSync(query: String, limit: Int = 12) throws -> PromptsChatSearchResponse {
        try withPortRetry { try withTokenRetry { token in
            let payload = try JSONSerialization.data(withJSONObject: ["query": query, "limit": limit])
            let request = try makeRequest(path: "/api/voice-polish/prompts-chat/search", method: "POST", token: token,
                headers: ["content-type": "application/json"], body: payload, timeout: 12)
            let (data, response) = try performSync(request, timeout: 12)
            guard response.statusCode == 200 else { throw httpError(response, data) }
            return try JSONDecoder().decode(PromptsChatSearchResponse.self, from: data)
        } }
    }

    func getPromptChatSync(id: String) throws -> PromptsChatDetail {
        try withPortRetry { try withTokenRetry { token in
            let payload = try JSONSerialization.data(withJSONObject: ["id": id])
            let request = try makeRequest(path: "/api/voice-polish/prompts-chat/get", method: "POST", token: token,
                headers: ["content-type": "application/json"], body: payload, timeout: 12)
            let (data, response) = try performSync(request, timeout: 12)
            guard response.statusCode == 200 else { throw httpError(response, data) }
            return try JSONDecoder().decode(PromptsChatDetail.self, from: data)
        } }
    }

    func importPromptChatSkillSync(_ detail: PromptsChatDetail) throws {
        try withPortRetry { try withTokenRetry { token in
            let payload = try JSONSerialization.data(withJSONObject: [
                "id": detail.id,
                "slug": detail.slug,
                "title": detail.title,
                "description": detail.description,
                "content": detail.content,
                "link": detail.link,
            ])
            let request = try makeRequest(path: "/api/voice-polish/prompts-chat/import-skill", method: "POST", token: token,
                headers: ["content-type": "application/json"], body: payload, timeout: 15)
            let (data, response) = try performSync(request, timeout: 15)
            guard response.statusCode == 200 else { throw httpError(response, data) }
        } }
    }

    func registerPromptsChatMcpSync() throws {
        try withPortRetry { try withTokenRetry { token in
            let payload = Data("{}".utf8)
            let request = try makeRequest(path: "/api/voice-polish/prompts-chat/register-mcp", method: "POST", token: token,
                headers: ["content-type": "application/json"], body: payload, timeout: 15)
            let (data, response) = try performSync(request, timeout: 15)
            guard response.statusCode == 200 else { throw httpError(response, data) }
        } }
    }

    func speechModelActionSync(id: String, download: Bool = false, cancel: Bool = false, endpoint: String = "", activate: Bool = true) throws {
        try withPortRetry { try withTokenRetry { token in
            let path = cancel ? "/models/download/cancel" : download ? "/models/download" : "/models/active"
            let object: [String: Any] = ["modelId": id, "activate": activate, "endpoint": endpoint]
            let body = try JSONSerialization.data(withJSONObject: object)
            let req = try makeRequest(path: "/api/voice-polish" + path, method: download || cancel ? "POST" : "PUT", token: token,
                headers: ["content-type": "application/json"], body: body, timeout: healthTimeout)
            let (data, response) = try performSync(req, timeout: healthTimeout)
            guard response.statusCode == 202 else { throw httpError(response, data) }
        } }
    }

    /// Verify one route and optionally check the selected model's thinking control.
    func testLLMSync(route: LLMRoute, probeThinking: Bool = false) throws -> LLMTestResult {
        try withPortRetry {
            try withTokenRetry { token in
                var fields = ["baseURL": route.baseURL, "model": route.model, "apiKey": route.apiKey]
                fields["thinkingMode"] = route.thinkingMode?.rawValue
                fields["thinkingControl"] = route.thinkingControl?.rawValue
                fields["reasoningEffort"] = route.reasoningEffort
                let object: [String: Any] = ["llm": fields, "probeThinking": probeThinking]
                let body = try JSONSerialization.data(withJSONObject: object)
                let timeout: TimeInterval = probeThinking ? 55 : 20
                let req = try makeRequest(path: "/api/voice-polish/test-llm", method: "POST", token: token,
                                          headers: ["content-type": "application/json"], body: body, timeout: timeout)
                let (data, resp) = try performSync(req, timeout: timeout)
                guard resp.statusCode == 200 || resp.statusCode == 400 else { throw httpError(resp, data) }
                do { return try JSONDecoder().decode(LLMTestResult.self, from: data) }
                catch { throw ServiceError.decoding(String(describing: error)) }
            }
        }
    }

    /// The description of the user's work, written by the model from History's corrections and
    /// intentions (newest first). The items are only read by the service to write it.
    /// Which of the current app's models suits a finished prompt. The window title stays on this
    /// computer: the service only uses it to tell which tool a browser or terminal is showing.
    func recommendModelSync(task: String, appBundleId: String, windowTitle: String, llm: LLMRoute) throws -> ModelRecommendationReply {
        try withPortRetry {
            try withTokenRetry { token in
                var object: [String: Any] = ["task": task, "appHint": appBundleId, "windowTitle": windowTitle]
                if let data = try? JSONEncoder().encode(llm), let route = try? JSONSerialization.jsonObject(with: data) { object["llm"] = route }
                let body = try JSONSerialization.data(withJSONObject: object)
                let req = try makeRequest(path: "/api/voice-polish/prompts/recommend-model", method: "POST", token: token,
                                          headers: ["content-type": "application/json"], body: body, timeout: 75)
                let (data, resp) = try performSync(req, timeout: 75)
                guard resp.statusCode == 200 else { throw httpError(resp, data) }
                return try JSONDecoder().decode(ModelRecommendationReply.self, from: data)
            }
        }
    }

    func profileSync(items: [[String: Any]], llm: LLMRoute) throws -> String {
        try withPortRetry {
            try withTokenRetry { token in
                var object: [String: Any] = ["items": items]
                if let data = try? JSONEncoder().encode(llm), let route = try? JSONSerialization.jsonObject(with: data) { object["llm"] = route }
                let body = try JSONSerialization.data(withJSONObject: object)
                let req = try makeRequest(path: "/api/voice-polish/profile", method: "POST", token: token,
                                          headers: ["content-type": "application/json"], body: body, timeout: 90)
                let (data, resp) = try performSync(req, timeout: 90)
                guard resp.statusCode == 200 else { throw httpError(resp, data) }
                let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                return reply?["profile"] as? String ?? ""
            }
        }
    }

    func classifySpeaksSync(_ items: [SpeakDraft], llm: LLMRoute, language: String, includePreview: Bool) throws -> [SpeakCategory] {
        struct Request: Encodable {
            let items: [SpeakDraft]
            let llm: LLMRoute
            let language: String
            let classifyOnly = true
            let includePreview: Bool
        }
        struct Reply: Decodable { let items: [SpeakCategory] }
        return try withPortRetry {
            try withTokenRetry { token in
                let body = try JSONEncoder().encode(Request(items: items, llm: llm, language: language, includePreview: includePreview))
                let request = try makeRequest(path: "/api/voice-polish/speak/organize", method: "POST", token: token,
                                              headers: ["content-type": "application/json"], body: body, timeout: 28)
                let (data, response) = try performSync(request, timeout: 28)
                guard response.statusCode == 200 else { throw httpError(response, data) }
                return try JSONDecoder().decode(Reply.self, from: data).items
            }
        }
    }

    func listModelsSync(route: LLMRoute) throws -> [String] {
        try modelCatalogSync(route: route).map(\.id)
    }

    /// The provider's catalog, from its OpenAI-compatible `GET /models`. Called
    /// directly (not through the local service), because it needs nothing but the key.
    func modelCatalogSync(route: LLMRoute) throws -> [LLMCatalogModel] {
        let base = route.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard LLMPreset.isAllowedBaseURL(base),
              let url = URL(string: base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/models") else {
            throw ServiceError.transport("bad url")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        if !route.apiKey.isEmpty { req.setValue("Bearer " + route.apiKey, forHTTPHeaderField: "Authorization") }
        let (data, resp) = try sendSync(req, timeout: 10)
        guard resp.statusCode == 200 else { throw ServiceError.http(status: resp.statusCode, code: nil, message: "") }
        return LLMCatalogModel.decode(data, baseURL: base)
    }
}

/// A model reached with the user's own key over the OpenAI-compatible protocol.
struct SpeakDraft: Codable {
    let id: String
    let body: String
    let currentName: String?
}

struct SpeakWheelPreview: Codable {
    let icon: String?
    let summary: String?
}

struct SpeakCategory: Decodable {
    let id: String
    let category: String
    let preview: SpeakWheelPreview?
    let suggestedName: String?
}

struct LLMRoute: Codable, Equatable {
    var baseURL: String
    var model: String
    var apiKey: String
    var reasoningEffort: String? = nil
    var thinkingMode: LLMThinkingMode? = nil
    var thinkingControl: LLMThinkingControl? = nil
}

/// A short transcript uses only this route, or goes straight to insertion when it is nil.
struct ShortDictationCleanup: Equatable {
    let maxUnits: Int
    let route: LLMRoute?
    var fullAbove: Int? = nil
    var useSmallModel = false
    var semanticRouting = false

    var requestObject: [String: Any] {
        var policy: [String: Any] = ["maxUnits": maxUnits]
        if let fullAbove {
            policy["fullAbove"] = fullAbove
            policy["useSmallModel"] = useSmallModel
            if semanticRouting { policy["semanticRouting"] = true }
        }
        if let route {
            var fields = ["baseURL": route.baseURL, "model": route.model, "apiKey": route.apiKey]
            fields["thinkingMode"] = route.thinkingMode?.rawValue
            fields["thinkingControl"] = route.thinkingControl?.rawValue
            policy["route"] = fields
        }
        return policy
    }
}

/// Answer of `POST /test-llm`.
struct LLMTestResult: Codable, Equatable {
    var ok: Bool
    var ms: Double?
    var code: String?
    var error: String?
    var sample: String?
    var thinkingCapability: LLMThinkingCapability? = nil
}

enum BetaMessages {
    static func notice(_ code: String) -> String {
        switch code {
        case "empty-transcript": return L10n.text("没听清，请再说一次。之前的回答保留。")
        case "beta-input-limit": return L10n.text("太长了。说短一些，或现在生成。")
        case "beta-validation": return L10n.text("结果没通过检查，未插入。可继续补充或重新生成。")
        default: return L10n.text("这一轮没完成，之前的回答保留。请重说或生成。")
        }
    }
}


extension Data {
    /// Bytes from a hex string; nil when it is not one.
    init?(hexString: String) {
        guard hexString.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            guard let byte = UInt8(hexString[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}
