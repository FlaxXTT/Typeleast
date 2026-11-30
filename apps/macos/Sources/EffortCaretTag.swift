import AppKit
import ApplicationServices
import QuartzCore

// EffortCaretTag.swift - Option A: unobtrusive frosted serif micro-tag floating just above
// the text caret (or focused input's top-right edge) right after paste completes.
//
// Focus & input safety:
//   * Borderless .nonactivatingPanel with canBecomeKey == false, canBecomeMain == false,
//     and ignoresMouseEvents == true, so it never steals focus or intercepts typing/clicks.

private final class EffortTagPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class EffortCaretTag {
    static let shared = EffortCaretTag()

    private static let height: CGFloat = 24
    private static let horizontalPadding: CGFloat = 11
    private static let holdDuration: TimeInterval = 1.65
    private static let fadeInDuration: TimeInterval = 0.22
    private static let fadeOutDuration: TimeInterval = 0.30
    private static let serifFont: NSFont = NSFont(name: "BigCaslon-Medium", size: 12)
        ?? NSFont(name: "Georgia", size: 11.5)
        ?? NSFont(name: "Times New Roman", size: 11.5)
        ?? NSFont.systemFont(ofSize: 12, weight: .medium)

    private var panel: EffortTagPanel?
    private let labelField = NSTextField(labelWithString: "")
    private let backdrop = NSVisualEffectView()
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
        labelField.stringValue = trimmed
        labelField.sizeToFit()
        let fitted = labelField.fittingSize
        let labelWidth = ceil(max(fitted.width, (trimmed as NSString).size(withAttributes: [.font: Self.serifFont]).width + 8))
        let labelHeight = ceil(max(fitted.height, Self.serifFont.ascender - Self.serifFont.descender + 2))
        let size = NSSize(width: max(56, labelWidth + Self.horizontalPadding * 2), height: Self.height)
        let targetOrigin = Self.anchorOrigin(for: size)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        backdrop.frame = NSRect(origin: .zero, size: size)
        backdrop.layer?.cornerRadius = size.height / 2
        labelField.frame = NSRect(
            x: floor((size.width - labelWidth) / 2),
            y: floor((size.height - labelHeight) / 2),
            width: labelWidth,
            height: labelHeight
        )

        let startOrigin = reduced ? targetOrigin : NSPoint(x: targetOrigin.x, y: targetOrigin.y - 6)
        panel.setFrame(NSRect(origin: startOrigin, size: size), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduced ? 0.12 : Self.fadeInDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            if !reduced {
                panel.animator().setFrameOrigin(targetOrigin)
            }
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, let panel = self.panel else { return }
            let endOrigin = reduced ? targetOrigin : NSPoint(x: targetOrigin.x, y: targetOrigin.y + 4)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = reduced ? 0.14 : Self.fadeOutDuration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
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

    private func ensurePanel() -> EffortTagPanel {
        if let panel { return panel }
        let panel = EffortTagPanel(
            contentRect: NSRect(x: 0, y: 0, width: 72, height: Self.height),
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

        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.masksToBounds = true
        backdrop.layer?.cornerRadius = Self.height / 2
        backdrop.layer?.borderWidth = 1
        backdrop.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor

        labelField.font = Self.serifFont
        labelField.textColor = NSColor.labelColor.withAlphaComponent(0.92)
        labelField.alignment = .center
        labelField.lineBreakMode = .byClipping
        labelField.maximumNumberOfLines = 1
        labelField.usesSingleLineMode = true
        labelField.isEditable = false
        labelField.isSelectable = false
        labelField.drawsBackground = false
        labelField.isBezeled = false

        backdrop.addSubview(labelField)
        panel.contentView = backdrop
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
