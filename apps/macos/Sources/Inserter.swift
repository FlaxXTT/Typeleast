import AppKit
import Carbon.HIToolbox

// Temporary paste and explicit clipboard actions.

private struct ClipboardSnapshot {
    let items: [[(NSPasteboard.PasteboardType, Data)]]
}

enum PasteResult {
    case pasted
    /// Text was sent, but the target did not acknowledge that it inserted it.
    case unverified
    case secureInput
    case accessibilityRequired
    case eventFailed

    var ok: Bool { self == .pasted || self == .unverified }

    var message: String {
        switch self {
        case .pasted: return L10n.text("已写入")
        case .unverified: return L10n.text("已发送文字，请确认是否写入。")
        case .secureInput: return L10n.text("安全输入已开启，未写入。")
        case .accessibilityRequired: return L10n.text("请允许辅助功能后再写入。")
        case .eventFailed: return L10n.text("无法写入当前输入框。")
        }
    }
}

final class Inserter {
    static let shared = Inserter()

    private static let temporaryPasteType = NSPasteboard.PasteboardType("com.dsh.voice.temporary-paste")
    private let pasteboard: NSPasteboard
    private var temporaryPaste: (id: UUID, text: String, original: ClipboardSnapshot)?
    private var selectionCopyInProgress = false

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    // MARK: clipboard

    private func snapshot() -> ClipboardSnapshot {
        let items = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            }
        }
        return ClipboardSnapshot(items: items)
    }

    @discardableResult
    func setString(_ text: String) -> Int {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        return pasteboard.changeCount
    }

    /// A numbered or bulleted list starts on its own line: when the cursor follows other text on
    /// the same line (or what precedes it could not be read), a line break goes first.
    static func separatingList(_ text: String, before: String?) -> String {
        guard text.range(of: #"^\s*(\d{1,3}[.、．)）](?!\d)|[-*•]\s)\s*\S"#, options: .regularExpression) != nil else { return text }
        if let before {
            let line = before.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
            if line.trimmingCharacters(in: .whitespaces).isEmpty { return text }
        }
        return "\n" + text
    }

    private func restore(_ snap: ClipboardSnapshot) {
        pasteboard.clearContents()
        guard !snap.items.isEmpty else { return }
        var restored: [NSPasteboardItem] = []
        for data in snap.items {
            let item = NSPasteboardItem()
            for (type, value) in data { item.setData(value, forType: type) }
            restored.append(item)
        }
        pasteboard.writeObjects(restored)
    }

    // MARK: paste

    static func isSecureInputEnabled() -> Bool { IsSecureEventInputEnabled() }
    static func isAccessibilityTrusted() -> Bool { AXIsProcessTrusted() }
    static var pasteModifiersReleased: Bool {
        let held: CGEventFlags = [.maskAlternate, .maskShift, .maskControl, .maskCommand, .maskSecondaryFn]
        return CGEventSource.flagsState(.combinedSessionState).intersection(held).isEmpty
    }

    /// Browsers whose web text fields Accessibility cannot read. They copy nothing when nothing
    /// is selected (unlike editors such as VS Code, which copy the whole line), so a ⌘C there
    /// reads exactly the selection.
    static let copySelectionApps = ["com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser",
                                    "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
                                    "org.mozilla.firefox"]

    static func readsSelectionByCopy(_ bundleId: String) -> Bool {
        copySelectionApps.contains { bundleId == $0 || bundleId.hasPrefix($0 + ".") }
    }

    /// The frontmost app's selection, read with a synthesised ⌘C once ⌥ ⇧ ⌃ are let go (so the
    /// app does not see ⌥⌘C); the clipboard is put back. nil when nothing was copied.
    func copySelection(whileFrontmost pid: pid_t? = nil, completion: @escaping (String?) -> Void) {
        let held: CGEventFlags = [.maskAlternate, .maskShift, .maskControl, .maskCommand]
        func waitForRelease(_ tries: Int) {
            let canUseClipboard = !ownsTemporaryPaste && !selectionCopyInProgress
            if canUseClipboard && (CGEventSource.flagsState(.combinedSessionState).intersection(held).isEmpty || tries == 0) {
                copy()
            } else if tries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { waitForRelease(tries - 1) }
            } else {
                completion(nil)
            }
        }
        func copy() {
            if let pid, NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                completion(nil)
                return
            }
            let snap = snapshot()
            let before = pasteboard.changeCount
            guard !Inserter.isSecureInputEnabled(), postCommand(0x08) else { completion(nil); return } // kVK_ANSI_C
            selectionCopyInProgress = true
            func check(_ tries: Int) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    if self.pasteboard.changeCount != before {
                        let text = self.pasteboard.string(forType: .string)
                        self.restore(snap)
                        self.selectionCopyInProgress = false
                        completion(text)
                    } else if tries > 0 {
                        check(tries - 1)
                    } else {
                        self.selectionCopyInProgress = false
                        completion(nil)
                    }
                }
            }
            check(8)
        }
        waitForRelease(40)
    }

    private func postCommand(_ key: CGKeyCode) -> Bool {
        guard let src = CGEventSource(stateID: .combinedSessionState) else { return false }
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: false) else {
            return false
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    /// Temporarily stage plain text for the target application's normal Paste action.
    func insert(_ text: String, into app: NSRunningApplication, canPost: () -> Bool) -> PasteResult {
        guard !Self.isSecureInputEnabled() else { return .secureInput }
        guard Self.isAccessibilityTrusted(), CGPreflightPostEventAccess() else { return .accessibilityRequired }
        guard !text.isEmpty, canPost() else { return .eventFailed }

        guard let id = beginTemporaryPaste(text) else { return .eventFailed }
        guard canPost(), NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              !Self.isSecureInputEnabled(), postCommand(CGKeyCode(kVK_ANSI_V)) else {
            finishTemporaryPaste(id)
            return .eventFailed
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            self.finishTemporaryPaste(id)
        }
        return .unverified
    }

    func beginTemporaryPaste(_ text: String) -> UUID? {
        // Neither synthetic copy nor another paste may snapshot a staged item.
        guard !selectionCopyInProgress, !ownsTemporaryPaste else { return nil }
        let before = pasteboard.changeCount
        let original = snapshot()
        let id = UUID()
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string),
              item.setString(id.uuidString, forType: Self.temporaryPasteType),
              pasteboard.changeCount == before else { return nil }
        let cleared = pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else {
            if pasteboard.changeCount == cleared { restore(original) }
            return nil
        }
        temporaryPaste = (id, text, original)
        return id
    }

    private var ownsTemporaryPaste: Bool {
        guard let temporaryPaste, let items = pasteboard.pasteboardItems,
              items.count == 1, let item = items.first else { return false }
        return item.string(forType: Self.temporaryPasteType) == temporaryPaste.id.uuidString
            && item.string(forType: .string) == temporaryPaste.text
    }

    func finishTemporaryPaste(_ id: UUID? = nil) {
        guard let pending = temporaryPaste, id == nil || pending.id == id else { return }
        if ownsTemporaryPaste { restore(pending.original) }
        temporaryPaste = nil
    }

    /// Ask macOS to prompt for the Accessibility grant.
    ///
    /// Only the system can grant this: TCC records the decision and a user must
    /// flip the switch. Passing the prompt option makes macOS show its own
    /// "open System Settings" dialog, which is the only reliable re-entry point
    /// after a denial (once denied, an app cannot re-prompt silently).
    @discardableResult
    static func requestAccessibilityPrompt() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Reset this app's Accessibility decision so the system will offer it again.
    ///
    /// Needed because a denial is otherwise sticky: `tccutil reset` clears the
    /// record and the next permission check is treated as a first request.
    @discardableResult
    static func resetAccessibilityDecision() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "Accessibility", Bundle.main.bundleIdentifier ?? "com.dsh.voice"]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    static func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        if let u = url { NSWorkspace.shared.open(u) }
    }

    static func openMicrophoneSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        if let u = url { NSWorkspace.shared.open(u) }
    }
}
