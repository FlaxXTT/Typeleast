import AppKit
import SwiftUI
import QuartzCore

// RecordingBar.swift - the on-screen recording indicator (the "pill").
//
// A small floating capsule near the bottom-centre of the screen the mouse is on.
// It appears for dictation and for a brief text-selection count.
//
// Focus rules (hard requirement - the pill must never steal focus):
//   * NSPanel with .nonactivatingPanel: showing or clicking it never activates the
//     app, so the frontmost app keeps its keyboard focus.
//   * .borderless + canBecomeKey == false + canBecomeMain == false: nothing, not even
//     a press on × or ✓, makes it key. A key pill would receive the Cmd+V meant for
//     the field the user is dictating into.
//   * the two buttons take the first click and fire on mouse-up inside, as any button.
//   * it is shown with orderFrontRegardless() so no activation dance happens.
//   * clicks anywhere else on the pill are swallowed and do nothing.
//
// The "pure helpers" section is deliberately free of AppKit so the state machine,
// the level history and the formatting can be unit-tested headlessly.

// MARK: - pure helpers (no AppKit; exercised by Tests/main.swift)

enum RecordingBarFormat {
    private static let selectionWords: NSRegularExpression = {
        let han = #"[\p{L}&&\p{Han}]"#
        let letter = #"[\p{L}&&[^\p{Han}]]\p{M}*"#
        let word = "(?:\(letter))+(?:['’‐‑-](?:\(letter))+)*"
        return try! NSRegularExpression(pattern: han + "|" + word)
    }()

    /// Each Han character and each alphabetic word contribute one to the total.
    static func selectionCount(_ text: String) -> String {
        let count = selectionWords.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
        return L10n.formattedNumber(NSNumber(value: count)) + " words"
    }

    /// Elapsed seconds as "m:ss"; negative / NaN / infinite input becomes "0:00".
    static func elapsed(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(min(seconds, 59999).rounded(.down))
        return String(total / 60) + ":" + String(format: "%02d", total % 60)
    }

    /// One-line preview of a transcript: every run of whitespace collapses to a single
    /// space, and anything past the character limit is cut and marked with an ellipsis.
    static func summary(_ text: String, limit: Int = 40) -> String {
        let flat = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard flat.count > limit else { return flat }
        return String(flat.prefix(limit)) + "…"
    }

    /// Maps any reading into a usable 0...1 level (NaN / infinite / negative -> 0).
    static func clampLevel(_ value: Float) -> Float {
        guard value.isFinite else { return 0 }
        return min(1, max(0, value))
    }

    /// Height of a silent bar: silence reads as a row of dots, not an empty box.
    static let silenceFloor: Float = 0.055
    /// Expansion applied to the loudness: >1 pushes quiet speech down and keeps loud
    /// speech tall, so the two are easy to tell apart at a glance.
    static let expansion: Float = 1.7

    /// Bar height 0...1 for a loudness level from Recorder.loudness(rms:) (already on
    /// a decibel scale: 0 = room noise, 1 = a raised voice).
    static func barHeight(for level: Float) -> Float {
        let value = clampLevel(level)
        // Keep the quiet baseline low and let a raised voice fill the waveform.
        let normalized = min(1, max(0, (value - 0.08) / 0.76))
        let shaped = Float(pow(Double(normalized), Double(expansion)))
        return min(1, max(silenceFloor, shaped))
    }
}

/// Rolling window of audio levels drawn as the scrolling waveform.
struct LevelHistory {
    static let defaultCapacity = 40

    let capacity: Int
    private(set) var samples: [Float] = []

    init(capacity: Int = LevelHistory.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    var count: Int { samples.count }
    var isEmpty: Bool { samples.isEmpty }
    var latest: Float { samples.last ?? 0 }

    /// Appends a level (clamped to 0...1), dropping the oldest sample past the capacity.
    mutating func append(_ level: Float) {
        samples.append(RecordingBarFormat.clampLevel(level))
        if samples.count > capacity {
            samples.removeFirst(samples.count - capacity)
        }
    }

    mutating func reset() {
        samples.removeAll(keepingCapacity: true)
    }

    /// Bar heights 0...1, oldest first, ready to draw.
    func heights() -> [Float] {
        samples.map { RecordingBarFormat.barHeight(for: $0) }
    }
}

/// Pure show/hide state machine behind the pill.
struct RecordingBarModel {
    enum Phase: Equatable {
        case hidden
        case recording
        case thinking
        case result
        case selectionCount
    }

    enum ThinkingActivity: Equatable {
        case cleanup
        case prompt
        case translation
        case transcription
    }

    struct RetryState: Equatable {
        let attempt: Int
        let total: Int
        let offline: Bool
    }

    static let dictationTitles = [
        "Musing", "Mulling", "Reflect", "Ponder", "Meditate",
        "Weaving", "Distill", "Crafting", "Tracing", "Sketch",
        "Shaping", "Listening", "Catching", "Gathering", "Sifting",
        "Brewing", "Composing", "Unfolding", "Focusing", "Tuning",
        "Drafting", "Molding", "Parsing", "Framing",
    ]
    static let cleanupSubtitles = [
        "Certify", "Polishing", "Refining", "Editing", "Tidying", "Organizing",
        "Structuring", "Revising", "Proofreading", "Reviewing", "Finalizing",
        "Clarifying", "Correcting", "Formatting", "Rephrasing", "Rewriting", "Shaping", "Smoothing",
        "Sculpting", "Distilling", "Aligning", "Arranging", "Tuning", "Composing",
    ]
    static let promptSubtitles = [
        "Prompt", "Instruction", "Context", "Directive", "Request", "Brief", "Cue",
        "Primer", "Invocation", "Spell", "Incantation",
    ]

    private(set) var phase: Phase = .hidden
    private(set) var isProcessingCapture = false
    private(set) var thinkingActivity: ThinkingActivity?
    private(set) var retryState: RetryState?
    private var lastDictationTitle: String?
    private var dictationTitleBag: [String] = []
    private var lastCleanupSubtitle: String?
    private var lastPromptSubtitle: String?
    private(set) var destination = ""
    private(set) var detail = ""
    /// The mode used by this recording, or the translation target.
    private(set) var badge = ""
    private(set) var resultText = ""
    private(set) var warning = false
    private(set) var requiresReview = false
    private(set) var isEffortHint = false
    private(set) var isStartingMicrophone = false
    private(set) var mode: RecordingBarMode = .handsFree
    private(set) var elapsed: Double = 0
    private(set) var level: Float = 0
    private(set) var history: LevelHistory

    init(historyCapacity: Int = LevelHistory.defaultCapacity) {
        history = LevelHistory(capacity: historyCapacity)
    }

    var isVisible: Bool { phase != .hidden }
    var showsRecordingControls: Bool { phase == .recording && mode == .handsFree }
    var showsCancelButton: Bool { showsRecordingControls || (phase == .thinking && !isStartingMicrophone) }
    var isDictationThinking: Bool { thinkingActivity == .transcription || thinkingActivity == .cleanup }
    var thinkingTitle: String {
        if let retryState { return retryState.offline ? "Offline" : "Retrying" }
        return isDictationThinking ? lastDictationTitle ?? "Thinking" : "Thinking"
    }
    var thinkingSubtitle: String? {
        if let retryState { return "\(retryState.attempt) / \(retryState.total)" }
        switch thinkingActivity {
        case .cleanup: return lastCleanupSubtitle
        case .prompt: return lastPromptSubtitle ?? "Prompt"
        case .translation: return "Translation"
        case .transcription, nil: return nil
        }
    }

    mutating func showRecording(destination: String, badge: String = "", mode: RecordingBarMode = .handsFree) {
        self.mode = mode
        self.destination = destination
        self.badge = badge
        detail = ""
        resultText = ""
        warning = false
        isStartingMicrophone = false
        elapsed = 0
        level = 0
        history.reset()
        phase = .recording
        isProcessingCapture = false
        thinkingActivity = nil
        retryState = nil
        requiresReview = false
        isEffortHint = false
    }

    /// Level ticks only mean something while listening; late ticks are ignored so a
    /// stale timer can never repaint the pill after it moved on.
    mutating func update(level: Float, elapsed: Double) {
        guard phase == .recording else { return }
        let value = RecordingBarFormat.clampLevel(level)
        self.level = value
        if elapsed.isFinite, elapsed >= 0 { self.elapsed = elapsed }
        history.append(value)
    }

    mutating func updateBadge(_ badge: String) {
        guard phase == .recording else { return }
        self.badge = badge
    }

    private mutating func nextDictationTitle() -> String {
        if dictationTitleBag.isEmpty {
            var fresh = Self.dictationTitles.shuffled()
            if fresh.count > 1, fresh.last == lastDictationTitle {
                fresh.swapAt(0, fresh.count - 1)
            }
            dictationTitleBag = fresh
        }
        return dictationTitleBag.removeLast()
    }

    mutating func showThinking(detail: String, startingMicrophone: Bool = false, activity: ThinkingActivity? = nil) {
        self.detail = detail
        isStartingMicrophone = startingMicrophone
        if activity == .transcription && (phase != .thinking || thinkingActivity != .transcription) {
            lastDictationTitle = nextDictationTitle()
            retryState = nil
        }
        if activity == .prompt && (phase != .thinking || thinkingActivity != .prompt) {
            if let previous = lastPromptSubtitle {
                lastPromptSubtitle = Self.promptSubtitles.filter { $0 != previous }.randomElement()
            } else {
                lastPromptSubtitle = "Prompt"
            }
        }
        if startingMicrophone || phase != .thinking || activity != nil { thinkingActivity = activity }
        phase = .thinking
        if startingMicrophone { isProcessingCapture = false }
    }

    mutating func processing(activity: ThinkingActivity = .transcription) {
        showThinking(detail: "", activity: activity)
        isProcessingCapture = true
    }

    mutating func showRetry(attempt: Int, total: Int, offline: Bool) {
        guard phase == .thinking, isProcessingCapture else { return }
        detail = ""
        retryState = RetryState(attempt: attempt, total: total, offline: offline)
    }

    mutating func clearRetry() {
        retryState = nil
    }

    mutating func beginCertification() -> Bool {
        guard phase == .thinking, thinkingActivity == .transcription, !isStartingMicrophone else { return false }
        lastCleanupSubtitle = Self.cleanupSubtitles.filter { $0 != lastCleanupSubtitle }.randomElement()
        detail = ""
        retryState = nil
        thinkingActivity = .cleanup
        return true
    }

    mutating func showResult(_ text: String, warning: Bool, requiresReview: Bool = false) {
        isProcessingCapture = false
        thinkingActivity = nil
        retryState = nil
        isStartingMicrophone = false
        resultText = RecordingBarFormat.summary(text)
        self.warning = warning
        self.requiresReview = requiresReview
        isEffortHint = false
        phase = .result
    }

    mutating func showEffortHint(_ label: String) {
        isProcessingCapture = false
        thinkingActivity = nil
        retryState = nil
        isStartingMicrophone = false
        resultText = RecordingBarFormat.summary(label, limit: 28)
        warning = false
        requiresReview = false
        isEffortHint = true
        phase = .result
    }

    mutating func showSelectionCount(_ label: String) {
        hide()
        phase = .selectionCount
        resultText = label
    }

    mutating func hide() {
        phase = .hidden
        isProcessingCapture = false
        thinkingActivity = nil
        retryState = nil
        destination = ""
        detail = ""
        badge = ""
        resultText = ""
        warning = false
        requiresReview = false
        isEffortHint = false
        isStartingMicrophone = false
        elapsed = 0
        level = 0
        history.reset()
    }
}

// MARK: - AppKit

/// Borderless overlay panel that never becomes key and never activates the app, so the
/// field the user is dictating into keeps the keyboard, and the paste, throughout.
final class PillPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The pill's × and ✓ buttons. They take the first click without activating the app or
/// taking key status.
final class CancelButton: NSButton {
    var onHover: ((Bool) -> Void)?
    private var hoverTracking: NSTrackingArea?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(tracking)
        hoverTracking = tracking
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

/// The desktop voice controls keep the same dark surface in either app appearance.
enum VoiceBarPalette {
    static let ink = NSColor.white
    static let surfaceTop = NSColor.black
    static let surfaceBottom = NSColor.black
    static let edge = NSColor.white.withAlphaComponent(0.32)
    static let card = NSColor(srgbRed: 29.0 / 255, green: 26.0 / 255, blue: 26.0 / 255, alpha: 1)
    static let finishInk = NSColor.black
    static let warning = NSColor(srgbRed: 240.0 / 255, green: 160.0 / 255, blue: 75.0 / 255, alpha: 1)
    static let appearance = NSAppearance(named: .darkAqua)!
}

/// Draws the capsule in its three looks (a dark capsule, a live
/// waveform, × to cancel and a stop button to finish). Only the two buttons are subviews.
final class PillView: NSView {
    var onCancel: (() -> Void)?
    var onStop: (() -> Void)?
    var reduceMotion = false
    var handoffPause: TimeInterval = 0.08
    var countdownInsideCapsule = true
    /// The recording cap; the countdown appears in the last `countdownSeconds`.
    var limitSeconds: Double = 120
    static let countdownSeconds: Double = 15

    private var customCapsuleRect: NSRect?
    private var activeBounds: NSRect { customCapsuleRect ?? bounds }

    var capsuleFrameInSuperview: NSRect {
        if let custom = customCapsuleRect {
            return NSRect(x: frame.minX + custom.minX * Self.displayScale,
                          y: frame.minY + custom.minY * Self.displayScale,
                          width: custom.width * Self.displayScale,
                          height: custom.height * Self.displayScale)
        }
        return frame
    }

    func setCapsuleFrameInSuperview(_ rect: NSRect) {
        let local = NSRect(x: (rect.minX - frame.minX) / Self.displayScale,
                           y: (rect.minY - frame.minY) / Self.displayScale,
                           width: rect.width / Self.displayScale,
                           height: rect.height / Self.displayScale)
        guard customCapsuleRect != local else { return }
        customCapsuleRect = local
        if !cancelButton.isHidden { cancelButton.frame = cancelRect }
        if !stopButton.isHidden { stopButton.frame = stopRect }
        needsDisplay = true
    }

    private var liveElapsed: Double = 0

    func updateElapsed(_ elapsed: Double) {
        guard model.phase == .recording, elapsed.isFinite, elapsed >= 0 else { return }
        if abs(liveElapsed - elapsed) >= 0.01 {
            liveElapsed = elapsed
        }
    }

    var model = RecordingBarModel() {
        didSet {
            liveElapsed = model.elapsed
            if model.phase != oldValue.phase || model.mode != oldValue.mode || model.isStartingMicrophone != oldValue.isStartingMicrophone {
                phaseChanged(from: oldValue)
            }
            if model.retryState != oldValue.retryState {
                if model.retryState != nil {
                    retryCycleBeganAt = phaseElapsed
                    reconnectedAt = nil
                } else if oldValue.retryState != nil {
                    retryCycleBeganAt = nil
                    reconnectedAt = phaseElapsed
                }
            }
            if model.thinkingActivity != oldValue.thinkingActivity {
                if model.thinkingActivity == .cleanup {
                    // Sequence retry-reconnect snap (0.42s) before lifting into cleanup wave so animations never hard-cut.
                    let snapEnd = (!reduceMotion && reconnectedAt != nil) ? (reconnectedAt! + Self.reconnectSnapDuration) : phaseElapsed
                    certificationBeganAt = max(phaseElapsed, snapEnd)
                } else {
                    certificationBeganAt = nil
                }
                pasteFinaleBeganAt = nil
                onPasteFinaleFinished = nil
            }
            // The animation clock paints recording frames. Audio samples must
            // not schedule another independent series of redraws between them.
            if model.phase != .recording || reduceMotion { needsDisplay = true }
        }
    }

    private let cancelButton = CancelButton()
    private let stopButton = CancelButton()
    private var waveform = VoiceWaveform()
    private struct RecordingHandoff {
        let model: RecordingBarModel
        let waveform: VoiceWaveform
        let width: CGFloat
    }
    private var recordingHandoff: RecordingHandoff?
    private static let handoffFade = VoiceBarGeometry.shapeDuration
    private var spinnerPhase: CGFloat = 0
    private var phaseElapsed: Double = 0
    private var certificationBeganAt: TimeInterval?
    private var retryCycleBeganAt: TimeInterval?
    private var reconnectedAt: TimeInterval?
    private var pasteFinaleBeganAt: TimeInterval?
    private var onPasteFinaleFinished: (() -> Void)?
    private static let pasteFinaleDuration: TimeInterval = 0.62
    static let reconnectSnapDuration: TimeInterval = 0.42
    private var lastAdvancedAt = ProcessInfo.processInfo.systemUptime
    private static let ink = VoiceBarPalette.ink
    private var cancelHover = false
    private var stopHover = false
    private var cancelHoverAmount: CGFloat = 0
    private var stopHoverAmount: CGFloat = 0

    static let height: CGFloat = 38
    static let thinkingWidth: CGFloat = 150
    /// Scale the existing geometry together, including the waveform and hit areas.
    static let displayScale: CGFloat = 1
    /// Diameter of the cancel (left) and finish (right) buttons.
    static let buttonSize: CGFloat = 24

    var holdsRecordingWidth: Bool {
        recordingHandoff != nil && !reduceMotion && phaseElapsed < handoffPause
    }

    var presentationWidth: CGFloat {
        if holdsRecordingWidth, let recordingHandoff { return recordingHandoff.width }
        if !countdownInsideCapsule, model.phase == .recording { return model.mode.width }
        return Self.width(for: model, limit: limitSeconds)
    }
    var presentationHeight: CGFloat { model.isStartingMicrophone ? VoiceBarGeometry.starting.height : Self.height }
    static func badgeWidth(_ text: String) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let font = InterfaceTypography.localizedAppKit(10, weight: .bold)
        return max(34, ceil((text as NSString).size(withAttributes: [.font: font]).width) + 12)
    }
    /// Font of the result line.
    static let resultFont = InterfaceTypography.localizedAppKit(14, weight: .medium)
    /// Serif font for the ending effort recommendation label (compact, matches cleanupSubtitleFont).
    static let effortFont = NSFont(name: "BigCaslon-Medium", size: 12)
        ?? NSFont(name: "Georgia", size: 11.5)
        ?? NSFont(name: "Times New Roman", size: 11.5)
        ?? resultFont
    private static let dictationTitleSize: CGFloat = 21
    private static let recognitionTitleScale = 18 / dictationTitleSize
    private static let stackedDictationTitleScale = 15 / dictationTitleSize
    private static let dictationThinkingFont = NSFont(name: "AvenirNext-Medium", size: dictationTitleSize)
        ?? NSFont.systemFont(ofSize: dictationTitleSize, weight: .semibold)
    private static let thinkingFont = NSFont(name: "Futura-Medium", size: 15)
        ?? NSFont.systemFont(ofSize: 15, weight: .semibold)
    private static let thinkingSubtitleFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let cleanupSubtitleFont = NSFont(name: "BigCaslon-Medium", size: 13)
        ?? NSFont(name: "Georgia", size: 12)
        ?? NSFont(name: "Times New Roman", size: 12)
        ?? thinkingSubtitleFont
    private static let cleanupSubtitleInset: CGFloat = 6
    private static let processingFont = InterfaceTypography.localizedAppKit(13, weight: .medium)
    private static let thinkingWaveCount = 8
    private static let thinkingWaveSpacing: CGFloat = 6
    private static let thinkingWaveRadius: CGFloat = 1.75
    private static let dictationDotRadius: CGFloat = 1.9
    private static let thinkingWaveGap: CGFloat = 8
    private static let thinkingWaveWidth = CGFloat(thinkingWaveCount - 1) * thinkingWaveSpacing + 2 * thinkingWaveRadius
    private static let recognitionDotCount = 11
    private static let cleanupWaveDotCount = 20
    private static let dictationThinkingTextWidth: CGFloat = {
        let subtitleAttributes: [NSAttributedString.Key: Any] = [.font: cleanupSubtitleFont]
        let subtitle = RecordingBarModel.cleanupSubtitles
            .map { ($0 as NSString).size(withAttributes: subtitleAttributes).width }
            .max() ?? 0
        // Keep the established title column and wave position across both stages.
        return max(80, ceil(subtitle + cleanupSubtitleInset) + 1)
    }()
    private static let dictationTitleWidths: [String: CGFloat] = {
        var widths: [String: CGFloat] = [:]
        for title in RecordingBarModel.dictationTitles + ["Thinking", "Retrying", "Offline"] {
            widths[title] = (title as NSString).size(withAttributes: [.font: dictationThinkingFont]).width
        }
        return widths
    }()
    private static let truncatingParagraphStyle: NSParagraphStyle = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        return paragraph
    }()
    private static let promptThinkingTextWidth: CGFloat = {
        let title = ("Thinking" as NSString).size(withAttributes: [.font: thinkingFont]).width
        let attributes: [NSAttributedString.Key: Any] = [.font: thinkingSubtitleFont]
        let widest = RecordingBarModel.promptSubtitles.map { ($0 as NSString).size(withAttributes: attributes).width }.max() ?? 0
        return ceil(max(title, widest)) + 1
    }()

    var certificationMotion: (lift: CGFloat, titleScale: CGFloat, reveal: CGFloat) {
        guard model.thinkingActivity == .cleanup else {
            return (0, model.thinkingActivity == .transcription ? Self.recognitionTitleScale : 1, 0)
        }
        let settled: (CGFloat, CGFloat, CGFloat) = (8, Self.stackedDictationTitleScale, 1)
        guard !reduceMotion, let certificationBeganAt else { return settled }
        let elapsed = phaseElapsed - certificationBeganAt
        guard elapsed > 0 else { return (0, Self.recognitionTitleScale, 0) }
        guard elapsed < 0.395 else { return settled }

        func ease(_ fraction: TimeInterval) -> CGFloat {
            let t = min(1, max(0, fraction))
            return CGFloat(t * t * (3 - 2 * t))
        }
        let rise = ease(elapsed / 0.27)
        let settle = ease((elapsed - 0.27) / 0.125)
        let titleScale = Self.recognitionTitleScale + (Self.stackedDictationTitleScale - Self.recognitionTitleScale) * rise
        return (9.3 * rise - 1.3 * settle, titleScale, ease((elapsed - 0.17) / 0.215))
    }

    private static func thinkingTextWidth(for model: RecordingBarModel) -> CGFloat {
        if model.isDictationThinking { return dictationThinkingTextWidth }
        if model.thinkingActivity == .prompt { return promptThinkingTextWidth }
        let titleWidth = ceil(("Thinking" as NSString).size(withAttributes: [.font: thinkingFont]).width) + 1
        guard let subtitle = model.thinkingSubtitle else { return titleWidth }
        let subtitleWidth = ceil((subtitle as NSString).size(withAttributes: [.font: thinkingSubtitleFont]).width) + 1
        return max(titleWidth, subtitleWidth)
    }

    /// Capsule width for the current look; the host sizes the panel to it.
    static func width(for model: RecordingBarModel, limit: Double) -> CGFloat {
        switch model.phase {
        case .hidden: return 100
        case .recording:
            return model.mode.width + (limit - model.elapsed <= countdownSeconds ? 40 : 0)
        case .thinking:
            if model.isStartingMicrophone { return VoiceBarGeometry.starting.width }
            let cancelSpace: CGFloat = model.showsCancelButton ? 24 : 0
            if model.isProcessingCapture || model.detail.isEmpty {
                let textWidth = thinkingTextWidth(for: model)
                let leftInset: CGFloat = model.showsCancelButton ? 34 : 13
                return max(thinkingWidth + cancelSpace, leftInset + textWidth + thinkingWaveGap + thinkingWaveWidth + 13)
            }
            return 94 + cancelSpace + min(220, ceil((model.detail as NSString).size(withAttributes: [.font: processingFont]).width))
        case .selectionCount:
            return ceil((model.resultText as NSString).size(withAttributes: [.font: resultFont]).width) + 36
        case .result:
            if model.requiresReview { return 106 }
            if model.warning {
                let text = (model.resultText.isEmpty ? L10n.text("错误") : model.resultText) as NSString
                let width = text.size(withAttributes: [.font: resultFont]).width
                return min(340, max(70, ceil(width) + 46))
            }
            if model.isEffortHint {
                let text = model.resultText as NSString
                let width = text.size(withAttributes: [.font: effortFont]).width
                return min(180, max(68, ceil(width) + 30))
            }
            let text = (model.resultText.isEmpty ? L10n.text("（无内容）") : model.resultText) as NSString
            let width = text.size(withAttributes: [.font: resultFont]).width
            return min(320, max(100, ceil(width) + 50))
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        appearance = VoiceBarPalette.appearance
        setBoundsSize(NSSize(width: frameRect.width / Self.displayScale, height: frameRect.height / Self.displayScale))
        wantsLayer = true
        layer?.contentsFormat = .RGBA8Uint
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        configure(cancelButton, glyph: "", tip: L10n.text("取消听写（Esc）"), action: #selector(cancelPressed))
        configure(stopButton, glyph: "", tip: L10n.text("结束并整理"), action: #selector(stopPressed))
        cancelButton.onHover = { [weak self] hovering in
            self?.cancelHover = hovering
            self?.needsDisplay = true
        }
        stopButton.onHover = { [weak self] hovering in
            self?.stopHover = hovering
            self?.needsDisplay = true
        }
        addSubview(cancelButton)
        addSubview(stopButton)
    }

    private func configure(_ button: CancelButton, glyph: String, tip: String, action: Selector) {
        button.isBordered = false
        button.setButtonType(.momentaryChange)
        button.attributedTitle = NSAttributedString(string: glyph, attributes: [
            .font: InterfaceTypography.localizedAppKit(10, weight: .bold),
            .foregroundColor: PillView.ink.withAlphaComponent(0.78),
        ])
        button.target = self
        button.action = action
        button.toolTip = tip
        button.setAccessibilityLabel(tip)
        button.isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("RecordingBar is created in code only")
    }

    override var acceptsFirstResponder: Bool { false }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if Self.displayScale != 1 {
            setBoundsSize(NSSize(width: newSize.width / Self.displayScale, height: newSize.height / Self.displayScale))
        }
        needsLayout = true
    }

    private var drawingScale: CGFloat {
        max(0.5, (window?.backingScaleFactor ?? layer?.contentsScale ?? 2) * Self.displayScale)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBackingScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateBackingScale()
    }

    private func updateBackingScale() {
        layer?.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        layer?.contentsFormat = .RGBA8Uint
        needsDisplay = true
    }

    /// Body clicks are deliberately ignored: they must not move, focus or close anything.
    override func mouseDown(with event: NSEvent) {}

    private var cancelRect: NSRect {
        let size = PillView.buttonSize
        let box = activeBounds
        return NSRect(x: box.minX + 4, y: box.midY - size / 2, width: size, height: size)
    }
    private var stopRect: NSRect {
        let size = PillView.buttonSize
        let box = activeBounds
        return NSRect(x: box.maxX - size - 4, y: box.midY - size / 2, width: size, height: size)
    }

    override func layout() {
        super.layout()
        cancelButton.frame = cancelRect
        stopButton.frame = stopRect
    }

    @objc private func cancelPressed() { onCancel?() }

    @objc private func stopPressed() { onStop?() }

    private func phaseChanged(from previous: RecordingBarModel) {
        if previous.phase == .recording, model.phase == .thinking,
           !model.isStartingMicrophone, !reduceMotion {
            recordingHandoff = RecordingHandoff(model: previous, waveform: waveform, width: activeBounds.width)
        } else {
            recordingHandoff = nil
        }
        spinnerPhase = 0
        phaseElapsed = 0
        retryCycleBeganAt = nil
        reconnectedAt = nil
        lastAdvancedAt = ProcessInfo.processInfo.systemUptime
        cancelHover = false
        stopHover = false
        cancelHoverAmount = 0
        stopHoverAmount = 0
        if model.phase != previous.phase {
            if model.phase == .recording && !reduceMotion {
                let phaseRange = 0..<(2 * Double.pi)
                waveform.reset(texturePhases: SIMD3(.random(in: phaseRange), .random(in: phaseRange), .random(in: phaseRange)))
            } else {
                waveform.reset()
            }
        }
        cancelButton.isHidden = !model.showsCancelButton
        stopButton.isHidden = !model.showsRecordingControls
        needsLayout = true
    }

    /// Audio samples start pulses. The animation clock renders them independently.
    func receiveLevel(_ level: Float, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard model.phase == .recording else { return }
        waveform.receive(level, at: now, reduceMotion: reduceMotion,
                         drawDoublePeak: { Int.random(in: 0..<5) == 0 },
                         drawEdgeAccent: {
                             switch Int.random(in: 0..<40) {
                             case 0..<13: return .left
                             case 13..<26: return .right
                             default: return nil
                             }
                         })
        if reduceMotion { needsDisplay = true }
    }

    func advance(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let delta = max(0, min(0.1, now - lastAdvancedAt))
        lastAdvancedAt = now
        phaseElapsed += delta
        if reduceMotion || phaseElapsed >= handoffPause + Self.handoffFade {
            recordingHandoff = nil
        }
        let cancelTarget: CGFloat = cancelHover ? 1 : 0
        let stopTarget: CGFloat = stopHover ? 1 : 0
        if reduceMotion {
            cancelHoverAmount = cancelTarget
            stopHoverAmount = stopTarget
        } else {
            let blend = CGFloat(1 - pow(0.85, delta * 60))
            cancelHoverAmount += (cancelTarget - cancelHoverAmount) * blend
            stopHoverAmount += (stopTarget - stopHoverAmount) * blend
        }
        if !reduceMotion {
            spinnerPhase = (spinnerPhase + CGFloat(delta * 3.6)).truncatingRemainder(dividingBy: 2 * .pi)
        }
        let waveChanged = model.phase == .recording && !reduceMotion && waveform.advance(at: now)
        let hoverChanged = abs(cancelTarget - cancelHoverAmount) > 0.001 || abs(stopTarget - stopHoverAmount) > 0.001
        if waveChanged || hoverChanged || model.phase == .thinking { needsDisplay = true }
        if let start = pasteFinaleBeganAt, phaseElapsed - start >= Self.pasteFinaleDuration,
           let finish = onPasteFinaleFinished {
            onPasteFinaleFinished = nil
            finish()
        }
    }

    func beginPasteFinale(completion: @escaping () -> Void) {
        // Let the 11-to-20 handoff finish even when cleanup returns immediately.
        pasteFinaleBeganAt = max(phaseElapsed, (certificationBeganAt ?? phaseElapsed) + 0.395)
        onPasteFinaleFinished = completion
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = activeBounds
        let radius = min(VoiceBarGeometry.radius, min(box.width, box.height) / 2)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(bounds)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        let capsule = CGPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius,
                             cornerHeight: radius, transform: nil)
        NSColor.black.withAlphaComponent(model.isStartingMicrophone ? 0.5 : 1).setFill()
        VoiceBarPalette.edge.setStroke()
        context.setLineWidth(1)
        context.addPath(capsule)
        context.drawPath(using: .fillStroke)
        context.saveGState()
        context.addPath(capsule)
        context.clip()
        defer { context.restoreGState() }

        switch model.phase {
        case .hidden:
            return
        case .recording:
            drawRecording(model, waveform: waveform, width: box.width, in: box, elapsed: liveElapsed)
        case .thinking:
            if model.isStartingMicrophone {
                drawStarting(in: box)
            } else if let recordingHandoff {
                drawHandoff(recordingHandoff, in: box)
            } else {
                drawThinking(in: box)
            }
        case .result:
            drawResult(in: box)
        case .selectionCount:
            drawText(model.resultText, x: box.minX + 18, centerY: box.midY, width: box.width - 34,
                     font: Self.resultFont, color: Self.ink)
        }
    }

    // MARK: state looks

    private func fillBadge(in rect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let shape = RoundedRectangle(cornerRadius: VoiceBarGeometry.radius, style: .circular)
        context.addPath(shape.path(in: rect).cgPath)
        context.fillPath()
    }

    private func drawHandoff(_ handoff: RecordingHandoff, in box: NSRect) {
        let progress = min(1, max(0, (phaseElapsed - handoffPause) / Self.handoffFade))
        let blend = CGFloat(progress * progress * (3 - 2 * progress))
        let outgoingAlpha = 1 - blend
        if outgoingAlpha > 0.005 {
            drawRecording(handoff.model, waveform: handoff.waveform, width: handoff.width, in: box,
                          showsCancel: false, collapse: blend, alpha: outgoingAlpha)
        }
        if blend > 0.005 {
            drawThinking(in: box, alpha: blend, showsCancel: false)
        }
        if model.showsCancelButton {
            drawCancel(alpha: handoff.model.showsRecordingControls ? 1 : blend)
        }
    }

    private func drawRecording(_ recording: RecordingBarModel, waveform: VoiceWaveform, width: CGFloat, in box: NSRect,
                               showsCancel: Bool = true, collapse: CGFloat = 0, alpha: CGFloat = 1,
                               elapsed overrideElapsed: Double? = nil) {
        let content = NSRect(x: box.midX - width / 2, y: box.minY, width: width, height: box.height)
        let handsFree = recording.mode == .handsFree
        let stop = NSRect(x: content.maxX - Self.buttonSize - 4, y: content.midY - Self.buttonSize / 2,
                          width: Self.buttonSize, height: Self.buttonSize)
        if handsFree {
            if showsCancel { drawCancel(alpha: alpha) }
            if let context = NSGraphicsContext.current?.cgContext {
                context.setFillColor(NSColor(calibratedWhite: 1 - stopHoverAmount * 0.10, alpha: alpha).cgColor)
                context.fillEllipse(in: stop)
                let c = CGPoint(x: stop.midX, y: stop.midY)
                context.setStrokeColor(VoiceBarPalette.finishInk.withAlphaComponent(alpha).cgColor)
                context.setLineWidth(2.2)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.beginPath()
                context.move(to: CGPoint(x: c.x - 5.5, y: c.y + 0.2))
                context.addLine(to: CGPoint(x: c.x - 1.8, y: c.y - 3.8))
                context.addLine(to: CGPoint(x: c.x + 5.8, y: c.y + 4.4))
                context.strokePath()
            }
        }
        let remaining = limitSeconds - (overrideElapsed ?? recording.elapsed)
        let countingDown = countdownInsideCapsule && remaining <= Self.countdownSeconds
        let waveX = content.minX + (recording.mode.width - VoiceBarGeometry.waveform.width) / 2
        drawWaveform(NSRect(x: waveX, y: content.midY - VoiceBarGeometry.waveform.height / 2,
                            width: VoiceBarGeometry.waveform.width, height: VoiceBarGeometry.waveform.height),
                     waveform: waveform, collapse: collapse, alpha: alpha)
        if countingDown {
            let x = handsFree ? stop.minX - 34 : content.maxX - 36
            drawText(RecordingBarFormat.elapsed(max(0, remaining)), x: x, centerY: content.midY, width: 32,
                     font: InterfaceTypography.localizedAppKit(11, weight: .semibold),
                     color: VoiceBarPalette.warning.withAlphaComponent(alpha))
        }
    }

    private func drawThinking(in box: NSRect, alpha: CGFloat = 1, showsCancel: Bool = true) {
        if showsCancel && model.showsCancelButton {
            drawCancel(alpha: alpha)
        }
        if model.isProcessingCapture || model.detail.isEmpty {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            let cleanup = model.thinkingActivity == .cleanup
            let isRetrying = model.retryState != nil
            let motion = certificationMotion
            let textWidth = Self.thinkingTextWidth(for: model)
            let contentMidX = model.showsCancelButton ? (box.minX + 28 + box.maxX) / 2 : box.midX
            let x = contentMidX - (textWidth + Self.thinkingWaveGap + Self.thinkingWaveWidth) / 2
            let subtitle = model.thinkingSubtitle
            let titleLift = isRetrying ? 7 : (model.isDictationThinking ? motion.lift : (subtitle == nil ? 0 : 7))
            let titleFont = model.isDictationThinking ? Self.dictationThinkingFont : Self.thinkingFont
            let titleScale = isRetrying ? Self.stackedDictationTitleScale : motion.titleScale
            context.saveGState()
            context.translateBy(x: x, y: box.midY + titleLift)
            context.scaleBy(x: titleScale, y: titleScale)
            let titleWidth = model.isDictationThinking ? textWidth / titleScale : textWidth
            drawText(model.thinkingTitle, x: 0, centerY: 0, width: titleWidth, font: titleFont,
                     color: Self.ink.withAlphaComponent(alpha))
            context.restoreGState()

            let reveal = isRetrying ? 1 : (cleanup ? motion.reveal : 1)
            if let subtitle, reveal > 0 {
                let subtitleY = box.midY - 8.5 - (1 - reveal) * 3
                let inset = cleanup ? Self.cleanupSubtitleInset : 0
                drawText(subtitle, x: x + inset, centerY: subtitleY, width: textWidth - inset,
                         font: cleanup ? Self.cleanupSubtitleFont : Self.thinkingSubtitleFont,
                         color: Self.ink.withAlphaComponent((isRetrying ? 0.62 : 0.78) * reveal * alpha))
            }
            let waveStart = x + textWidth + Self.thinkingWaveGap + Self.thinkingWaveRadius
            let reconnectAge = reconnectedAt.map { phaseElapsed - $0 }
            let inReconnectSnap = !reduceMotion && reconnectAge != nil && (reconnectAge ?? 1) < Self.reconnectSnapDuration
            if isRetrying || inReconnectSnap {
                drawRetryBridgeDots(start: waveStart, centerY: box.midY,
                                    reconnectingAge: isRetrying ? nil : reconnectAge,
                                    offline: model.retryState?.offline ?? false,
                                    alpha: alpha)
            } else if model.isDictationThinking {
                drawDictationDots(start: waveStart, centerY: box.midY, cleanup: cleanup, alpha: alpha)
            } else {
                drawThinkingDots(count: Self.thinkingWaveCount, start: waveStart, centerY: box.midY,
                                 spacing: Self.thinkingWaveSpacing, radius: Self.thinkingWaveRadius, alpha: alpha)
            }
            return
        }
        let lead: CGFloat = model.showsCancelButton ? 24 : 0
        drawThinkingDots(count: 3, start: box.minX + 29 + lead, centerY: box.midY, spacing: 10, radius: 2.4, alpha: alpha)
        let x: CGFloat = box.minX + 65 + lead
        drawProcessingText(model.detail, x: x, width: max(0, box.maxX - x - 29), in: box, alpha: alpha)
    }

    /// Pure-white sculpted Broken Bridge animation during ASR retries, transitioning
    /// via magnetic spring snap + concentric white ripple into the unified dictation wave.
    private func drawRetryBridgeDots(start: CGFloat, centerY: CGFloat, reconnectingAge: Double?,
                                     offline: Bool, alpha overallAlpha: CGFloat) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let count = 10
        let totalSpan = Self.thinkingWaveWidth - 2 * Self.thinkingWaveRadius
        let spacing = totalSpan / CGFloat(count - 1)
        let centerX = start + totalSpan / 2

        let cycleT = (phaseElapsed - (retryCycleBeganAt ?? 0)).truncatingRemainder(dividingBy: 1.35)
        let isSnapping = reconnectingAge != nil
        let snapT = reconnectingAge ?? 0

        let leftCharge: CGFloat = (!isSnapping && !reduceMotion)
            ? CGFloat(exp(-pow(cycleT - 0.18, 2) / 0.010))
            : 0
        let recoil: CGFloat = (!isSnapping && !reduceMotion && !offline)
            ? CGFloat(exp(-pow(cycleT - 0.94, 2) / 0.016) * 0.9)
            : 0

        let halfGap: CGFloat
        if reduceMotion {
            halfGap = isSnapping ? 0 : 5.5
        } else if isSnapping {
            let spring = exp(-snapT * 9.0) * cos(snapT * 17.5)
            halfGap = max(-0.8, CGFloat(6.5 * spring))
        } else {
            let breathe = CGFloat(sin(phaseElapsed * 2.4) * 0.6)
            halfGap = 6.5 + breathe + recoil
        }

        // Crisp concentric white ripple on magnetic reconnect snap
        if isSnapping && !reduceMotion && snapT >= 0 && snapT < Self.reconnectSnapDuration {
            let u = CGFloat(snapT / Self.reconnectSnapDuration)
            let easeU = 1 - pow(1 - u, 3)
            let ringR = 2.0 + easeU * 13.0
            let ringA = pow(1 - u, 2.2) * 0.58 * overallAlpha
            context.saveGState()
            context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: ringA)
            context.setLineWidth(1.0 * (1 - u * 0.6))
            context.strokeEllipse(in: CGRect(x: centerX - ringR, y: centerY - ringR, width: ringR * 2, height: ringR * 2))
            context.restoreGState()
        }

        let rightLit: CGFloat = isSnapping ? CGFloat(min(1, max(0, snapT / 0.28))) : 0
        let baseR = Self.dictationDotRadius

        func fillWhiteDot(x: CGFloat, y: CGFloat, r: CGFloat, a: CGFloat, glow: CGFloat = 0) {
            let clamped = max(0, min(1, a)) * overallAlpha
            guard clamped > 0.01, r > 0.15 else { return }
            if glow > 0.02 {
                let gr = r * (2.2 + glow * 1.1)
                context.setFillColor(red: 1, green: 1, blue: 1, alpha: clamped * glow * 0.24)
                context.fillEllipse(in: CGRect(x: x - gr, y: y - gr, width: gr * 2, height: gr * 2))
            }
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: clamped)
            context.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }

        for i in 0..<count {
            let isRight = i >= 5
            let relX = (CGFloat(i) - CGFloat(count - 1) / 2.0) * spacing
            let shift: CGFloat = isRight ? halfGap : -halfGap
            let x = centerX + relX + shift

            let travel = reduceMotion ? 0 : sin(phaseElapsed * 3.9 - Double(i) * 0.69) * 1.8
            let yWave = isRight ? travel * Double(rightLit) : travel * (offline ? 0.25 : 0.60)
            let y = centerY + CGFloat(-yWave)

            let distFromSeam = abs(Double(i) - 4.5)
            let shockT = snapT - distFromSeam * 0.038
            let shock: CGFloat = (isSnapping && !reduceMotion && shockT > 0)
                ? CGFloat(exp(-pow(shockT - 0.06, 2) / 0.012))
                : 0
            let tipCharge: CGFloat = (i == 4 && !isSnapping) ? leftCharge : 0
            let boost = max(shock, tipCharge)
            let r = baseR * (1 + boost * 0.32)
            let dotAlpha: CGFloat = (isRight ? (0.24 + 0.70 * rightLit) : (offline ? 0.55 : 0.88)) + boost * 0.25
            fillWhiteDot(x: x, y: y, r: r, a: dotAlpha, glow: boost * 0.85)
        }

        // Pure-white signal spark with 6-dot comet trail leaping across the gap while retrying
        if !isSnapping && !reduceMotion && !offline {
            let leftTipX = centerX - 0.5 * spacing - halfGap
            let rightTipX = centerX + 0.5 * spacing + halfGap
            if cycleT >= 0.20 && cycleT <= 1.15 {
                let u = (cycleT - 0.20) / 0.85
                for trail in 0..<6 {
                    let tu = u - Double(trail) * 0.042
                    if tu < 0 || tu > 1.05 { continue }
                    let r0 = min(tu, 0.76) / 0.76
                    let reach = 1 - pow(1 - r0, 3)
                    let sx = leftTipX + (rightTipX - leftTipX) * CGFloat(reach * 0.82)
                    let drop = tu > 0.76 ? pow((tu - 0.76) / 0.24, 1.8) * 2.5 : 0
                    let arcY = sin(reach * Double.pi) * 6.8 - drop
                    let fizzle = tu > 0.76 ? max(0, 1 - (tu - 0.76) / 0.24) : 1.0
                    let trailAlpha = CGFloat(pow(0.66, Double(trail)) * fizzle)
                    let sr = baseR * CGFloat((1.15 - Double(trail) * 0.13) * (0.65 + 0.35 * fizzle))
                    fillWhiteDot(x: sx, y: centerY + CGFloat(arcY), r: sr, a: trailAlpha, glow: trail == 0 ? CGFloat(0.9 * fizzle) : 0.2)
                }
                if cycleT >= 0.84 && cycleT <= 1.16 {
                    let mu = (cycleT - 0.84) / 0.32
                    let mx = leftTipX + (rightTipX - leftTipX) * 0.82
                    let ma = CGFloat(pow(1 - mu, 2))
                    fillWhiteDot(x: mx + CGFloat(mu * 3.5), y: centerY + CGFloat(2.0 + mu * 3.0), r: baseR * 0.52, a: ma * 0.75, glow: 0.35)
                    fillWhiteDot(x: mx - CGFloat(mu * 2.5), y: centerY - CGFloat(1.0 + mu * 2.5), r: baseR * 0.42, a: ma * 0.60, glow: 0.25)
                }
            }
        }
    }

    static func wovenDot(_ index: Int, time: Double, cleanupElapsed: Double?) -> (x: CGFloat, y: CGFloat, scale: CGFloat) {
        let i = Double(index)
        let travel = sin(time * 3.9 - i * 0.69) * 2.1
        guard let age = cleanupElapsed else { return (0, CGFloat(-travel), 1) }
        let progress = min(1, max(0, age / 0.36))
        let blend = progress * progress * (3 - 2 * progress)
        let direction = index.isMultiple(of: 2) ? 1.0 : -1.0
        let strand = sin(3.2 * age + direction * (i - 7) * 0.74)
        let breadth = 3.8 + 1.1 * sin(age * 2.1)
        let crossing = strand * breadth + direction * 1.5
        return (CGFloat(direction * 0.72 * cos(age * 2 - i * 0.46) * blend),
                CGFloat(-(travel + (crossing - travel) * blend)),
                CGFloat(1 + 0.25 * strand * blend))
    }

    private func drawDictationDots(start: CGFloat, centerY: CGFloat, cleanup: Bool, alpha overallAlpha: CGFloat = 1) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let age = certificationBeganAt.map { max(0, phaseElapsed - $0) }
        let count = cleanup ? Self.cleanupWaveDotCount : Self.recognitionDotCount
        let progress: CGFloat = cleanup ? (reduceMotion ? 1 : CGFloat(min(1, max(0, (age ?? 0) / 0.20)))) : 0
        let packing = progress * progress * (3 - 2 * progress)
        // Use the space beside the label and inside the rounded end as the extra dots appear.
        let rowStart = start - 4 * packing
        let lastCentre = Self.thinkingWaveWidth - 2 * Self.thinkingWaveRadius + 12 * packing
        let spacing = lastCentre / (CGFloat(Self.recognitionDotCount - 1) + CGFloat(Self.cleanupWaveDotCount - Self.recognitionDotCount) * packing)
        var dots: [(x: CGFloat, y: CGFloat, radius: CGFloat, alpha: CGFloat)] = []
        dots.reserveCapacity(count)
        for index in 0..<count {
            let slot = CGFloat(index) * spacing
            let visibility = min(1, max(0, (lastCentre - slot + 2) / 2))
            guard visibility > 0 else { continue }
            let dot = reduceMotion ? (x: CGFloat.zero, y: CGFloat.zero, scale: CGFloat(1))
                : Self.wovenDot(index, time: phaseElapsed, cleanupElapsed: age)
            let radius = Self.dictationDotRadius * dot.scale * (0.65 + 0.35 * visibility)
            var x = rowStart + min(slot + dot.x * 0.18, lastCentre)
            if packing < 1, let previous = dots.last {
                let separation = previous.radius + radius + 0.55
                let rise = dot.y - previous.y
                let run = sqrt(max(0, separation * separation - rise * rise))
                x += (1 - packing) * max(0, previous.x + run - x)
            }
            let alpha = min(1, 0.74 + dot.y * 0.065) * visibility
            dots.append((x, dot.y, radius, alpha))
        }

        // Where the woven strands meet, give the two dots just enough vertical
        // room to stay legible without forcing either strand into a fixed row.
        var clearance = [CGFloat](repeating: 0, count: dots.count)
        for index in dots.indices.dropFirst() where packing > 0 {
            let left = dots[index - 1]
            let right = dots[index]
            let run = right.x - left.x
            let separation = left.radius + right.radius + 0.55
            guard run < separation else { continue }
            let rise = sqrt(separation * separation - run * run)
            let direction: CGFloat = index.isMultiple(of: 2) ? -1 : 1
            let blend = min(1, packing * 4) * min(1, (separation - run) / 0.35)
            let lift = max(0, rise - direction * (right.y - left.y)) * blend / 2
            clearance[index - 1] = max(clearance[index - 1], lift)
            clearance[index] = max(clearance[index], lift)
        }

        let finaleElapsed = pasteFinaleBeganAt.map { phaseElapsed - $0 }
        var finaleLeft = rowStart - 23.5
        if finaleElapsed != nil {
            // The two layers lift at the leading edge to clear the subtitle.
            let titleWidth = Self.dictationTitleWidths[model.thinkingTitle]
                ?? (model.thinkingTitle as NSString).size(withAttributes: [.font: Self.dictationThinkingFont]).width
            let titleStart = start - Self.dictationThinkingTextWidth - Self.thinkingWaveGap - Self.thinkingWaveRadius
            let titleEnd = titleStart + titleWidth * Self.stackedDictationTitleScale
            finaleLeft = max(finaleLeft, titleEnd + 3)
        }
        for (index, dot) in dots.enumerated() {
            let y = dot.y + (index.isMultiple(of: 2) ? -clearance[index] : clearance[index])
            let pose = Self.pasteFinaleDot(index: index, elapsed: finaleElapsed,
                                          from: NSPoint(x: dot.x, y: y), left: finaleLeft, right: rowStart + 53.5)
            let radius = dot.radius + (Self.dictationDotRadius - dot.radius) * pose.progress
            let dotAlpha = (dot.alpha + (0.80 - dot.alpha) * pose.progress) * overallAlpha
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: dotAlpha)
            context.fillEllipse(in: CGRect(x: pose.center.x - radius, y: centerY + pose.center.y - radius,
                                           width: radius * 2, height: radius * 2))
        }
    }

    /// Settle in groups into two staggered layers of the same gentle wave.
    static func pasteFinaleDot(index: Int, elapsed: TimeInterval?, from: NSPoint, left: CGFloat, right: CGFloat)
        -> (center: NSPoint, progress: CGFloat) {
        guard let elapsed else { return (from, 0) }
        let group = index / 5
        let isUpper = index.isMultiple(of: 2)
        let delay = Double(group) * 0.053 + Double(index % 5) * 0.013 + (isUpper ? 0 : 0.050)
        let t = CGFloat(min(1, max(0, (elapsed - delay) / 0.32)))
        let progress = t * t * t * (t * (6 * t - 15) + 10)
        let u = Double(index) / Double(cleanupWaveDotCount - 1)
        let envelope = pow(sin(.pi * u), 0.7)
        let phase = 2 * Double.pi * (u - 0.13) + 0.25 * sin(2 * .pi * u)
        let wave = envelope * (5.5 * sin(phase) - 0.75 * sin(2.1 * elapsed - u * 6.2))
        let layer = isUpper ? 3.2 : -3.2
        let x = left + (right - left) * CGFloat(u)
        let y = CGFloat(wave + 4 * pow(1 - u, 4) + layer)
        return (NSPoint(x: from.x + (x - from.x) * progress,
                        y: from.y + (y - from.y) * progress), progress)
    }

    private func drawThinkingDots(count: Int, start: CGFloat, centerY: CGFloat, spacing: CGFloat, radius: CGFloat, alpha: CGFloat = 1) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for index in 0..<count {
            let wave = reduceMotion ? 0 : sin(spinnerPhase - CGFloat(index) * 0.75)
            let x = start + CGFloat(index) * spacing
            let y = centerY + wave * 2.6
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: (0.68 + wave * 0.30) * alpha)
            context.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
        }
    }

    private func drawCheck(at centre: NSPoint, color: NSColor) {
        let check = NSBezierPath()
        check.move(to: NSPoint(x: centre.x - 3.8, y: centre.y + 0.2))
        check.line(to: NSPoint(x: centre.x - 1.0, y: centre.y - 2.6))
        check.line(to: NSPoint(x: centre.x + 4.2, y: centre.y + 3.2))
        check.lineWidth = 1.8
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        color.setStroke()
        check.stroke()
    }

    private func drawStarting(in box: NSRect) {
        guard !reduceMotion, let context = NSGraphicsContext.current?.cgContext else { return }
        let colours = [NSColor.white.withAlphaComponent(0).cgColor,
                       NSColor.white.withAlphaComponent(0.35).cgColor,
                       NSColor.white.withAlphaComponent(0).cgColor] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colours, locations: [0, 0.5, 1]) else { return }
        let x = box.minX + CGFloat((phaseElapsed * 100).truncatingRemainder(dividingBy: Double(box.width + 40))) - 20
        context.drawLinearGradient(gradient, start: CGPoint(x: x - 16, y: box.midY),
                                   end: CGPoint(x: x + 16, y: box.midY), options: [])
    }

    private func drawResult(in box: NSRect) {
        let rowY = box.midY
        if model.isEffortHint {
            let label = model.resultText
            let textWidth = ceil((label as NSString).size(withAttributes: [.font: PillView.effortFont]).width)
            let x = box.minX + max(12, (box.width - textWidth) / 2)
            drawText(label, x: x, centerY: rowY, width: box.width - 24,
                     font: PillView.effortFont,
                     color: PillView.ink)
            return
        }
        let tint = model.warning ? VoiceBarPalette.warning : VoiceBarPalette.ink
        let centre = NSPoint(x: box.minX + 18, y: rowY)
        tint.withAlphaComponent(0.22).setFill()
        NSBezierPath(ovalIn: NSRect(x: centre.x - 8, y: centre.y - 8, width: 16, height: 16)).fill()
        tint.setStroke()
        tint.setFill()
        if model.warning {
            let stem = NSBezierPath()
            stem.move(to: NSPoint(x: centre.x, y: centre.y + 3.6))
            stem.line(to: NSPoint(x: centre.x, y: centre.y - 0.8))
            stem.lineWidth = 1.8
            stem.lineCapStyle = .round
            stem.stroke()
            NSBezierPath(ovalIn: NSRect(x: centre.x - 1, y: centre.y - 4, width: 2, height: 2)).fill()
        } else {
            drawCheck(at: centre, color: tint)
        }
        let text: String
        if model.requiresReview { text = L10n.text("待确认") }
        else if model.warning { text = model.resultText.isEmpty ? L10n.text("错误") : model.resultText }
        else { text = model.resultText.isEmpty ? L10n.text("（无内容）") : model.resultText }
        drawText(text, x: box.minX + (model.warning ? 31 : 34), centerY: rowY, width: box.width - (model.warning ? 37 : 46),
                 font: PillView.resultFont,
                 color: PillView.ink)
    }

    // MARK: drawing primitives

    /// A quiet grey disc with a dark ×.
    private func drawCancel(alpha: CGFloat = 1) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = cancelRect
        context.setFillColor(NSColor(calibratedWhite: 0.28 + cancelHoverAmount * 0.12, alpha: alpha).cgColor)
        context.fillEllipse(in: rect)
        let c = CGPoint(x: rect.midX, y: rect.midY), r: CGFloat = 4.6
        context.setStrokeColor(PillView.ink.withAlphaComponent(alpha).cgColor)
        context.setLineWidth(1.6)
        context.setLineCap(.round)
        context.beginPath()
        context.move(to: CGPoint(x: c.x - r, y: c.y - r))
        context.addLine(to: CGPoint(x: c.x + r, y: c.y + r))
        context.move(to: CGPoint(x: c.x - r, y: c.y + r))
        context.addLine(to: CGPoint(x: c.x + r, y: c.y - r))
        context.strokePath()
    }

    /// Stationary white bars change height around the centre line.
    private func drawWaveform(_ rect: NSRect, waveform: VoiceWaveform, collapse: CGFloat = 0, alpha: CGFloat = 1) {
        guard rect.width > 4, let context = NSGraphicsContext.current?.cgContext else { return }
        let width = VoiceBarGeometry.waveformBarWidth
        let stride = width + VoiceBarGeometry.waveformBarGap
        context.saveGState()
        context.clip(to: rect)
        let restingHeight = CGFloat(VoiceWaveform.restingHeight)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: alpha)
        for index in waveform.heights.indices {
            let height = restingHeight + (CGFloat(waveform.heights[index]) - restingHeight) * (1 - collapse)
            let line = NSRect(x: rect.minX + CGFloat(index) * stride, y: rect.midY - height / 2,
                              width: width, height: height)
            let aligned = backingAlignedRect(line, options: .alignAllEdgesNearest)
            let corner = min(1, min(aligned.width, aligned.height) / 2)
            context.addPath(CGPath(roundedRect: aligned, cornerWidth: corner, cornerHeight: corner, transform: nil))
        }
        context.fillPath()
        context.restoreGState()
    }

    /// Fixed travel speed keeps long and short processing labels equally calm.
    private func drawProcessingText(_ text: String, x: CGFloat, width: CGFloat, in box: NSRect, alpha: CGFloat = 1) {
        let font = Self.processingFont
        guard !reduceMotion, let context = NSGraphicsContext.current?.cgContext else {
            drawText(text, x: x, centerY: box.midY, width: width, font: font, color: PillView.ink.withAlphaComponent(alpha))
            return
        }
        let textWidth = min(width, ceil((text as NSString).size(withAttributes: [.font: font]).width))
        let travel = textWidth + 70
        let position = x + travel - CGFloat((phaseElapsed * 55).truncatingRemainder(dividingBy: Double(travel))) - 35
        context.saveGState()
        context.clip(to: NSRect(x: x, y: box.minY, width: width, height: box.height))
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        drawText(text, x: x, centerY: box.midY, width: width, font: font,
                 color: NSColor(calibratedWhite: 0.59, alpha: alpha))
        context.setBlendMode(.sourceAtop)
        let colors = [NSColor.white.withAlphaComponent(0).cgColor, NSColor.white.withAlphaComponent(alpha).cgColor,
                      NSColor.white.withAlphaComponent(0).cgColor] as CFArray
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.5, 1])!
        context.drawLinearGradient(gradient, start: CGPoint(x: position - 35, y: box.midY),
                                   end: CGPoint(x: position + 35, y: box.midY), options: [])
        context.endTransparencyLayer()
        context.restoreGState()
    }

    private func drawText(_ string: String, x: CGFloat, centerY: CGFloat, width: CGFloat,
                          font: NSFont, color: NSColor) {
        guard !string.isEmpty, width > 0 else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: Self.truncatingParagraphStyle,
        ]
        let text = string as NSString
        let height = text.size(withAttributes: attributes).height
        let rect = NSRect(x: x, y: centerY - height / 2, width: width, height: height)
        text.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }
}

private final class DisplayLinkProxy: NSObject {
    var onTick: (() -> Void)?
    @objc func step(_ link: CADisplayLink) { onTick?() }
}

/// The public indicator. All entry points are safe to call from any thread; they hop to
/// the main queue when needed. While hidden the drawing clock is invalidated, so the
/// indicator costs exactly zero CPU when idle.
final class RecordingBar {
    var onDismiss: (() -> Void)?
    /// Set by the host to react to the pill's cancel affordance. It only ever fires for
    /// a direct press on that affordance, never for a click on the pill body.
    var onCancel: (() -> Void)?
    /// Set by the host to finish the recording from the pill's stop button.
    var onStop: (() -> Void)?
    /// Recording cap, for the last-seconds countdown.
    var limitSeconds: Double = 120 {
        didSet { pillBox?.limitSeconds = limitSeconds }
    }

    /// The transparent panel stays fixed while the capsule changes size inside it.
    static let size = VoiceBarGeometry.overlay
    private static let pillCanvasWidth: CGFloat = 360
    private static let pillCanvasHeight: CGFloat = 46
    private static let tickInterval: TimeInterval = 1.0 / 60.0
    private static let enterFadeDuration: TimeInterval = 0.14
    private static let resultHold: TimeInterval = 1.0
    private static let warningHold: TimeInterval = 3.2
    private static let effortHold: TimeInterval = 1.5
    static let selectionCountHold: TimeInterval = 0.75
    static let selectionCountFade: TimeInterval = 0.30
    private static let fadeDuration: TimeInterval = VoiceBarGeometry.opacityDuration
    /// Cancelling answers a key press, so the capsule leaves at once instead of easing away.
    static let cancelFadeDuration: TimeInterval = 0.15

    /// Both views are created on first use.
    ///
    /// Constructing them in init() allocated the panel, its layer backing and the
    /// window-server resources at launch — measured at roughly 40 MB resident
    /// while the pill is not even visible, and most launches never record. They
    /// stay nil until something actually needs to display them.
    private var panelBox: PillPanel?
    private var pillBox: PillView?
    private var model = RecordingBarModel()
    private var timer: Timer?
    private var displayLink: CADisplayLink?
    private let displayLinkProxy = DisplayLinkProxy()
    private var timerPhase: RecordingBarModel.Phase?
    private var fadeToken = 0
    private var enterFadeToken = 0
    private var isEnteringFade = false
    private var isDismissing = false
    private var screenCheckedAt: Double = 0
    private var cachedScreenFrame: NSRect = .zero
    private var mouseScreenNumber: NSNumber?
    private var screenParamsObserver: NSObjectProtocol?
    private var microphoneHintPanel: PillPanel?
    private var microphoneHintDismissal: DispatchWorkItem?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var currentTake: UUID?
    private var resultAt: TimeInterval?
    private var resultDismissWork: DispatchWorkItem?
    private var resizing: (from: NSRect, to: NSRect, start: TimeInterval)?
    private var lastCountdownSecond: Int?

    /// Nothing is allocated here on purpose: the panel is the expensive part and
    /// is only needed once dictation actually starts (or on an explicit warm-up).
    init() {
        displayLinkProxy.onTick = { [weak self] in self?.tick() }
        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.cachedScreenFrame = .zero
        }
    }

    /// The panel, built on first access. Construction now lives in createPanel().
    private var panel: PillPanel {
        if let existing = panelBox { return existing }
        let created = createPanel()
        panelBox = created
        return created
    }

    /// The pill view, built on first access. Uses a fixed-size backing canvas so morphing
    /// the capsule never reallocates the CALayer backing store or triggers AppKit relayout.
    private var pill: PillView {
        if let existing = pillBox { return existing }
        let canvas = NSRect(x: ((Self.size.width - Self.pillCanvasWidth) / 2).rounded(),
                            y: (VoiceBarGeometry.bottomInset - 4).rounded(),
                            width: Self.pillCanvasWidth,
                            height: Self.pillCanvasHeight)
        let view = PillView(frame: canvas)
        view.onCancel = { [weak self] in self?.onCancel?() }
        view.onStop = { [weak self] in self?.onStop?() }
        view.handoffPause = 0
        view.countdownInsideCapsule = false
        view.limitSeconds = limitSeconds
        let initial = NSRect(x: ((Self.size.width - 116) / 2).rounded(), y: VoiceBarGeometry.bottomInset,
                             width: 116, height: PillView.height)
        view.setCapsuleFrameInSuperview(initial)
        pillBox = view
        return view
    }

    /// Build the pill panel. Reached from `panel`, i.e. on first display or on an
    /// explicit warm-up — never from the hot paths below.
    private func createPanel() -> PillPanel {
        let rect = NSRect(origin: .zero, size: RecordingBar.size)
        let created = PillPanel(contentRect: rect,
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered,
                                defer: false)
        created.appearance = VoiceBarPalette.appearance
        created.contentView = RecordingOverlayHost(pill: pill)
        created.isFloatingPanel = true
        created.becomesKeyOnlyIfNeeded = true
        created.level = .statusBar
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        created.hidesOnDeactivate = false
        created.isReleasedWhenClosed = false
        created.isMovable = false
        created.isMovableByWindowBackground = false
        created.backgroundColor = .clear
        created.isOpaque = false
        created.hasShadow = false // two specified shadows are drawn inside the transparent carrier
        created.animationBehavior = .none
        created.titleVisibility = .hidden
        created.isRestorable = false
        created.ignoresMouseEvents = true
        created.acceptsMouseMovedEvents = true
        created.alphaValue = 1
        created.orderOut(nil)
        return created
    }

    /// Build the panel ahead of the first recording, without showing it.
    ///
    /// The host calls this once shortly after launch: the panel costs ~40 MB and
    /// need not exist while idle, but building it *during* the first recording
    /// would drop the first frame of the waveform.
    func warmUp() {
        _ = panel
    }

    func resetAfterOnboarding() {
        guard model.phase == .hidden else { return }
        panelBox?.close()
        panelBox = nil
        pillBox = nil
        warmUp()
    }

    deinit {
        stopTimer()
        stopPointerTracking()
        if let screenParamsObserver { NotificationCenter.default.removeObserver(screenParamsObserver) }
    }

    /// True while the pill is on screen (recording, thinking or the result flash).
    /// Reads the box directly: answering must never build the panel.
    var isVisible: Bool { panelBox?.isVisible ?? false }

    /// The phase the pill is in; exposed for wiring and diagnostics.
    var phase: RecordingBarModel.Phase { model.phase }
    var capsuleSize: CGSize? { pillBox?.capsuleFrameInSuperview.size }

    /// Read-only snapshot of the panel facts that guarantee the pill can never steal
    /// focus. Building it has no side effects, so ./test.sh can assert the focus
    /// contract against the real panel without ever putting it on screen.
    struct FocusPolicy: Equatable {
        var nonactivating: Bool
        var becomesKeyOnlyIfNeeded: Bool
        var floatingPanel: Bool
        var level: Int
        var joinsAllSpaces: Bool
        var fullScreenAuxiliary: Bool
        var canBecomeKey: Bool
        var canBecomeMain: Bool
        var onScreen: Bool
    }

    var focusPolicy: FocusPolicy {
        // Reads `panel`, so asking for the policy builds the panel on purpose:
        // ./test.sh asserts this contract against the real panel, which is the
        // only way to prove the pill cannot steal focus without showing it.
        FocusPolicy(nonactivating: panel.styleMask.contains(.nonactivatingPanel),
                    becomesKeyOnlyIfNeeded: panel.becomesKeyOnlyIfNeeded,
                    floatingPanel: panel.isFloatingPanel,
                    level: panel.level.rawValue,
                    joinsAllSpaces: panel.collectionBehavior.contains(.canJoinAllSpaces),
                    fullScreenAuxiliary: panel.collectionBehavior.contains(.fullScreenAuxiliary),
                    canBecomeKey: panel.canBecomeKey,
                    canBecomeMain: panel.canBecomeMain,
                    onScreen: panel.isVisible)
    }

    // MARK: API

    final class Take {
        private weak var bar: RecordingBar?
        private let id: UUID
        private let mode: RecordingBarMode

        fileprivate init(bar: RecordingBar, id: UUID, mode: RecordingBarMode) {
            self.bar = bar
            self.id = id
            self.mode = mode
        }

        private func apply(_ change: @escaping (RecordingBar) -> Void) {
            guard let bar else { return }
            bar.onMain { [id] in
                guard bar.currentTake == id else { return }
                change(bar)
            }
        }

        func recording(destination: String, badge: String) {
            apply {
                guard $0.model.isStartingMicrophone else { return }
                $0.showRecording(destination: destination, badge: badge, mode: self.mode)
            }
        }

        func badge(_ text: String) {
            apply { $0.model.updateBadge(text); $0.pushModel() }
        }

        func level(_ value: Float, elapsed: Double) {
            apply { $0.update(level: value, elapsed: elapsed) }
        }

        func processing(activity: RecordingBarModel.ThinkingActivity = .transcription) {
            apply {
                guard $0.model.phase == .recording else { return }
                $0.model.processing(activity: activity)
                $0.showThinking(detail: "")
            }
        }

        func status(_ detail: String) {
            apply {
                guard $0.model.phase == .thinking, $0.model.isProcessingCapture else { return }
                $0.showThinking(detail: detail)
            }
        }

        func retrying(attempt: Int, total: Int, offline: Bool) {
            apply {
                guard $0.model.phase == .thinking, $0.model.isProcessingCapture else { return }
                $0.model.showRetry(attempt: attempt, total: total, offline: offline)
                $0.pushModel()
            }
        }

        func reconnected() {
            apply {
                guard $0.model.phase == .thinking, $0.model.isProcessingCapture, $0.model.retryState != nil else { return }
                $0.model.clearRetry()
                $0.pushModel()
            }
        }

        func done() {
            apply { bar in
                guard bar.model.phase == .thinking, bar.model.isProcessingCapture else { return }
                bar.hide()
            }
        }

        func needsReview(_ text: String) { apply { $0.showResult(text, warning: true, requiresReview: true) } }

        func failed(_ text: String) {
            apply { bar in
                guard bar.model.phase == .thinking, bar.model.isProcessingCapture else { return }
                bar.showResult(text, warning: true)
            }
        }

        func cancel() { apply { $0.cancel() } }
        func cancelImmediate() { apply { $0.hide(animated: false) } }
    }

    func begin(handsFree: Bool) -> Take {
        let id = UUID()
        onMain {
            self.currentTake = id
            self.showThinking(detail: L10n.text("正在打开麦克风…"), startingMicrophone: true)
        }
        return Take(bar: self, id: id, mode: handsFree ? .handsFree : .recording)
    }

    /// Starts the listening look. The destination is the bundle id the text will land in.
    func showRecording(destination: String, badge: String = "", mode: RecordingBarMode = .handsFree) {
        onMain {
            self.cancelPendingFade()
            self.model.showRecording(destination: destination, badge: badge, mode: mode)
            self.pill.reduceMotion = RecordingBar.prefersReducedMotion
            self.pushModel()
            self.present()
            self.startTimer()
        }
    }

    /// Called about 20x per second while recording: live level 0...1 and elapsed seconds.
    func update(level: Float, elapsed: Double) {
        onMain {
            guard self.model.phase == .recording else { return }
            let wasCountingDown = self.limitSeconds - self.model.elapsed <= PillView.countdownSeconds
            self.model.update(level: level, elapsed: elapsed)
            let remaining = self.limitSeconds - self.model.elapsed
            let isCountingDown = remaining <= PillView.countdownSeconds
            let countdownSecond = isCountingDown ? Int(max(0, remaining).rounded(.down)) : nil
            if wasCountingDown != isCountingDown || countdownSecond != self.lastCountdownSecond {
                self.lastCountdownSecond = countdownSecond
                self.pushModel()
            } else {
                self.pill.updateElapsed(self.model.elapsed)
            }
            self.pill.receiveLevel(self.model.level)
        }
    }

    /// Show the capture device without taking keyboard or mouse focus.
    func showMicrophoneHint(_ name: String, title: String = L10n.text("当前麦克风")) {
        onMain { [self] in
            self.hideMicrophoneHint()
            let view = MicrophoneHintView(name: name, title: title)
            let hint = PillPanel(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            hint.appearance = VoiceBarPalette.appearance
            hint.contentView = view
            hint.isFloatingPanel = true
            hint.becomesKeyOnlyIfNeeded = true
            hint.level = .statusBar
            hint.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            hint.hidesOnDeactivate = false
            hint.isReleasedWhenClosed = false
            hint.isOpaque = false
            hint.backgroundColor = .clear
            hint.hasShadow = true
            hint.ignoresMouseEvents = true
            hint.animationBehavior = .none
            self.microphoneHintPanel = hint
            self.positionMicrophoneHint()
            hint.orderFrontRegardless()
            let dismissal = DispatchWorkItem { [weak self, weak hint] in
                guard let self, self.microphoneHintPanel === hint else { return }
                self.hideMicrophoneHint()
            }
            self.microphoneHintDismissal = dismissal
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: dismissal)
        }
    }

    private func positionMicrophoneHint() {
        guard let hint = microphoneHintPanel, let bar = panelBox, let host = bar.contentView as? RecordingOverlayHost else { return }
        let anchor = bar.convertToScreen(NSRect(x: host.bounds.midX, y: host.hintTop, width: 0, height: 0))
        hint.setFrameOrigin(NSPoint(x: (anchor.midX - hint.frame.width / 2).rounded(), y: (anchor.maxY + 8).rounded()))
    }

    private func hideMicrophoneHint() {
        microphoneHintDismissal?.cancel()
        microphoneHintDismissal = nil
        microphoneHintPanel?.orderOut(nil)
        microphoneHintPanel = nil
    }

    /// Transcription / cleanup in flight.
    func showThinking(detail: String, startingMicrophone: Bool = false, activity: RecordingBarModel.ThinkingActivity? = nil) {
        onMain {
            self.cancelPendingFade()
            self.hideMicrophoneHint()
            self.model.showThinking(detail: detail, startingMicrophone: startingMicrophone, activity: activity)
            self.pill.reduceMotion = RecordingBar.prefersReducedMotion
            self.pushModel()
            self.present()
            self.startTimer()
        }
    }

    func beginCertification() {
        onMain {
            guard self.model.beginCertification() else { return }
            self.pushModel()
        }
    }

    var canAnimatePaste: Bool {
        model.phase == .thinking && model.thinkingActivity == .cleanup
            && panelBox?.isVisible == true && !Self.prefersReducedMotion
    }

    /// The text is already on its way: play the finale beside it, then leave.
    /// Anything shown meanwhile (a new recording, a warning) takes the capsule over.
    func finishWithPasteFinale() {
        onMain {
            guard self.canAnimatePaste, !self.isDismissing else { self.hide(); return }
            let token = self.fadeToken
            self.isPlayingPasteFinale = true
            self.pill.beginPasteFinale { [weak self] in
                guard let self, self.fadeToken == token else { return }
                self.hide()
            }
            self.startTimer()
        }
    }

    private(set) var isPlayingPasteFinale = false

    /// Brief confirmation, then a short fade out. A warning shows an amber mark instead.
    func showResult(_ text: String, warning: Bool, requiresReview: Bool = false) {
        onMain {
            self.cancelPendingFade()
            self.hideMicrophoneHint()
            self.currentTake = nil
            self.resultAt = ProcessInfo.processInfo.systemUptime
            self.model.showResult(text, warning: warning, requiresReview: requiresReview)
            self.pill.reduceMotion = RecordingBar.prefersReducedMotion
            self.pushModel()
            self.present()
            self.stopTimer()
            self.stopPointerTracking()
            self.scheduleResultDismissal()
            if self.resizing != nil { self.startTimer() }
        }
    }

    /// Brief 1–2 beat ending capsule showing a concise English effort recommendation for agent tools.
    func showEffortHint(_ label: String) {
        onMain {
            self.cancelPendingFade()
            self.hideMicrophoneHint()
            self.currentTake = nil
            self.resultAt = ProcessInfo.processInfo.systemUptime
            self.model.showEffortHint(label)
            self.pill.reduceMotion = RecordingBar.prefersReducedMotion
            self.pushModel()
            self.present()
            self.stopTimer()
            self.stopPointerTracking()
            self.scheduleResultDismissal()
            if self.resizing != nil { self.startTimer() }
        }
    }

    private func scheduleResultDismissal() {
        resultDismissWork?.cancel()
        let hold = model.isEffortHint ? Self.effortHold : (model.warning ? Self.warningHold : Self.resultHold)
        let token = fadeToken
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.fadeToken == token, !self.isDismissing, self.model.phase == .result else { return }
            self.fadeOut()
        }
        resultDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + hold, execute: work)
    }

    /// Immediately show the count, then dismiss without a display timer.
    func flashSelectionCount(for text: String) {
        onMain {
            self.cancelPendingFade()
            self.stopTimer()
            self.hideMicrophoneHint()
            self.currentTake = nil
            self.resultAt = nil
            self.model.showSelectionCount(RecordingBarFormat.selectionCount(text))
            self.pushModel()
            self.present(animated: false)
            let token = self.fadeToken
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.selectionCountHold) { [weak self] in
                guard let self, self.fadeToken == token else { return }
                self.fadeOut(phase: .selectionCount, duration: Self.selectionCountFade)
            }
        }
    }

    /// Stop interaction immediately, then fade the visible capsule (or dismiss immediately).
    func hide(animated: Bool = true) {
        onMain {
            self.currentTake = nil
            self.cancelPendingFade()
            self.stopPointerTracking()
            self.hideMicrophoneHint()
            if animated {
                self.fadeOut(phase: self.model.phase)
            } else {
                self.dismiss()
            }
        }
    }

    /// The user cancelled: hold the current frame still and clear the capsule quickly.
    func cancel() {
        onMain {
            self.currentTake = nil
            self.cancelPendingFade()
            self.stopPointerTracking()
            self.hideMicrophoneHint()
            self.stopTimer()
            self.resizing = nil
            self.fadeOut(phase: self.model.phase, duration: Self.cancelFadeDuration, timing: .easeOut)
        }
    }

    // MARK: internals

    private static var prefersReducedMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func onMain(_ body: @escaping () -> Void) {
        if Thread.isMainThread {
            body()
        } else {
            DispatchQueue.main.async(execute: body)
        }
    }

    private func pushModel() {
        let previous = pill.model
        let wasCountingDown = limitSeconds - previous.elapsed <= PillView.countdownSeconds
        let isCountingDown = limitSeconds - model.elapsed <= PillView.countdownSeconds
        let widthChanged = previous.phase != model.phase || previous.badge != model.badge
            || previous.detail != model.detail || previous.resultText != model.resultText
            || previous.thinkingActivity != model.thinkingActivity
            || previous.mode != model.mode || previous.isStartingMicrophone != model.isStartingMicrophone
            || wasCountingDown != isCountingDown
        pill.model = model
        if previous.phase == .selectionCount || model.phase == .selectionCount {
            let showingCount = model.phase == .selectionCount
            pill.setAccessibilityElement(showingCount)
            pill.setAccessibilityRole(showingCount ? .staticText : nil)
            pill.setAccessibilityValue(showingCount ? model.resultText : nil)
        }
        (panelBox?.contentView as? RecordingOverlayHost)?.apply(model)
        // Resize only a panel that exists and is showing: sizing must not build one.
        if widthChanged, let existing = panelBox, existing.isVisible { resizeToCapsule(existing) }
    }

    private func capsuleFrame() -> NSRect {
        let width = (pill.presentationWidth * PillView.displayScale).rounded()
        return NSRect(x: ((Self.size.width - width) / 2).rounded(), y: VoiceBarGeometry.bottomInset,
                      width: width, height: pill.presentationHeight * PillView.displayScale)
    }

    /// Keep the capsule centred on the same bottom-centre point as its width changes.
    private func resizeToCapsule(_ target: PillPanel) {
        let frame = capsuleFrame()
        guard resizing?.to != frame else { return }
        let current = pill.capsuleFrameInSuperview
        if !pill.reduceMotion, current != frame {
            resizing = (current, frame, ProcessInfo.processInfo.systemUptime)
        } else {
            resizing = nil
            applyCapsuleFrame(frame, to: target)
        }
    }

    private func ensurePillCanvasCovers(_ frame: NSRect) {
        let neededWidth = max(Self.pillCanvasWidth, ceil(frame.width) + 16)
        let neededHeight = max(Self.pillCanvasHeight, ceil(frame.height) + 8)
        if pill.frame.width < neededWidth || pill.frame.height < neededHeight {
            let canvas = NSRect(x: ((Self.size.width - neededWidth) / 2).rounded(),
                                y: (VoiceBarGeometry.bottomInset - 4).rounded(),
                                width: neededWidth, height: neededHeight)
            pill.frame = canvas
        }
    }

    private func applyCapsuleFrame(_ frame: NSRect, to target: PillPanel) {
        guard pill.capsuleFrameInSuperview != frame else { return }
        ensurePillCanvasCovers(frame)
        pill.setCapsuleFrameInSuperview(frame)
        (target.contentView as? RecordingOverlayHost)?.updateCapsuleGeometry(frame)
        if model.showsCancelButton { updatePointerPassthrough() }
    }

    private func present(animated: Bool = true) {
        let entering = !panel.isVisible
        if entering || model.phase == .recording || !animated { positionOnMouseScreen() }
        if entering || !animated {
            resizing = nil
            let frame = capsuleFrame()
            ensurePillCanvasCovers(frame)
            pill.setCapsuleFrameInSuperview(frame)
            let host = panel.contentView as? RecordingOverlayHost
            host?.apply(model)
            host?.updateCapsuleGeometry(frame)
        }
        let fadesIn = entering && animated && !Self.prefersReducedMotion
        if fadesIn {
            enterFadeToken += 1
            let token = enterFadeToken
            isEnteringFade = true
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            startPointerTracking()
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = Self.enterFadeDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }, completionHandler: { [weak self] in
                if self?.enterFadeToken == token { self?.isEnteringFade = false }
            })
        } else {
            if !animated || (!isEnteringFade && panel.alphaValue != 1) {
                enterFadeToken += 1
                isEnteringFade = false
                if animated && !Self.prefersReducedMotion {
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.12
                        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        panel.animator().alphaValue = 1
                    }
                } else {
                    NSAnimationContext.beginGrouping()
                    NSAnimationContext.current.duration = 0
                    panel.animator().alphaValue = 1
                    NSAnimationContext.endGrouping()
                }
            }
            panel.orderFrontRegardless()
            startPointerTracking()
        }
        updatePointerPassthrough()
    }

    /// Bottom-centre of whichever screen currently holds the mouse.
    private func positionOnMouseScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let target = screen else { return }
        cachedScreenFrame = target.frame
        mouseScreenNumber = target.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let visible = target.visibleFrame
        let size = Self.size
        let nextFrame = NSRect(x: (visible.midX - size.width / 2).rounded(),
                               y: (visible.minY + 24 - VoiceBarGeometry.bottomInset).rounded(),
                               width: size.width, height: size.height)
        if panel.frame != nextFrame {
            panel.setFrame(nextFrame, display: false)
        }
        positionMicrophoneHint()
    }

    private func updatePointerPassthrough() {
        guard let panelBox, let pillBox else { return }
        let inside = model.showsCancelButton
            && VoiceBarGeometry.contains(NSEvent.mouseLocation, in: panelBox.convertToScreen(pillBox.capsuleFrameInSuperview))
        let ignore = isDismissing || !inside
        if panelBox.ignoresMouseEvents != ignore { panelBox.ignoresMouseEvents = ignore }
    }

    private func startPointerTracking() {
        guard model.showsCancelButton else { stopPointerTracking(); return }
        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] _ in
                self?.updatePointerPassthrough()
            }
        }
        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] event in
                self?.updatePointerPassthrough()
                return event
            }
        }
    }

    private func stopPointerTracking() {
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        globalMouseMonitor = nil
        localMouseMonitor = nil
    }

    private func startTimer() {
        guard (displayLink == nil && timer == nil) || timerPhase != model.phase else { return }
        stopTimer()
        if !pill.reduceMotion, let host = panelBox?.contentView {
            let link = host.displayLink(target: displayLinkProxy, selector: #selector(DisplayLinkProxy.step(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            displayLink = link
            timerPhase = model.phase
            return
        }
        let interval = pill.reduceMotion ? 0.05 : Self.tickInterval
        let ticker = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
        timerPhase = model.phase
    }

    private func stopTimer() {
        displayLink?.invalidate()
        displayLink = nil
        timer?.invalidate()
        timer = nil
        timerPhase = nil
    }

    private func tick() {
        guard model.isVisible, panelBox?.isVisible == true else {
            stopTimer()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let motion = resizing, let panelBox {
            let elapsed = (now - motion.start) / VoiceBarGeometry.shapeDuration
            let amount = VoiceBarGeometry.shapeProgress(elapsed)
            func mix(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * amount }
            applyCapsuleFrame(NSRect(x: mix(motion.from.minX, motion.to.minX), y: motion.to.minY,
                                    width: mix(motion.from.width, motion.to.width),
                                    height: mix(motion.from.height, motion.to.height)), to: panelBox)
            if elapsed >= 1 { resizing = nil }
        }
        // Static .result / effort hint holds need zero 120Hz CADisplayLink wakeups once resize finishes.
        if model.phase == .result && resizing == nil {
            stopTimer()
            return
        }
        let hold = model.isEffortHint ? Self.effortHold : (model.warning ? Self.warningHold : Self.resultHold)
        if !isDismissing, model.phase == .result, let resultAt, now - resultAt >= hold {
            fadeOut()
            return
        }
        if !isDismissing, now - screenCheckedAt >= 0.15 {
            screenCheckedAt = now
            let mouse = NSEvent.mouseLocation
            if cachedScreenFrame.isEmpty || !NSMouseInRect(mouse, cachedScreenFrame, false) {
                if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }),
                   screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber != mouseScreenNumber {
                    positionOnMouseScreen()
                }
            }
        }
        pill.advance(at: now)
        if model.showsCancelButton { updatePointerPassthrough() }
    }

    private func cancelPendingFade() {
        fadeToken += 1
        isDismissing = false
        isPlayingPasteFinale = false
        resultDismissWork?.cancel()
        resultDismissWork = nil
    }

    private func fadeOut(phase: RecordingBarModel.Phase = .result, duration: TimeInterval = RecordingBar.fadeDuration,
                         timing: CAMediaTimingFunctionName = .easeInEaseOut) {
        guard model.phase == phase, let panel = panelBox, panel.isVisible, !Self.prefersReducedMotion else {
            dismiss()
            return
        }
        enterFadeToken += 1
        isEnteringFade = false
        panel.ignoresMouseEvents = true
        fadeToken += 1
        isDismissing = true
        let token = fadeToken
        let finish = { [weak self] in
            // A newer state may have re-presented the pill while this fade was running.
            guard let self = self, self.fadeToken == token, self.model.phase == phase else { return }
            self.dismiss()
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: timing)
            panel.animator().alphaValue = 0
        }, completionHandler: finish)
        // AppKit can omit the completion when the window's animation is interrupted.
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.04, execute: finish)
    }

    private func dismiss() {
        currentTake = nil
        resultAt = nil
        resizing = nil
        lastCountdownSecond = nil
        enterFadeToken += 1
        isEnteringFade = false
        hideMicrophoneHint()
        stopTimer()
        stopPointerTracking()
        cancelPendingFade()
        // Only touch an existing panel: hiding must not build one.
        if let existing = panelBox {
            existing.orderOut(nil)
            existing.alphaValue = 1
        }
        model.hide()
        pushModel()
        onDismiss?()
    }
}


final class MicrophoneHintView: NSView {
    private let name: String
    private let title: String
    private static let titleFont = InterfaceTypography.localizedAppKit(10, weight: .medium)
    private static let nameFont = InterfaceTypography.localizedAppKit(12, weight: .semibold)

    init(name: String, title: String = L10n.text("当前麦克风")) {
        self.name = name
        self.title = title
        let width = min(300, max(160, ceil((name as NSString).size(withAttributes: [.font: Self.nameFont]).width) + 48))
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 46))
        appearance = VoiceBarPalette.appearance
    }
    required init?(coder: NSCoder) { fatalError("Microphone hint is created in code") }
    override var fittingSize: NSSize { frame.size }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let shape = NSBezierPath(roundedRect: rect, xRadius: min(99, rect.height / 2), yRadius: min(99, rect.height / 2))
        VoiceBarPalette.card.setFill()
        shape.fill()
        VoiceBarPalette.edge.setStroke()
        shape.lineWidth = 1
        shape.stroke()
        let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            .applying(.init(paletteColors: [VoiceBarPalette.ink]))
        let symbol = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        if let symbol {
            NSGraphicsContext.saveGraphicsState()
            let iconRect = NSRect(x: 13, y: 14, width: 14, height: 18)
            symbol.draw(in: iconRect)
            NSGraphicsContext.restoreGraphicsState()
        }
        (title as NSString).draw(at: NSPoint(x: 37, y: 27), withAttributes: [
            .font: Self.titleFont, .foregroundColor: VoiceBarPalette.ink.withAlphaComponent(0.6)])
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        (name as NSString).draw(in: NSRect(x: 37, y: 8, width: bounds.width - 48, height: 17),
                               withAttributes: [.font: Self.nameFont, .foregroundColor: VoiceBarPalette.ink,
                                                .paragraphStyle: paragraph])
    }
}
