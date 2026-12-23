import AppKit
import SwiftUI

// IdleBar.swift - the resting voice bar ("Show voice bar on desktop").
//
// A small charcoal capsule at the bottom centre of the screen. Hovering widens it and
// shows the shortcut; clicking it starts a dictation. Like the recording pill it is a
// non-activating panel: it never takes focus from the app being typed into, so a
// click on it still pastes into the field that had the cursor.

final class IdleBarView: NSView {
    var onClick: (() -> Void)?
    var hint = L10n.text("按 fn 听写")
    var countdown: String? {
        didSet {
            if oldValue != countdown {
                updateTrackingAreas()
                needsDisplay = true
            }
        }
    }
    private(set) var hovering = false
    private var expansion: CGFloat = 0
    private var opacityProgress: CGFloat = 0
    private var tracking: NSTrackingArea?
    private var displayLink: CADisplayLink?
    private var animationTimer: Timer?
    private var animInitialExpansion: CGFloat = 0
    private var animInitialOpacity: CGFloat = 0
    private var animTarget: CGFloat = 0
    private var animBegan: TimeInterval = 0
    private var delayedExit: DispatchWorkItem?
    static let bottomPadding: CGFloat = 6

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        appearance = VoiceBarPalette.appearance
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        appearance = VoiceBarPalette.appearance
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }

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
        needsDisplay = true
    }

    deinit {
        stopAnimation()
        delayedExit?.cancel()
    }

    private func capsuleRect(for progress: CGFloat) -> NSRect {
        let compact = IdleBarPanel.restingSize
        let expanded = IdleBarPanel.expandedSize
        let targetWidth = expanded.width + (countdown != nil ? 40 : 0)
        let width = compact.width + (targetWidth - compact.width) * progress
        let height = compact.height + (expanded.height - compact.height) * progress
        return NSRect(x: bounds.midX - width / 2, y: Self.bottomPadding, width: width, height: height)
    }

    private var currentCapsuleRect: NSRect { capsuleRect(for: expansion) }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return currentCapsuleRect.insetBy(dx: -3, dy: -3).contains(local) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        // Track the resting pill when collapsed, or the full expanded capsule while hovering
        // so moving across the expanded bar never causes flicker, and empty margin stays inert.
        let tracked = capsuleRect(for: hovering ? 1 : 0).insetBy(dx: -4, dy: -4)
        let area = NSTrackingArea(rect: tracked, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        delayedExit?.cancel()
        delayedExit = nil
        setHover(true)
    }

    override func mouseExited(with event: NSEvent) {
        delayedExit?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let window = self.window else { return }
            self.delayedExit = nil
            let screenRect = window.convertToScreen(self.convert(self.currentCapsuleRect.insetBy(dx: -4, dy: -4), to: nil))
            guard !screenRect.contains(NSEvent.mouseLocation) else { return }
            self.setHover(false)
        }
        delayedExit = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard currentCapsuleRect.insetBy(dx: -3, dy: -3).contains(local) else { return }
        onClick?()
    }

    func reset() {
        stopAnimation()
        delayedExit?.cancel()
        delayedExit = nil
        hovering = false
        opacityProgress = 0
        expansion = 0
        updateTrackingAreas()
        needsDisplay = true
    }

    private func stopAnimation() {
        displayLink?.invalidate()
        displayLink = nil
        animationTimer?.invalidate()
        animationTimer = nil
    }

    @objc private func stepAnimation(_ sender: Any?) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            expansion = animTarget
            opacityProgress = animTarget
            stopAnimation()
            needsDisplay = true
            return
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - animBegan
        let shape = VoiceBarGeometry.shapeProgress(elapsed / VoiceBarGeometry.shapeDuration)
        let opacity = min(1, elapsed / VoiceBarGeometry.opacityDuration)
        let easedOpacity = VoiceBarGeometry.opacityProgress(opacity)
        opacityProgress = animInitialOpacity + (animTarget - animInitialOpacity) * CGFloat(easedOpacity)
        expansion = min(1, max(0, animInitialExpansion + (animTarget - animInitialExpansion) * CGFloat(shape)))
        needsDisplay = true
        if opacity >= 1 && elapsed >= VoiceBarGeometry.shapeDuration {
            expansion = animTarget
            opacityProgress = animTarget
            stopAnimation()
        }
    }

    private func setHover(_ value: Bool) {
        guard hovering != value else { return }
        hovering = value
        updateTrackingAreas()
        stopAnimation()
        let target: CGFloat = value ? 1 : 0
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            opacityProgress = target
            expansion = target
            needsDisplay = true
            return
        }
        animInitialExpansion = expansion
        animInitialOpacity = opacityProgress
        animTarget = target
        animBegan = ProcessInfo.processInfo.systemUptime
        if window != nil {
            let link = displayLink(target: self, selector: #selector(stepAnimation(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else {
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                self?.stepAnimation(nil)
            }
            animationTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = max(1, window?.backingScaleFactor ?? layer?.contentsScale ?? 2)
        let pixel = 1 / scale
        let capsule = currentCapsuleRect
        let rect = capsule.insetBy(dx: pixel / 2, dy: pixel / 2)
        context.clear(bounds)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        let radius = min(VoiceBarGeometry.radius, min(rect.width, rect.height) / 2)
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.saveGState()
        if expansion > 0.01 {
            context.setShadow(offset: CGSize(width: 0, height: -2), blur: 6 * expansion,
                              color: NSColor.black.withAlphaComponent(0.28 * expansion).cgColor)
        }
        context.setAlpha(0.5 + opacityProgress * 0.5)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { context.endTransparencyLayer(); context.restoreGState() }
        NSColor(calibratedWhite: (128.0 / 255) * (1 - expansion), alpha: 1).setFill()
        VoiceBarPalette.edge.setStroke()
        context.setLineWidth(1)
        context.addPath(path)
        context.drawPath(using: .fillStroke)

        guard expansion > 0 else { return }
        let heights: [CGFloat] = [4, 7, 11, 15, 18, 18, 15, 11, 7, 4]
        for i in heights.indices {
            let height = 2 + (heights[i] - 2) * expansion
            let centre = countdown != nil ? capsule.minX + VoiceBarGeometry.hover.width / 2 : capsule.midX
            let x = centre - VoiceBarGeometry.waveform.width / 2 + CGFloat(i) * 4
            VoiceBarPalette.ink.withAlphaComponent(opacityProgress).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: capsule.midY - height / 2, width: 2, height: height),
                         xRadius: 1, yRadius: 1).fill()
        }
        if let countdown, capsule.width >= 100 {
            (countdown as NSString).draw(in: NSRect(x: capsule.maxX - 38, y: capsule.midY - 7, width: 32, height: 14),
                                        withAttributes: [.font: InterfaceTypography.localizedAppKit(10, weight: .medium),
                                                         .foregroundColor: VoiceBarPalette.ink.withAlphaComponent(opacityProgress)])
        }
    }
}

final class IdleBarPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    static let restingSize = VoiceBarGeometry.idle
    static let expandedSize = VoiceBarGeometry.hover
    /// Fixed transparent canvas covering the largest expanded + countdown + shadow size,
    /// so hover morphs never resize the backing NSWindow or reallocate its GPU surface.
    static let canvasSize = NSSize(width: expandedSize.width + 56, height: expandedSize.height + 16)
}

final class IdleBar {
    var onClick: (() -> Void)?
    var countdown: String? { didSet { view?.countdown = countdown } }
    private var panel: IdleBarPanel?
    private var view: IdleBarView?
    private var screenObserver: NSObjectProtocol?

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    var hint: String = L10n.text("按 fn 听写") {
        didSet { view?.hint = hint; view?.toolTip = hint; view?.needsDisplay = true }
    }

    func show() {
        if panel == nil { build() }
        position()
        panel?.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
        view?.reset()
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    private func build() {
        let rect = NSRect(origin: .zero, size: IdleBarPanel.canvasSize)
        let p = IdleBarPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let v = IdleBarView(frame: rect)
        v.wantsLayer = true
        v.hint = hint
        v.countdown = countdown
        v.toolTip = hint
        v.onClick = { [weak self] in self?.onClick?() }
        p.appearance = VoiceBarPalette.appearance
        p.contentView = v
        p.isFloatingPanel = true
        p.becomesKeyOnlyIfNeeded = true
        p.level = .statusBar
        // No .fullScreenAuxiliary: the resting bar must not sit on top of full-screen
        // video, slides or games. (The recording pill does show there: dictating into
        // a full-screen app is deliberate.)
        p.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .stationary]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovable = false
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.animationBehavior = .none
        panel = p
        view = v
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            self?.position()
        }
    }

    /// Bottom centre of whichever screen currently holds the mouse (falling back to main).
    private func position() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let p = panel, let screen else { return }
        let visible = screen.visibleFrame
        let size = p.frame.size
        p.setFrameOrigin(NSPoint(x: (visible.midX - size.width / 2).rounded(),
                                 y: (visible.minY + 24 - IdleBarView.bottomPadding).rounded()))
    }
}
