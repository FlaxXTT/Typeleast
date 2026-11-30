import AppKit
import ApplicationServices
import QuartzCore

// EffortCaretTag.swift - Option A: refined obsidian serif micro-tag floating just above
// the text caret (or focused input's top-right edge) right after paste completes.
//
// Focus & input safety:
//   * Borderless .nonactivatingPanel with canBecomeKey == false, canBecomeMain == false,
//     and ignoresMouseEvents == true, so it never steals focus or intercepts typing/clicks.

private final class EffortTagPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class EffortPillSurface: NSView {
    var fillColor: NSColor = NSColor(calibratedRed: 0.08, green: 0.08, blue: 0.09, alpha: 0.90)
    var borderColor: NSColor = NSColor.white.withAlphaComponent(0.14)
    var attributedLabel: NSAttributedString = NSAttributedString()

    override var isOpaque: Bool { false }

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
        let x = floor((bounds.width - textSize.width) / 2)
        // Slight +0.5pt optical lift so BigCaslon / Georgia serif cap-height sits visually centered.
        let y = floor((bounds.height - textSize.height) / 2) + 0.5
        attributedLabel.draw(at: NSPoint(x: x, y: y))
    }
}

final class EffortCaretTag {
    static let shared = EffortCaretTag()

    private static let height: CGFloat = 22
    private static let horizontalPadding: CGFloat = 11
    private static let holdDuration: TimeInterval = 1.55
    private static let fadeInDuration: TimeInterval = 0.22
    private static let fadeOutDuration: TimeInterval = 0.28
    private static let serifFont: NSFont = NSFont(name: "BigCaslon-Medium", size: 12)
        ?? NSFont(name: "Georgia", size: 11.5)
        ?? NSFont(name: "Times New Roman", size: 11.5)
        ?? NSFont.systemFont(ofSize: 11.5, weight: .medium)

    private var panel: EffortTagPanel?
    private let surface = EffortPillSurface()
    private var dismissWork: DispatchWorkItem?
    private var generation: UInt64 = 0

    private init() {}

    func show(_ label: String) {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.show(trimmed) }
            return
        }
        generation &+= 1
        let token = generation
        dismissWork?.cancel()
        dismissWork = nil

        let panel = ensurePanel()
        let (ink, border) = Self.palette(for: trimmed)
        let attributed = NSAttributedString(string: trimmed, attributes: [
            .font: Self.serifFont,
            .foregroundColor: ink,
            .kern: 0.35,
        ])
        surface.attributedLabel = attributed
        surface.borderColor = border

        let textWidth = ceil(attributed.size().width)
        let size = NSSize(width: max(50, textWidth + Self.horizontalPadding * 2), height: Self.height)
        let targetOrigin = Self.anchorOrigin(for: size)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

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

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, let panel = self.panel else { return }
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
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fadeInDuration + Self.holdDuration, execute: work)
    }

    func hide() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.hide() }
            return
        }
        generation &+= 1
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
    private static func anchorOrigin(for size: NSSize) -> NSPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 900
        if let caret = focusedCaretRectInAppKit(primaryHeight: primaryHeight) {
            let preferred = NSPoint(x: caret.maxX + 6, y: caret.maxY + 8)
            return clamped(preferred, size: size)
        }
        if let field = focusedElementRectInAppKit(primaryHeight: primaryHeight) {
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
              let ref else { return nil }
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
