import AppKit
import ApplicationServices
import CoreText
import QuartzCore

// EffortCaretTag.swift - Option A: refined obsidian serif micro-tag floating just above
// the text caret (or focused input's top-right edge) right after paste completes.
//
// Animation choreography:
//   1. The obsidian hairline pill materializes smoothly above the caret.
//   2. Inside the pill, each letter of the effort label reveals left-to-right with a
//      subtle micro-fade and upward settle while preserving exact serif kerning.
//
// Focus & input safety:
//   * Borderless .nonactivatingPanel with canBecomeKey == false, canBecomeMain == false,
//     and ignoresMouseEvents == true, so it never steals focus or intercepts typing/clicks.

private final class EffortTagPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class EffortPillSurface: NSView {
    struct GlyphSlot {
        let character: String
        let xOffset: CGFloat
        let visibleIndex: Int
    }

    var fillColor: NSColor = NSColor(calibratedRed: 0.08, green: 0.08, blue: 0.09, alpha: 0.90)
    var borderColor: NSColor = NSColor.white.withAlphaComponent(0.14)
    var inkColor: NSColor = NSColor(calibratedWhite: 0.96, alpha: 0.95)
    var font: NSFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    var kern: CGFloat = 0.35
    var attributedLabel: NSAttributedString = NSAttributedString()
    var glyphSlots: [GlyphSlot] = []

    /// Elapsed seconds since letter reveal began. `nil` draws the completed label directly.
    var revealElapsed: TimeInterval? = nil
    var revealDelay: TimeInterval = 0.08
    var charStagger: TimeInterval = 0.042
    var charFadeDuration: TimeInterval = 0.12

    override var isOpaque: Bool { false }

    func configure(text: String, font: NSFont, ink: NSColor, border: NSColor, kern: CGFloat) {
        self.font = font
        self.inkColor = ink
        self.borderColor = border
        self.kern = kern
        let attributed = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: ink,
            .kern: kern,
        ])
        self.attributedLabel = attributed

        let line = CTLineCreateWithAttributedString(attributed)
        var slots: [GlyphSlot] = []
        var utf16Offset = 0
        var visibleIndex = 0
        for ch in text {
            let s = String(ch)
            let len = s.utf16.count
            if !ch.isWhitespace {
                let xOff = CTLineGetOffsetForStringIndex(line, utf16Offset, nil)
                slots.append(GlyphSlot(character: s, xOffset: xOff, visibleIndex: visibleIndex))
                visibleIndex += 1
            }
            utf16Offset += len
        }
        self.glyphSlots = slots
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let inset = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = inset.height / 2
        let path = NSBezierPath(roundedRect: inset, xRadius: radius, yRadius: radius)
        fillColor.setFill()
        path.fill()

        borderColor.setStroke()
        path.lineWidth = 0.75
        path.stroke()

        let textSize = attributedLabel.size()
        let baseX = floor((bounds.width - textSize.width) / 2)
        // Slight +0.5pt optical lift so BigCaslon / Georgia serif cap-height sits visually centered.
        let baseY = floor((bounds.height - textSize.height) / 2) + 0.5

        guard let elapsed = revealElapsed, !glyphSlots.isEmpty else {
            attributedLabel.draw(at: NSPoint(x: baseX, y: baseY))
            return
        }

        let baseAlpha = inkColor.alphaComponent
        for slot in glyphSlots {
            let start = revealDelay + Double(slot.visibleIndex) * charStagger
            let rawT = (elapsed - start) / charFadeDuration
            if rawT <= 0 { continue }
            let t = min(1.0, rawT)
            // Cubic ease-out for velvety settle
            let eased = 1.0 - pow(1.0 - t, 3.0)
            let charColor = inkColor.withAlphaComponent(baseAlpha * CGFloat(eased))
            let yShift = CGFloat(1.0 - eased) * 1.5
            let piece = NSAttributedString(string: slot.character, attributes: [
                .font: font,
                .foregroundColor: charColor,
            ])
            piece.draw(at: NSPoint(x: baseX + slot.xOffset, y: baseY - yShift))
        }
    }
}

final class EffortCaretTag {
    static let shared = EffortCaretTag()

    private static let height: CGFloat = 22
    private static let horizontalPadding: CGFloat = 11
    private static let holdDuration: TimeInterval = 1.45
    private static let fadeInDuration: TimeInterval = 0.20
    private static let fadeOutDuration: TimeInterval = 0.28
    private static let revealDelay: TimeInterval = 0.08
    private static let maxCharStagger: TimeInterval = 0.042
    private static let maxStaggerSpan: TimeInterval = 0.26
    private static let charFadeDuration: TimeInterval = 0.12
    private static let serifFont: NSFont = NSFont(name: "BigCaslon-Medium", size: 12)
        ?? NSFont(name: "Georgia", size: 11.5)
        ?? NSFont(name: "Times New Roman", size: 11.5)
        ?? NSFont.systemFont(ofSize: 11.5, weight: .medium)

    private var panel: EffortTagPanel?
    private let surface = EffortPillSurface()
    private var revealTimer: Timer?
    private var dismissWork: DispatchWorkItem?
    private var generation: UInt64 = 0

    /// Where the caret or field is, asked off the main thread: the app being asked may be slow to answer.
    private static let anchorQueue = DispatchQueue(label: "com.dsh.voice.effort-anchor", qos: .userInitiated)

    private init() {}

    /// The first panel and serif font cost several frames; build them before they are needed.
    func warmUp() {
        _ = ensurePanel()
        _ = NSAttributedString(string: "High", attributes: [.font: Self.serifFont]).size()
    }

    func show(_ label: String) {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.show(trimmed) }
            return
        }
        generation &+= 1
        let token = generation
        revealTimer?.invalidate()
        revealTimer = nil
        dismissWork?.cancel()
        dismissWork = nil
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 900
        Self.anchorQueue.async { [weak self] in
            let caret = Self.focusedCaretRectInAppKit(primaryHeight: primaryHeight)
            let field = caret == nil ? Self.focusedElementRectInAppKit(primaryHeight: primaryHeight) : nil
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                self.present(trimmed, token: token, caret: caret, field: field)
            }
        }
    }

    private func present(_ trimmed: String, token: UInt64, caret: NSRect?, field: NSRect?) {
        let panel = ensurePanel()
        let (ink, border) = Self.palette(for: trimmed)
        surface.configure(text: trimmed, font: Self.serifFont, ink: ink, border: border, kern: 0.35)

        let textWidth = ceil(surface.attributedLabel.size().width)
        let size = NSSize(width: max(50, textWidth + Self.horizontalPadding * 2), height: Self.height)
        let targetOrigin = Self.anchorOrigin(for: size, caret: caret, field: field)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        let visibleCount = max(1, surface.glyphSlots.count)
        let stagger = visibleCount > 1
            ? min(Self.maxCharStagger, Self.maxStaggerSpan / Double(visibleCount - 1))
            : 0
        let totalRevealDuration = reduced
            ? 0
            : Self.revealDelay + Double(visibleCount - 1) * stagger + Self.charFadeDuration

        surface.revealDelay = Self.revealDelay
        surface.charStagger = stagger
        surface.charFadeDuration = Self.charFadeDuration
        surface.revealElapsed = reduced ? nil : 0
        surface.frame = NSRect(origin: .zero, size: size)
        surface.needsDisplay = true

        let startOrigin = reduced ? targetOrigin : NSPoint(x: targetOrigin.x, y: targetOrigin.y - 4)
        panel.setFrame(NSRect(origin: startOrigin, size: size), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduced ? 0.12 : Self.fadeInDuration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1.0)
            panel.animator().alphaValue = 1
            if !reduced {
                panel.animator().setFrameOrigin(targetOrigin)
            }
        }

        if !reduced {
            let revealStart = CACurrentMediaTime()
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
                guard let self, self.generation == token else {
                    timer.invalidate()
                    return
                }
                let elapsed = CACurrentMediaTime() - revealStart
                if elapsed >= totalRevealDuration {
                    self.surface.revealElapsed = nil
                    self.surface.needsDisplay = true
                    timer.invalidate()
                    self.revealTimer = nil
                } else {
                    self.surface.revealElapsed = elapsed
                    self.surface.needsDisplay = true
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            revealTimer = timer
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, let panel = self.panel else { return }
            self.revealTimer?.invalidate()
            self.revealTimer = nil
            let endOrigin = reduced ? targetOrigin : NSPoint(x: targetOrigin.x, y: targetOrigin.y + 3)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = reduced ? 0.14 : Self.fadeOutDuration
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)
                panel.animator().alphaValue = 0
                if !reduced {
                    panel.animator().setFrameOrigin(endOrigin)
                }
            }, completionHandler: { [weak self] in
                guard let self, self.generation == token else { return }
                self.panel?.orderOut(nil)
            })
        }
        dismissWork = work
        let stayDuration = max(Self.fadeInDuration, totalRevealDuration) + Self.holdDuration
        DispatchQueue.main.asyncAfter(deadline: .now() + stayDuration, execute: work)
    }

    func hide() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.hide() }
            return
        }
        generation &+= 1
        revealTimer?.invalidate()
        revealTimer = nil
        dismissWork?.cancel()
        dismissWork = nil
        panel?.orderOut(nil)
    }

    /// Subtle ink & hairline temperature per effort tier while staying strictly monochrome-minimal.
    private static func palette(for label: String) -> (ink: NSColor, border: NSColor) {
        let lower = label.lowercased()
        if lower.contains("ultra") && !lower.contains("fast") || lower == "max" || lower.contains("extra") || lower == "xhigh" {
            // Whisper of warm champagne gold for top reasoning tiers
            return (
                NSColor(calibratedRed: 0.96, green: 0.89, blue: 0.72, alpha: 0.96),
                NSColor(calibratedRed: 0.96, green: 0.89, blue: 0.72, alpha: 0.26)
            )
        }
        if lower == "high" {
            return (
                NSColor(calibratedWhite: 0.98, alpha: 0.96),
                NSColor.white.withAlphaComponent(0.18)
            )
        }
        if lower == "low" || lower == "minimal" || lower.contains("fast") {
            return (
                NSColor(calibratedWhite: 0.86, alpha: 0.92),
                NSColor.white.withAlphaComponent(0.12)
            )
        }
        // Default / Medium
        return (
            NSColor(calibratedRed: 0.95, green: 0.94, blue: 0.92, alpha: 0.94),
            NSColor.white.withAlphaComponent(0.14)
        )
    }

    private func ensurePanel() -> EffortTagPanel {
        if let panel { return panel }
        let panel = EffortTagPanel(
            contentRect: NSRect(x: 0, y: 0, width: 64, height: Self.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        surface.wantsLayer = true
        panel.contentView = surface
        self.panel = panel
        return panel
    }

    /// Resolve a screen-space bottom-left origin just above the text caret, falling back to
    /// the focused input's top-right edge and finally the mouse pointer.
    private static func anchorOrigin(for size: NSSize, caret: NSRect?, field: NSRect?) -> NSPoint {
        if let caret {
            let preferred = NSPoint(x: caret.maxX + 6, y: caret.maxY + 8)
            return clamped(preferred, size: size)
        }
        if let field {
            let preferred = NSPoint(x: field.maxX - size.width - 8, y: field.maxY + 8)
            return clamped(preferred, size: size)
        }
        let mouse = NSEvent.mouseLocation
        return clamped(NSPoint(x: mouse.x - size.width / 2, y: mouse.y + 16), size: size)
    }

    private static func clamped(_ origin: NSPoint, size: NSSize) -> NSPoint {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(origin) })
            ?? NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return origin }
        let margin: CGFloat = 10
        let x = min(max(origin.x, visible.minX + margin), visible.maxX - size.width - margin)
        let y = min(max(origin.y, visible.minY + margin), visible.maxY - size.height - margin)
        return NSPoint(x: floor(x), y: floor(y))
    }

    private static func focusedElement() -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &ref) == .success,
              let ref,
              CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    private static func focusedCaretRectInAppKit(primaryHeight: CGFloat) -> NSRect? {
        guard let element = focusedElement() else { return nil }
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeValue = rangeRef else { return nil }
        var boundsRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeValue,
            &boundsRef
        ) == .success, let boundsValue = boundsRef,
        CFGetTypeID(boundsValue) == AXValueGetTypeID() else { return nil }
        var cgRect = CGRect.zero
        guard AXValueGetValue(boundsValue as! AXValue, .cgRect, &cgRect),
              cgRect.origin.x.isFinite, cgRect.origin.y.isFinite,
              cgRect.height > 0, cgRect.height < 200 else { return nil }
        return NSRect(
            x: cgRect.origin.x,
            y: primaryHeight - cgRect.origin.y - cgRect.height,
            width: max(1, cgRect.width),
            height: cgRect.height
        )
    }

    private static func focusedElementRectInAppKit(primaryHeight: CGFloat) -> NSRect? {
        guard let element = focusedElement() else { return nil }
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(), CFGetTypeID(sizeVal) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz),
              sz.width >= 40, sz.height >= 16, sz.width < 2600, sz.height < 1400 else { return nil }
        return NSRect(
            x: pt.x,
            y: primaryHeight - pt.y - sz.height,
            width: sz.width,
            height: sz.height
        )
    }
}
