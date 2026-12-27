import Foundation
import Darwin
import AVFoundation
import AppKit
import SwiftUI

KeychainStore.stub = [:]
L10n.language = "zh-Hans"
setbuf(stdout, nil)

// Isolated signed fixture used by the integrity regression below. No app startup.
if CommandLine.arguments.contains("--integrity-probe") {
    print(SelfIntegrity.problem() == nil ? "ready" : "invalid")
    _ = readLine()
    exit(SelfIntegrity.problem() == nil ? 0 : 1)
}

// main.swift (Tests) - unit/acceptance proofs for ServiceClient against the local service's contract.

var passed = 0
var failed = 0

func check(_ name: String, _ cond: Bool, _ detail: String = "") {
    if cond {
        passed += 1
        print("PASS " + name)
    } else {
        failed += 1
        print("FAIL " + name + (detail.isEmpty ? "" : " :: " + detail))
    }
}

func checkEq<T: Equatable>(_ name: String, _ got: T, _ want: T) {
    check(name, got == want, "got=" + String(describing: got) + " want=" + String(describing: want))
}

if let index = CommandLine.arguments.firstIndex(of: "--settings-scroll-check"), CommandLine.arguments.count > index + 1 {
    let output = CommandLine.arguments[index + 1]
    guard output.hasPrefix("/private/tmp/"), let home = ProcessInfo.processInfo.environment["TYPELEAST_HOME"], home.hasPrefix("/private/tmp/"), Bundle.main.bundleIdentifier != "com.dsh.voice" else { exit(2) }
    try settingsScrollTests(output: output)
    print("SETTINGS SCROLL: \(passed) passed, \(failed) failed")
    exit(failed == 0 ? 0 : 1)
}

// Run with an isolated state directory. Deliver pointer events to a real hosted
// heatmap and check that it paints and clears the tooltip.
if let index = CommandLine.arguments.firstIndex(of: "--cadence-hover-check"), CommandLine.arguments.count > index + 1 {
    let output = URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
    guard output.path.hasPrefix("/private/tmp/"), let home = ProcessInfo.processInfo.environment["TYPELEAST_HOME"],
          home.hasPrefix("/private/tmp/"), Bundle.main.bundleIdentifier != "com.dsh.voice" else { exit(2) }
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let today = Date()
    let calendar = Calendar(identifier: .gregorian)
    let key = ActivityLog(defaults: .standard, calendar: calendar).dayKey(today)
    let activity = ActivityDay(dictations: 30, words: 1_800, latinWords: 120)
    UserDefaults.standard.register(defaults: ["voice.activity.v1": try JSONEncoder().encode([key: activity])])

    let dark = CommandLine.arguments.contains("--dark")
    let app = NSApplication.shared
    app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let model = AppModel()
    let pointer = WindowHoverPointer()
    let view = NSHostingView(rootView: HomePage().environmentObject(model)
        .modifier(WindowHoverEffects(enabled: true, pointer: pointer))
        .environment(\.appearsActive, true)
        .environment(\.colorScheme, dark ? .dark : .light))
    let frame = NSRect(x: 0, y: 0, width: 734, height: 656)
    let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = view
    view.frame = frame
    func trackingView(in view: NSView) -> ActivityHoverView? {
        (view as? ActivityHoverView) ?? view.subviews.lazy.compactMap { trackingView(in: $0) }.first
    }
    func render() throws -> Data {
        RunLoop.current.run(until: Date().addingTimeInterval(0.19))
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let image = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return image
    }
    let range = ActivityRange(endingOn: today, calendar: calendar)
    view.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(HeatmapMotion.finishTime(columns: range.weekCount) + 0.2))
    let before = try render()
    try before.write(to: output.appendingPathComponent("home.png"))
    guard let tracking = trackingView(in: view), tracking.bounds.width > 0 else { exit(3) }
    let cellSize = (tracking.bounds.width + 3) / CGFloat(range.weekCount) - 3
    let rowStep = (tracking.bounds.height - cellSize) / 6
    let row = calendar.component(.weekday, from: today) - 1
    let point = tracking.convert(CGPoint(x: tracking.bounds.maxX - cellSize / 2, y: CGFloat(row) * rowStep + cellSize / 2), to: nil)
    let localPoint = view.convert(point, from: nil)
    guard let bitmap = NSBitmapImageRep(data: before) else { exit(4) }
    let x = Int(localPoint.x / view.bounds.width * CGFloat(bitmap.pixelsWide))
    let y = Int((view.isFlipped ? localPoint.y : view.bounds.height - localPoint.y)
                / view.bounds.height * CGFloat(bitmap.pixelsHigh))
    let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
    // Compare the sampled day to the current palette, including its empty-day shades.
    let swatches = Theme.heatEmptyShades + Theme.heat
    var nearest: Int?
    app.appearance?.performAsCurrentDrawingAppearance {
        guard let color else { return }
        func distance(_ swatch: Color) -> CGFloat {
            guard let rgb = NSColor(swatch).usingColorSpace(.sRGB) else { return .infinity }
            return pow(rgb.redComponent - color.redComponent, 2)
                + pow(rgb.greenComponent - color.greenComponent, 2)
                + pow(rgb.blueComponent - color.blueComponent, 2)
        }
        nearest = swatches.indices.min { distance(swatches[$0]) < distance(swatches[$1]) }
    }
    check("the day under the pointer is painted at its own position", nearest == swatches.indices.last,
          "pixel=\(x),\(y) color=\(String(describing: color)), nearest=\(String(describing: nearest))")
    let movement = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
    tracking.mouseMoved(with: movement)
    let hovered = try render()
    try hovered.write(to: output.appendingPathComponent("cadence-hover.png"))
    check("moving over a Cadence date paints the tooltip", hovered != before)
    tracking.mouseExited(with: movement)
    checkEq("leaving the grid restores the normal image", try render(), before)

    let emptyPoint = tracking.convert(CGPoint(x: tracking.bounds.maxX - cellSize / 2 - (cellSize + 3),
                                              y: CGFloat(row) * rowStep + cellSize / 2), to: nil)
    let emptyMove = NSEvent.mouseEvent(with: .mouseMoved, location: emptyPoint, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 0, pressure: 0)!
    tracking.mouseMoved(with: emptyMove)
    let firstIdleHover = try render()
    try firstIdleHover.write(to: output.appendingPathComponent("cadence-idle-first.png"))
    check("moving over an idle day paints a tooltip", firstIdleHover != before)
    tracking.mouseMoved(with: emptyMove)
    checkEq("moving within the same idle cell keeps its word", try render(), firstIdleHover)
    tracking.mouseExited(with: emptyMove)
    tracking.mouseEntered(with: emptyMove)
    let nextIdleHover = try render()
    try nextIdleHover.write(to: output.appendingPathComponent("cadence-idle-next.png"))
    check("re-entering an idle cell draws a different word", nextIdleHover != firstIdleHover)
    tracking.mouseExited(with: emptyMove)
    checkEq("leaving an idle cell restores its appearance", try render(), before)

    let control = UUID()
    pointer.control(control, hovering: true)
    pointer.move(to: CGPoint(x: 702, y: 28))
    let spotlight = try render()
    check("a soft spotlight appears only in dark mode", (spotlight != before) == dark)
    pointer.clear()
    checkEq("clearing the pointer removes the window effect", try render(), before)

    pointer.move(to: CGPoint(x: 29, y: 113))
    let tilted = try render()
    check("the metric card responds to the pointer", tilted != before)
    pointer.control(control, hovering: true)
    let level = try render()
    check("a control takes priority over card tilt", tilted != level)
    if !dark { checkEq("light mode card returns to its original shape over a control", level, before) }
    pointer.clear()
    window.orderOut(nil)
    exit(failed == 0 ? 0 : 1)
}

// Isolated visual regression fixture. It never loads the daily history or opens a service.
if let index = CommandLine.arguments.firstIndex(of:"--unified-ui-render"), CommandLine.arguments.count > index+1 {
    let output = CommandLine.arguments[index+1]
    guard output.hasPrefix("/private/tmp/"), let home = ProcessInfo.processInfo.environment["TYPELEAST_HOME"], home.hasPrefix("/private/tmp/"), Bundle.main.bundleIdentifier != "com.dsh.voice" else { exit(2) }
    try FileManager.default.createDirectory(atPath:output,withIntermediateDirectories:true)
    let app = NSApplication.shared
    func save(_ view:NSView,_ name:String) throws {
        view.layoutSubtreeIfNeeded();RunLoop.current.run(until:Date().addingTimeInterval(0.15))
        if let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) {
            view.cacheDisplay(in:view.bounds,to:bitmap)
            try bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:output+"/"+name+".png"))
        }
    }
    for language in ["zh-Hans","en"] { for dark in [false,true] {
        L10n.language = language;app.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
        let name = language + (dark ? "-dark" : "-light")
        let model = AppModel()
        let rows = ["dictation","translation","assistant"].map { task -> LocalHistoryEntry in
            var entry=LocalHistoryEntry(id:task,ts:Date(timeIntervalSince1970:0),app:"fictional.editor",language:"zh",strength:"prompt",raw:"Fictional input",text:String(repeating:"虚构文本与 English names，预算 8000，条件必须保留。",count:3),fallback:false,inserted:false)
            entry.task=task;return entry
        }
        let history=NSHostingView(rootView:VStack(spacing:0){ForEach(rows){HistoryRow(entry:$0,compact:false)};Spacer()}.background(Theme.window).environmentObject(model).environment(\.colorScheme,dark ? .dark : .light))
        history.frame=NSRect(x:0,y:0,width:600,height:720)
        let window=NSWindow(contentRect:history.frame,styleMask:[.titled],backing:.buffered,defer:false);window.contentView=history
        try save(history,name+"-history");window.orderOut(nil)
    }}
    exit(0)
}

if let index = CommandLine.arguments.firstIndex(of: "--history-ui-render"), CommandLine.arguments.count > index + 1 {
    let output = CommandLine.arguments[index + 1]
    guard output.hasPrefix("/private/tmp/"), let home = ProcessInfo.processInfo.environment["TYPELEAST_HOME"], home.hasPrefix("/private/tmp/"), Bundle.main.bundleIdentifier != "com.dsh.voice" else { exit(2) }
    try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
    let app = NSApplication.shared
    for dark in [false, true] {
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        for width in [520, 850] {
            let model = AppModel()
            var entry = LocalHistoryEntry(id: "fixture", ts: Date(timeIntervalSince1970: 0), app: "fictional.editor", language: "zh", strength: "concise", raw: "虚构识别原文", text: String(repeating: "这是虚构的长文本，保留数字 123、条件和 English words，用来验证换行后不会遮住来源和状态。", count: 3), fallback: true, inserted: false)
            entry.task = "dictation"
            let view = NSHostingView(rootView: VStack(spacing: 0) { HistoryRow(entry: entry, compact: false); Divider(); HistoryRow(entry: entry, compact: true); Spacer() }.background(Theme.window).environmentObject(model).environment(\.colorScheme, dark ? .dark : .light))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 430), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            view.frame = NSRect(x: 0, y: 0, width: width, height: 430)
            window.layoutIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output + "/history-\(width)-\(dark ? "dark" : "light").png"))
            }
            window.orderOut(nil)
        }
    }
    exit(0)
}

// Compact recording-bar fixture. Synthetic levels only: no microphone, service,
// user credentials or global shortcuts. The reference is the same geometry at 100%.
if let index = CommandLine.arguments.firstIndex(of: "--pill-ui-render"), CommandLine.arguments.count > index + 1 {
    let output = CommandLine.arguments[index + 1]
    guard output.hasPrefix("/private/tmp/"), Bundle.main.bundleIdentifier != "com.dsh.voice" else { exit(2) }
    try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
    _ = NSApplication.shared
    for name in ["recording", "translation", "countdown", "starting", "thinking", "thinking-wave", "thinking-prompt", "result", "selection-count"] {
        var model = RecordingBarModel()
        let movingThought = name == "thinking-wave" || name == "thinking-prompt"
        model.showRecording(destination: "fixture", badge: name == "translation" ? "翻译 →EN" : "")
        for (i, level) in [Float(0), 0.15, 0.42, 0.7, 0.4, 0.22, 0.8, 0.92, 0.5, 0.3, 0.1, 0.35, 0.6].enumerated() {
            model.update(level: level, elapsed: Double(i) * 0.05 + (name == "countdown" ? 108 : 0))
        }
        if name == "starting" { model.showThinking(detail: L10n.text("正在打开麦克风…"), startingMicrophone: true) }
        if name == "thinking" || movingThought {
            model.processing(activity: name == "thinking-prompt" ? .prompt : .transcription)
        }
        if name == "result" { model.showResult("报告周四发，控制在三页以内。", warning: false) }
        if name == "selection-count" { model.showSelectionCount(RecordingBarFormat.selectionCount("你好，TypeLeast is ready! 123")) }
        let logical = NSSize(width: PillView.width(for: model, limit: 120),
                             height: model.isStartingMicrophone ? VoiceBarGeometry.starting.height : PillView.height)
        for scale in [PillView.displayScale, CGFloat(1)] {
            let size = NSSize(width: (logical.width * scale).rounded(), height: logical.height * scale)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            let view = PillView(frame: NSRect(origin: .zero, size: size))
            window.contentView = view
            view.setBoundsSize(logical)
            view.reduceMotion = !movingThought
            view.model = model
            if movingThought {
                let now = ProcessInfo.processInfo.systemUptime
                view.advance(at: now)
                if name == "thinking-wave" {
                    _ = model.beginCertification()
                    view.model = model
                }
                for step in 1...5 { view.advance(at: now + Double(step) * 0.08) }
            } else if model.phase == .recording {
                view.receiveLevel(model.level)
            } else {
                view.advance()
            }
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
            let filename = name + (scale == 1 ? "-reference.png" : "-compact.png")
            try png.write(to: URL(fileURLWithPath: output + "/" + filename))
            print("RENDER \(filename): \(size.width) × \(size.height) points")
            window.orderOut(nil)
        }
    }
    exit(0)
}

// Developer-only UI fixture. No service, microphone, global shortcuts or real Keychain access.
if let index = CommandLine.arguments.firstIndex(of: "--model-ui-render"), CommandLine.arguments.count > index + 1 {
    let output = CommandLine.arguments[index + 1]
    guard output.hasPrefix("/private/tmp/"), let home = ProcessInfo.processInfo.environment["TYPELEAST_HOME"], home.hasPrefix("/private/tmp/"), Bundle.main.bundleIdentifier != "com.dsh.voice" else { exit(2) }
    try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
    let app = NSApplication.shared
    let fixture = #"{"activeModelId":"qwen3-asr-0.6b","models":[{"id":"qwen3-asr-0.6b","name":"Qwen3-ASR-0.6B","modelBytes":990000000,"sourceUrl":"https://example.com/model","licenseUrl":"https://example.com/license","canSetLanguage":true,"installed":true,"category":"primary","precision":"int8"},{"id":"qwen3-asr-1.7b-fp16","name":"Qwen3-ASR-1.7B","modelBytes":4731171333,"sourceUrl":"https://example.com/model","licenseUrl":"https://example.com/license","canSetLanguage":true,"installed":false,"category":"primary","precision":"fp16"},{"id":"sensevoice-small","name":"SenseVoice Small","modelBytes":240000000,"sourceUrl":"https://example.com/model","licenseUrl":"https://example.com/license","canSetLanguage":true,"installed":true,"category":"other","precision":"int8","registered":false}]}"#
    for language in ["zh-Hans", "en"] {
        L10n.language = language
        for dark in [false, true] {
            app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let model = AppModel()
            model.speechCatalog = try JSONDecoder().decode(SpeechModelCatalog.self, from: Data(fixture.utf8))
            model.health = try JSONDecoder().decode(HealthResponse.self, from: Data(#"{"ok":true,"speech":{"ready":true,"phase":"ready","modelName":"Qwen3-ASR-0.6B"}}"#.utf8))
            let view = NSHostingView(rootView: ScrollView { SpeechModelOptions().padding(20) }.background(Theme.window).environmentObject(model).environment(\.colorScheme, dark ? .dark : .light))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            view.frame = NSRect(x: 0, y: 0, width: 500, height: 700)
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output + "/" + language + (dark ? "-dark.png" : "-light.png")))
            }
            window.orderOut(nil)
        }
    }
    exit(0)
}

if CommandLine.arguments.contains("--live-health") {
    let c = ServiceClient()
    if let t = ProcessInfo.processInfo.environment["TYPELEAST_TOKEN"], !t.isEmpty { c.tokenOverride = t }
    c.discoverBaseURL()
    print("LIVE PROBE -> GET " + c.baseURL.absoluteString + "/api/voice-polish/health")
    print("LIVE PROBE -> token file " + c.tokenPath + " exists=" + String(c.tokenFileExists()))
    do {
        let h = try c.healthSync()
        print("LIVE OK ok=" + String(h.ok) + " version=" + String(describing: h.version)
              + " provider=" + String(describing: h.provider) + " model=" + String(describing: h.model)
              + " speech=" + String(describing: h.speech?.summary) + " pid=" + String(describing: h.pid))
    } catch let e as ServiceError {
        print("LIVE ERROR " + e.description + " serviceUnavailable=" + String(e.serviceUnavailable))
    } catch {
        print("LIVE ERROR " + String(describing: error))
    }
    exit(0)
}

final class StubState {
    var mode = "health"
    var tokenFilePath = ""
    var oldToken = ""
    var newToken = ""
    var requestCount = 0
    var lastRequest: StubServer.Request?
    /// When set, /health answers a challenge like the real service.
    var proofKey: String?
}

let healthJSON = """
{"ok":true,"version":"1.0.0","provider":"openai","model":"gpt-4o-mini","speech":{"providerId":"whisper","ready":true,"phase":"idle"},"pid":12345}
"""

let dictateJSON = """
{"requestId":"req-1","text":"Polish done.","raw":"polish done","fallback":false,"model":"gpt-4o-mini","provider":"openai","ms":{"transcribe":120.5,"polish":80.25,"total":200.75}}
"""

let fallbackJSON = """
{"requestId":"req-2","text":"raw fallback text","raw":"raw fallback text","fallback":true,"fallbackReason":"polish_timeout","model":"gpt-4o-mini","provider":"openai","ms":{"transcribe":90,"polish":0,"total":90}}
"""

let modelCatalogJSON = #"{"activeModelId":"sensevoice-small","models":[{"id":"fun-asr-nano","name":"Fun-ASR-Nano","modelBytes":1009605061,"sourceUrl":"https://huggingface.co/example/model","licenseUrl":"https://huggingface.co/example/source","canSetLanguage":true,"installed":true}],"operation":{"modelId":"fun-asr-nano","phase":"waiting","received":100,"total":100,"error":null},"notice":null}"#

let state = StubState()
let tokenPath = NSTemporaryDirectory() + "dsh-voice-test-token.txt"
state.tokenFilePath = tokenPath
state.oldToken = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
state.newToken = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
try? state.oldToken.write(toFile: tokenPath, atomically: true, encoding: .utf8)

let server = try StubServer { req in
    state.requestCount += 1
    state.lastRequest = req
    let auth = req.header("Authorization")
    if state.mode == "auth" && req.path == "/api/voice-polish/health" {
        if auth == "Bearer " + state.oldToken {
            try? state.newToken.write(toFile: state.tokenFilePath, atomically: true, encoding: .utf8)
            return .json("{\"error\":\"token rotated\",\"code\":\"unauthorized\"}", status: 401)
        }
    }
    if req.path.hasPrefix("/api/voice-polish/health") {
        let challenge = req.header("x-typeleast-challenge")
        if let key = state.proofKey, !challenge.isEmpty, let proof = ServiceClient.proof(key: key, challenge: challenge) {
            return .json(String(healthJSON.dropLast()) + ",\"proof\":\"" + proof + "\"}")
        }
        return .json(healthJSON)
    }
    if req.path == "/api/voice-polish/models" { return .json(modelCatalogJSON) }
    if req.path.hasPrefix("/api/voice-polish/models/") { return .json("{\"ok\":true,\"phase\":\"accepted\"}", status: 202) }
    if req.path == "/api/voice-polish/polish" {
        if state.mode == "recovery-cleanup-fails" {
            return .json(#"{"error":"fixture cleanup unavailable","code":"fixture"}"#, status: 503)
        }
        if let request = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any],
           request["skipCleanup"] as? Bool == true, let text = request["text"] as? String,
           let response = try? JSONSerialization.data(withJSONObject: ["task": "dictation", "raw": text, "text": text]) {
            return .json(String(decoding: response, as: UTF8.self))
        }
        return .json(dictateJSON)
    }
    if req.path.hasPrefix("/api/voice-polish/dictate") {
        if state.mode == "recovery-cleanup-fails" {
            guard req.header("x-voice-recognition-only") == "1",
                  req.header("x-voice-speech-model") == "fixture-local" else { return .json("{}", status: 400) }
            return .json(#"{"task":"dictation","text":"Original local transcript.","raw":"Original local transcript.","recognitionLanguage":"en"}"#)
        }
        if state.mode == "slow-generation" { Thread.sleep(forTimeInterval:1) }
        if state.mode == "dictateError" {
            return .json("{\"error\":\"speech not ready\",\"code\":\"speech_not_ready\"}", status: 503)
        }
        if state.mode == "fallback" { return .json(fallbackJSON) }
        return .json(dictateJSON)
    }
    return .json("{\"error\":\"not found\",\"code\":\"not_found\"}", status: 404)
}

server.start()
print("stub server listening on " + server.baseURL.absoluteString)
check("stub server is listening", server.port != 0)

let client = ServiceClient()
client.baseURL = server.baseURL
client.tokenPath = tokenPath

// MARK: 1. health happy path

do {
    let h = try client.healthSync()
    print("health parsed -> ok=" + String(h.ok) + " version=" + String(describing: h.version)
          + " provider=" + String(describing: h.provider) + " model=" + String(describing: h.model)
          + " speech.providerId=" + String(describing: h.speech?.providerId)
          + " speech.ready=" + String(describing: h.speech?.ready)
          + " speech.phase=" + String(describing: h.speech?.phase)
          + " pid=" + String(describing: h.pid))
    checkEq("health.ok", h.ok, true)
    checkEq("health.version", h.version, "1.0.0")
    checkEq("health.provider", h.provider, "openai")
    checkEq("health.model", h.model, "gpt-4o-mini")
    checkEq("health.speech.providerId", h.speech?.providerId, "whisper")
    checkEq("health.speech.ready", h.speech?.ready, true)
    checkEq("health.speech.phase", h.speech?.phase, "idle")
    checkEq("health.pid", h.pid, 12345)
    checkEq("health.speechReady", h.speechReady, true)
    checkEq("health auth header", state.lastRequest?.header("Authorization"), "Bearer " + state.oldToken)
} catch {
    check("health happy path", false, String(describing: error))
}

// MARK: 2. service not running

do {
    let dead = ServiceClient()
    dead.baseURL = URL(string: "http://127.0.0.1:1")!
    dead.tokenPath = tokenPath
    dead.healthTimeout = 2
    _ = try dead.healthSync()
    check("health closed port throws", false, "no error thrown")
} catch let e as ServiceError {
    check("health closed port throws", true)
    checkEq("health closed port serviceUnavailable", e.serviceUnavailable, true)
} catch {
    check("health closed port throws ServiceError", false, String(describing: error))
}

// MARK: 3. 401 -> token re-read once

state.mode = "auth"
state.requestCount = 0
try? state.oldToken.write(toFile: tokenPath, atomically: true, encoding: .utf8)
do {
    let h = try client.healthSync()
    checkEq("401 retry succeeded", h.ok, true)
    checkEq("401 retry used exactly 2 requests", state.requestCount, 2)
    checkEq("401 retry sent new token", state.lastRequest?.header("Authorization"), "Bearer " + state.newToken)
} catch {
    check("401 retry succeeded", false, String(describing: error))
}
state.mode = "health"
try? state.oldToken.write(toFile: tokenPath, atomically: true, encoding: .utf8)

// MARK: WAV canonical (contract: 16 kHz mono PCM16, 44-byte header, <= 4 MiB)

let samples = Data(repeating: 0, count: 3200)   // 0.1 s of silence
let wav = Wav.wrap(pcm: samples)
print("wav -> " + Wav.describe(wav))
checkEq("wav total bytes", wav.count, 3244)
checkEq("wav RIFF magic", String(data: wav.subdata(in: 0..<4), encoding: .ascii), "RIFF")
checkEq("wav WAVE magic", String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")
check("wav is canonical 16k mono PCM16 44-byte header", Wav.isCanonical(wav))
checkEq("wav duration 0.1s", Wav.parse(wav)?.durationSeconds ?? -1, 0.1)
let maxWav = Wav.wrap(pcm: Data(repeating: 0, count: 32000 * 120))
checkEq("wav 120 s byte size", maxWav.count, 3840044)
check("120 s of 16 kHz mono PCM16 stays under the 4 MiB contract cap", maxWav.count <= Wav.maxBytes,
      "size=" + String(maxWav.count) + " cap=" + String(Wav.maxBytes))
check("400 MiB cap would allow >131 s, so the 120 s limit is the binding one", 32000 * 131 < Wav.maxBytes)

// MARK: 3b. resampling path: 48 kHz stereo float -> 16 kHz mono PCM16 (the Recorder pipeline)

do {
    let inFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false)!
    let totalFrames = 48000                                   // exactly 1.0 s
    let src = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(totalFrames))!
    src.frameLength = AVAudioFrameCount(totalFrames)
    if let ch = src.floatChannelData {
        for i in 0..<totalFrames {
            let v = Float(sin(2.0 * Double.pi * 440.0 * Double(i) / 48000.0)) * 0.5
            ch[0][i] = v
            ch[1][i] = v
        }
    }
    guard let conv = AudioConvert.makeConverter(from: inFormat), let target = AudioConvert.targetFormat() else {
        check("resampler creation", false, "AudioConvert.makeConverter returned nil")
        exit(1)
    }
    var pcm = Data()
    var offset = 0
    while offset < totalFrames {                              // feed 4096-frame taps like the real engine
        let n = min(4096, totalFrames - offset)
        let chunk = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(n))!
        chunk.frameLength = AVAudioFrameCount(n)
        if let dst = chunk.floatChannelData, let s = src.floatChannelData {
            memcpy(dst[0], UnsafeRawPointer(s[0] + offset), n * 4)
            memcpy(dst[1], UnsafeRawPointer(s[1] + offset), n * 4)
        }
        if let d = AudioConvert.convert(chunk, using: conv, to: target) { pcm.append(d) }
        offset += n
    }
    let expected = 32000                                      // 16000 Hz * 2 bytes * 1 s
    print("resample -> input 48000 frames stereo float32, output " + String(pcm.count) + " bytes (expected ~" + String(expected) + ")")
    check("resample byte count is even (16-bit samples)", pcm.count % 2 == 0)
    check("resample produces ~1 s at 16 kHz mono PCM16", abs(pcm.count - expected) < 2000,
          "bytes=" + String(pcm.count))
    let wav2 = Wav.wrap(pcm: pcm)
    print("resampled wav -> " + Wav.describe(wav2))
    check("resampled WAV is canonical 16 kHz mono PCM16 with 44-byte header", Wav.isCanonical(wav2))
    let parsed = Wav.parse(wav2)
    check("resampled WAV duration ~1.0 s", abs((parsed?.durationSeconds ?? 0) - 1.0) < 0.06,
          "dur=" + String(describing: parsed?.durationSeconds))
    var peak: Int16 = 0
    pcm.withUnsafeBytes { raw in
        let p = raw.bindMemory(to: Int16.self)
        for v in p { if abs(Int(v)) > Int(abs(peak)) { peak = v } }
    }
    check("resampled PCM16 carries real signal (peak > 8000)", abs(Int(peak)) > 8000, "peak=" + String(peak))
} catch {
    check("resample pipeline", false, String(describing: error))
}

// MARK: 4. dictate happy path

state.mode = "health"
state.requestCount = 0
do {
    let d = try client.dictateSync(wav: wav, language: "zh", appBundleId: "com.apple.TextEdit", strength: "conservative")
    print("dictate parsed -> requestId=" + String(describing: d.requestId) + " text=" + d.text
          + " raw=" + d.raw + " fallback=" + String(d.fallback)
          + " model=" + String(describing: d.model) + " provider=" + String(describing: d.provider)
          + " ms=" + String(describing: d.ms?.transcribe) + "/" + String(describing: d.ms?.polish)
          + "/" + String(describing: d.ms?.total))
    let r = state.lastRequest
    checkEq("dictate method", r?.method, "POST")
    checkEq("dictate path", r?.path, "/api/voice-polish/dictate")
    checkEq("dictate content-type", r?.header("content-type"), "audio/wav")
    checkEq("dictate x-voice-language", r?.header("x-voice-language"), "zh")
    checkEq("dictate x-voice-app", r?.header("x-voice-app"), "com.apple.TextEdit")
    checkEq("dictate x-voice-strength", r?.header("x-voice-strength"), "conservative")
    checkEq("dictate content-length", r?.header("content-length"), String(wav.count))
    check("dictate body is byte-exact WAV", r?.body == wav)
    checkEq("dictate.requestId", d.requestId, "req-1")
    checkEq("dictate.text", d.text, "Polish done.")
    checkEq("dictate.raw", d.raw, "polish done")
    checkEq("dictate.fallback", d.fallback, false)
    checkEq("dictate.model", d.model, "gpt-4o-mini")
    checkEq("dictate.provider", d.provider, "openai")
    checkEq("dictate.ms.transcribe", d.ms?.transcribe, 120.5)
    checkEq("dictate.ms.polish", d.ms?.polish, 80.25)
    checkEq("dictate.ms.total", d.ms?.total, 200.75)
} catch {
    check("dictate happy path", false, String(describing: error))
}

// MARK: 5. fallback substituted raw text

state.mode = "fallback"
do {
    let d = try client.dictateSync(wav: wav, language: "auto", appBundleId: "", strength: "prompt")
    checkEq("fallback flag", d.fallback, true)
    checkEq("fallback insertableText uses substituted text", d.insertableText, "raw fallback text")
    checkEq("fallback fallbackReason", d.fallbackReason, "polish_timeout")
    checkEq("empty x-voice-app allowed", state.lastRequest?.header("x-voice-app"), "")
} catch {
    check("fallback path", false, String(describing: error))
}

// MARK: 6. dictate error mapping

state.mode = "dictateError"
do {
    _ = try client.dictateSync(wav: wav, language: "auto", appBundleId: "", strength: "prompt")
    check("dictate 503 throws", false, "no error")
} catch let e as ServiceError {
    checkEq("dictate 503 status", e.statusCode, 503)
    if case .http(let s, let code, let msg) = e {
        checkEq("dictate 503 statusCode", s, 503)
        checkEq("dictate 503 code", code, "speech_not_ready")
        checkEq("dictate 503 message", msg, "speech not ready")
    } else {
        check("dictate 503 is ServiceError.http", false, String(describing: e))
    }
} catch {
    check("dictate 503 is ServiceError", false, String(describing: error))
}
state.mode = "health"

// A model failure is a completed local-service request, not a transport failure.
do {
    for reason in ["model-timeout", "model-error:NETWORK", "model-error:HTTP_401", "model-error:HTTP_429", "fact-review"] {
        let error = ServiceError.translationFailed(reason: reason)
        check("translation failure keeps the local service available: " + reason, !error.serviceUnavailable)
        check("translation failure does not claim service unreachable: " + reason, !error.description.contains("service unreachable"))
    }
    checkEq("translation timeout is explained", ServiceError.translationFailed(reason: "model-timeout").description,
            L10n.text("翻译模型响应超时，请稍后重试或更换模型。"))
    check("translation timeout differs from provider authorization failure",
          ServiceError.translationFailed(reason: "model-timeout").description != ServiceError.translationFailed(reason: "model-error:HTTP_401").description)
    check("actual transport failure still marks the service unavailable", ServiceError.transport("fixture connection refused").serviceUnavailable)
}

// MARK: 7. metadata rides with each dictation

do {
    let wav = Data(repeating: 1, count: 64)
    let none = ServiceClient.dictateBody(wav: wav)
    checkEq("no metadata: the body is the WAV", none.body, wav)
    checkEq("no metadata: zero bytes", none.metaBytes, 0)
    let draft = ServiceClient.dictateBody(wav: wav, baseline: "选中的提示词")
    checkEq("提示词模式's draft travels in the JSON object", (try? JSONSerialization.jsonObject(with: draft.body.prefix(draft.metaBytes))) as? [String: String], ["baseline": "选中的提示词"])
    checkEq("then the WAV", draft.body.suffix(from: draft.body.startIndex + draft.metaBytes), wav)
    _ = try client.dictateSync(wav: wav, language: "zh", appBundleId: "com.apple.TextEdit", strength: "prompt", baseline: "选中的提示词")
    checkEq("its length is in the header", state.lastRequest?.header("x-voice-meta-bytes"), String(draft.metaBytes))
} catch {
    check("metadata with dictation", false, String(describing: error))
}

// MARK: 9. missing token

do {
    let noTok = ServiceClient()
    noTok.baseURL = server.baseURL
    noTok.tokenPath = NSTemporaryDirectory() + "dsh-voice-does-not-exist"
    _ = try noTok.healthSync()
    check("missing token throws", false, "no error")
} catch let e as ServiceError {
    check("missing token throws", true)
    checkEq("missing token serviceUnavailable", e.serviceUnavailable, true)
    if case .noToken = e { check("missing token is ServiceError.noToken", true) }
    else { check("missing token is ServiceError.noToken", false, String(describing: e)) }
} catch {
    check("missing token is ServiceError", false, String(describing: error))
}

// MARK: 10. RecordingBar pill - formatting, waveform history, show/hide state machine

do {
    // elapsed time as m:ss
    checkEq("pill elapsed 0", RecordingBarFormat.elapsed(0), "0:00")
    checkEq("pill elapsed truncates 5.9", RecordingBarFormat.elapsed(5.9), "0:05")
    checkEq("pill elapsed 61", RecordingBarFormat.elapsed(61), "1:01")
    checkEq("pill elapsed 600", RecordingBarFormat.elapsed(600), "10:00")
    checkEq("pill elapsed negative", RecordingBarFormat.elapsed(-3), "0:00")
    checkEq("pill elapsed nan", RecordingBarFormat.elapsed(Double.nan), "0:00")
    checkEq("pill elapsed infinite", RecordingBarFormat.elapsed(Double.infinity), "0:00")

    // result summary
    checkEq("pill summary passes short text", RecordingBarFormat.summary("你好，世界"), "你好，世界")
    checkEq("pill summary collapses newlines", RecordingBarFormat.summary("第一行\n第二行"), "第一行 第二行")
    let longWord = String(repeating: "字", count: 60)
    checkEq("pill summary cuts to 40 chars + ellipsis",
            RecordingBarFormat.summary(longWord), String(repeating: "字", count: 40) + "…")
    checkEq("pill summary honours a custom limit", RecordingBarFormat.summary("abcdef", limit: 3), "abc…")
    checkEq("pill summary of empty text", RecordingBarFormat.summary(""), "")

    // level -> bar height mapping
    checkEq("pill clamp nan", RecordingBarFormat.clampLevel(Float.nan), 0)
    checkEq("pill clamp negative", RecordingBarFormat.clampLevel(-2), 0)
    checkEq("pill clamp above one", RecordingBarFormat.clampLevel(3), 1)
    checkEq("pill clamp inside range", RecordingBarFormat.clampLevel(0.25), 0.25)
    checkEq("pill bar floor on silence", RecordingBarFormat.barHeight(for: 0), RecordingBarFormat.silenceFloor)
    checkEq("pill bar saturates at one", RecordingBarFormat.barHeight(for: 1), 1)
    checkEq("pill bar ignores nan", RecordingBarFormat.barHeight(for: Float.nan), RecordingBarFormat.silenceFloor)
    // The user must be able to tell quiet speech from loud speech at a glance.
    let quietBar = RecordingBarFormat.barHeight(for: Recorder.loudness(rms: 0.01))   // about -40 dBFS
    let loudBar = RecordingBarFormat.barHeight(for: Recorder.loudness(rms: 0.1))     // about -20 dBFS
    check("pill bar for loud speech is at least 3x the bar for quiet speech (\(quietBar) vs \(loudBar))",
          loudBar >= quietBar * 3)
    check("pill bar for quiet speech is still visibly above silence",
          quietBar > RecordingBarFormat.silenceFloor * 1.5)
    check("pill bar for room noise stays at the silence floor",
          RecordingBarFormat.barHeight(for: Recorder.loudness(rms: 0.002)) == RecordingBarFormat.silenceFloor)
    check("pill bar height grows with the level",
          RecordingBarFormat.barHeight(for: 0.05) < RecordingBarFormat.barHeight(for: 0.5)
          && RecordingBarFormat.barHeight(for: 0.5) <= RecordingBarFormat.barHeight(for: 1))
    check("pill bar height stays within 0...1",
          [Float(0), 0.01, 0.2, 0.7, 1].allSatisfy { RecordingBarFormat.barHeight(for: $0) >= 0 && RecordingBarFormat.barHeight(for: $0) <= 1 })

    // waveform history
    var history = LevelHistory(capacity: 4)
    checkEq("waveform starts empty", history.count, 0)
    checkEq("waveform latest when empty", history.latest, 0)
    history.append(0.1)
    history.append(0.2)
    history.append(-1)
    history.append(Float.nan)
    history.append(0.9)
    checkEq("waveform keeps only the newest samples", history.count, 4)
    checkEq("waveform clamps and slides", history.samples, [0.2, 0, 0, 0.9])
    checkEq("waveform latest is newest", history.latest, 0.9)
    checkEq("waveform heights match samples", history.heights().count, 4)
    check("waveform heights stay within 0...1", history.heights().allSatisfy { $0 >= 0 && $0 <= 1 })
    history.reset()
    checkEq("waveform reset empties", history.count, 0)
    checkEq("waveform default capacity is 40 samples", LevelHistory.defaultCapacity, 40)

    var waveform = VoiceWaveform()
    let middle = waveform.heights.count / 2 - 1
    let resting = VoiceWaveform.restingHeight
    checkEq("recording draws eleven bars", waveform.heights.count, 11)
    checkEq("eleven two-point bars and ten two-point gaps fill 42 points", VoiceBarGeometry.waveform.width, 42)
    check("full-height columns fit inside the recording capsule", VoiceBarGeometry.waveform.height < PillView.height)
    waveform.receive(0, at: 0, reduceMotion: false)
    check("an audio-free waveform stays at rest", !waveform.advance(at: 0.1))

    let left = middle - 1
    let right = middle + 1
    waveform.receive(0.54, at: 1, reduceMotion: false, drawEndpointLift: { false })
    waveform.advance(at: 1.010)
    check("the leading edge starts on the left", waveform.heights[0] > resting && waveform.heights[left] == resting)
    waveform.advance(at: 1.032)
    check("the left main column starts before the other two",
          waveform.heights[left] > resting && waveform.heights[middle] == resting && waveform.heights[right] == resting)
    waveform.advance(at: 1.056)
    check("the middle column responds next",
          waveform.heights[middle] > resting && waveform.heights[right] == resting)
    waveform.advance(at: 1.078)
    check("the right main column responds last",
          waveform.heights[right] > resting && waveform.heights[10] == resting)
    waveform.receive(0.54, at: 1.05, reduceMotion: false)
    waveform.advance(at: 1.13)
    let quiet = waveform.heights[middle]
    check("quiet samples keep the centre low and the edges visible",
          (5...8).contains(quiet) && waveform.heights[10] > resting)

    waveform.receive(0.74, at: 1.15, reduceMotion: false)
    waveform.advance(at: 1.238)
    let ordinary = waveform.heights[middle]
    waveform.receive(0.98, at: 1.25, reduceMotion: false)
    waveform.advance(at: 1.337)
    let accent = waveform.heights[middle]
    check("increasing input raises the centre during the same phrase",
          ordinary > 14 && ordinary < accent && (19...23).contains(accent))
    check("strong speech leaves the two end columns near rest",
          waveform.heights[left] > 14 && waveform.heights[right] > 15
          && waveform.heights[right] < accent
          && waveform.heights[0] < 3.5 && waveform.heights[10] < 3.5)
    let outer = waveform.heights[0]
    waveform.receive(0.98, at: 1.30, reduceMotion: false)
    waveform.advance(at: 1.372)
    check("the outer columns vary gently during sustained speech",
          waveform.heights[0] != outer && abs(waveform.heights[0] - outer) < 2)

    waveform.receive(0, at: 1.35, reduceMotion: false)
    waveform.advance(at: 1.408)
    check("a falling envelope also travels left to right",
          waveform.heights[left] < waveform.heights[right] && waveform.heights[middle] > waveform.heights[left])
    waveform.receive(0, at: 1.40, reduceMotion: false)
    waveform.advance(at: 1.73)
    check("a pause returns every bar to rest", waveform.heights.allSatisfy { $0 == resting })
    waveform.receive(0.89, at: 1.75, reduceMotion: false)
    waveform.advance(at: 1.783)
    check("a new phrase starts on the left again",
          waveform.heights[left] > resting && waveform.heights[middle] == resting && waveform.heights[right] == resting)
    waveform.advance(at: 2.40)
    check("a missing capture update cannot hold the last peak indefinitely",
          waveform.heights.allSatisfy { $0 == resting })

    waveform.receive(.nan, at: 3, reduceMotion: true)
    check("invalid input stays at rest in reduced motion", waveform.heights.allSatisfy { $0 == resting })
    waveform.receive(0.54, at: 3.05, reduceMotion: true)
    let quietHeight = waveform.heights[middle]
    let quietOuterExcursion = waveform.heights[0] - resting
    waveform.receive(0.74, at: 3.08, reduceMotion: true)
    check("ordinary speech uses distinct, lower heights across the three middle columns",
          (11...13).contains(waveform.heights[left]) && (16...18).contains(waveform.heights[middle])
          && (14...16).contains(waveform.heights[right]))
    waveform.receive(1, at: 3.10, reduceMotion: true)
    check("reduced motion immediately distinguishes quiet and loud input",
          quietHeight > resting && (21...22).contains(waveform.heights[middle]))
    check("reduced motion keeps the center pair above both shoulders",
          waveform.heights[middle] > waveform.heights[right] && waveform.heights[right] > waveform.heights[left]
          && waveform.heights[right] > waveform.heights[6])
    check("the three main peaks retain more than two points of height difference",
          waveform.heights[middle] - waveform.heights[right] >= 2
          && waveform.heights[right] - waveform.heights[left] >= 2)
    let previousEdgeHeights = [5.528, 6.752, 7.976]
    check("each outer column is shorter and the two sides taper down to the endpoints",
          previousEdgeHeights.enumerated().allSatisfy { index, oldHeight in
              let mirrored = VoiceWaveform.count - 1 - index
              return waveform.heights[index] < oldHeight && waveform.heights[index] < waveform.heights[index + 1]
                  && waveform.heights[mirrored] < oldHeight && waveform.heights[mirrored] < waveform.heights[mirrored - 1]
          })
    check("the edges use more of their range during quiet speech than the centre",
          quietOuterExcursion > 0.60 * (waveform.heights[0] - resting)
          && quietHeight - resting < 0.25 * (VoiceWaveform.peakHeight - resting))
    waveform.reset()
    check("starting a new take clears the envelope", waveform.heights.allSatisfy { $0 == resting })

    func moderateSpeechFrames(texturePhases: SIMD3<Double>) -> [[Double]] {
        var sample = VoiceWaveform()
        sample.reset(texturePhases: texturePhases)
        return (0...50).compactMap { tick in
            let time = Double(tick) * 0.05
            sample.receive(0.74, at: time, reduceMotion: false, drawEndpointLift: { false })
            sample.advance(at: time)
            return tick >= 20 ? Array(sample.heights[left...right]) : nil
        }
    }
    let firstTake = moderateSpeechFrames(texturePhases: SIMD3(0.2, 2.3, 4.8))
    let nextTake = moderateSpeechFrames(texturePhases: SIMD3(2.1, 4.0, 0.8))
    check("two recordings of the same level have subtly different middle columns",
          zip(firstTake, nextTake).contains { abs($0[1] - $1[1]) > 0.2 })
    check("a steady moderate voice keeps a clear height hierarchy with bounded movement",
          firstTake.allSatisfy { frame in
              frame[1] - frame[2] > 1 && frame[2] - frame[0] > 1
                && zip(frame, firstTake[0]).allSatisfy { abs($0 - $1) < 1.5 }
          })

    func endpointHeights(left: Bool, right: Bool) -> (heights: [Double], draws: Int) {
        var sample = VoiceWaveform()
        var draws = 0
        for tick in 0...5 {
            let time = Double(tick) * 0.05
            sample.receive(tick == 0 ? 0 : 1, at: time, reduceMotion: false, drawEndpointLift: {
                draws += 1
                return draws == 1 ? left : right
            })
            sample.advance(at: time)
        }
        return (sample.heights, draws)
    }
    let idleEnds = endpointHeights(left: false, right: false)
    let liftedLeftEnd = endpointHeights(left: true, right: false)
    let liftedRightEnd = endpointHeights(left: false, right: true)
    let last = VoiceWaveform.count - 1
    check("each outermost column gets one independent draw per phrase",
          idleEnds.draws == 2 && liftedLeftEnd.draws == 2 && liftedRightEnd.draws == 2
          && Array(liftedLeftEnd.heights.dropFirst()) == Array(idleEnds.heights.dropFirst())
          && Array(liftedRightEnd.heights.dropLast()) == Array(idleEnds.heights.dropLast()))
    check("a lifted endpoint stays just below four points and shorter than its neighbor",
          (idleEnds.heights[0]..<4).contains(liftedLeftEnd.heights[0])
          && liftedLeftEnd.heights[0] > idleEnds.heights[0]
          && liftedLeftEnd.heights[0] < liftedLeftEnd.heights[1]
          && (idleEnds.heights[last]..<4).contains(liftedRightEnd.heights[last])
          && liftedRightEnd.heights[last] > idleEnds.heights[last]
          && liftedRightEnd.heights[last] < liftedRightEnd.heights[last - 1])

    var doublePeak = VoiceWaveform()
    var quietAccentDraws = 0
    doublePeak.receive(0.54, at: 0, reduceMotion: false, drawDoublePeak: {
        quietAccentDraws += 1
        return true
    })
    checkEq("a quiet voice cannot trigger the second peak", quietAccentDraws, 0)
    doublePeak.receive(0.98, at: 1, reduceMotion: false, drawDoublePeak: { true })
    doublePeak.advance(at: 1.074)
    check("the first peak rises while the second is still at rest",
          doublePeak.heights[middle] > resting && doublePeak.heights[right + 1] == resting)
    doublePeak.receive(0.98, at: 1.05, reduceMotion: false)
    doublePeak.advance(at: 1.115)
    check("an accent produces a shorter, delayed peak on the right",
          doublePeak.heights[middle] > doublePeak.heights[right + 1]
          && doublePeak.heights[right + 1] > doublePeak.heights[right])

    for edge in [VoiceWaveform.Edge.left, .right] {
        var withAccent = VoiceWaveform()
        var baseline = VoiceWaveform()
        withAccent.receive(1, at: 0, reduceMotion: false, drawEndpointLift: { false }, drawEdgeAccent: { edge })
        baseline.receive(1, at: 0, reduceMotion: false, drawEndpointLift: { false })
        let peakTime = edge == .left ? 0.045 : 0.155
        let column = edge == .left ? 0 : VoiceWaveform.count - 1
        let opposite = VoiceWaveform.count - 1 - column
        withAccent.advance(at: peakTime)
        baseline.advance(at: peakTime)
        check("a chosen endpoint lifts on a loud accent without changing the opposite endpoint",
              withAccent.heights[column] > baseline.heights[column] + 1
              && withAccent.heights[column] <= 6.5
              && withAccent.heights[opposite] == baseline.heights[opposite])
    }

    var microphoneHints = MicrophoneHintPolicy()
    check("an unnamed input does not announce a device", !microphoneHints.shouldShow("", at: 0))
    check("the first successful recording announces an input without drawing a reminder",
          microphoneHints.shouldShow("Built-in", at: 1, drawReminder: { false }))
    check("the same input stays quiet before the reminder interval",
          !microphoneHints.shouldShow("Built-in", at: 3600, drawReminder: { true }))
    check("an unsuccessful draw defers another attempt by fifteen minutes",
          !microphoneHints.shouldShow("Built-in", at: 3601, drawReminder: { false })
          && !microphoneHints.shouldShow("Built-in", at: 4500, drawReminder: { true })
          && microphoneHints.shouldShow("Built-in", at: 4501, drawReminder: { true }))
    check("a reminder restarts the quiet interval",
          !microphoneHints.shouldShow("Built-in", at: 4502, drawReminder: { true }))
    check("a real input change announces at the next recording even during the quiet interval",
          microphoneHints.shouldShow("USB", at: 4503, drawReminder: { false })
          && microphoneHints.shouldShow("Built-in", at: 4504, drawReminder: { false }))


    // pill show/hide state machine
    var model = RecordingBarModel()
    checkEq("pill starts hidden", model.phase, RecordingBarModel.Phase.hidden)
    check("pill is invisible while hidden", !model.isVisible)
    model.update(level: 0.5, elapsed: 1)
    checkEq("pill ignores level ticks while hidden", model.history.count, 0)

    model.showRecording(destination: "com.apple.mail", badge: "自然整理")
    checkEq("showRecording enters recording", model.phase, RecordingBarModel.Phase.recording)
    checkEq("showRecording keeps the destination", model.destination, "com.apple.mail")
    checkEq("recording shows its cleanup mode", model.badge, "自然整理")
    check("pill is visible while recording", model.isVisible)
    checkEq("showRecording resets the timer", model.elapsed, 0)
    for step in 1...45 {
        model.update(level: Float(step) / 45, elapsed: Double(step) / 20)
    }
    checkEq("level ticks fill the 40-sample window", model.history.count, 40)
    checkEq("newest level tick wins", model.level, 1)
    checkEq("newest elapsed tick wins", model.elapsed, 2.25)
    model.update(level: -4, elapsed: -9)
    checkEq("negative level tick clamps but elapsed is kept", model.history.latest, 0)

    model.showThinking(detail: "转写中")
    checkEq("showThinking enters thinking", model.phase, RecordingBarModel.Phase.thinking)
    checkEq("showThinking keeps the detail", model.detail, "转写中")
    checkEq("thinking keeps the same mode", model.badge, "自然整理")
    check("pill stays visible while thinking", model.isVisible)
    let frozenElapsed = model.elapsed
    model.update(level: 1, elapsed: 99)
    checkEq("pill ignores level ticks while thinking", model.elapsed, frozenElapsed)

    model.showResult("完美的一句话", warning: false)
    checkEq("showResult enters result", model.phase, RecordingBarModel.Phase.result)
    checkEq("showResult keeps short text", model.resultText, "完美的一句话")
    checkEq("showResult clear flag", model.warning, false)
    model.showResult(String(repeating: "字", count: 99), warning: true)
    checkEq("showResult truncates long text", model.resultText.count, 41)
    checkEq("showResult warning flag", model.warning, true)

    model.hide()
    checkEq("hide returns to hidden", model.phase, RecordingBarModel.Phase.hidden)
    checkEq("hide clears the mode", model.badge, "")
    check("pill is invisible after hide", !model.isVisible)
    checkEq("hide clears the waveform", model.history.count, 0)
    checkEq("hide clears the level", model.level, 0)
    model.showRecording(destination: "com.apple.TextEdit")
    checkEq("pill can start again after hide", model.phase, RecordingBarModel.Phase.recording)
    model.hide()
}

do {
    var capsule = RecordingBarModel()
    capsule.processing(activity: .prompt)
    checkEq("the first prompt stage displays Prompt", capsule.thinkingSubtitle, "Prompt")
    checkEq("capsule uses the Thinking phase after recording", capsule.phase, .thinking)
    check("capture stays in processing until explicitly completed", capsule.isProcessingCapture)
    check("Thinking exposes a clickable cancel button", capsule.showsCancelButton)
    checkEq("Thinking reserves room for cancel button, label and dots", PillView.width(for: capsule, limit: 120), 174)
    capsule.showThinking(detail: "Recording progress")
    checkEq("a capture progress update keeps the stacked task label", capsule.thinkingActivity, .prompt)
    capsule.hide()
    check("dismissal clears capture processing and the task label", !capsule.isProcessingCapture && capsule.thinkingActivity == nil)
    checkEq("normal dictation always starts in recognition",
            DictationController.thinkingActivity(strength: "prompt", translateTo: nil), .transcription)
    checkEq("voice translation displays Translation",
            DictationController.thinkingActivity(strength: "prompt", translateTo: "en"), .translation)
    checkEq("prompt mode displays Prompt",
            DictationController.thinkingActivity(strength: "promptbeta", translateTo: nil), .prompt)

    capsule.processing(activity: .transcription)
    let recognitionTitle = capsule.thinkingTitle
    check("recognition picks a title from the curated dictation word list",
          RecordingBarModel.dictationTitles.contains(recognitionTitle))
    check("dictation title list has expanded variety", RecordingBarModel.dictationTitles.count >= 24)
    var bagTest = RecordingBarModel()
    var seenTitles = Set<String>()
    for _ in 0..<RecordingBarModel.dictationTitles.count {
        bagTest.showRecording(destination: "Test")
        bagTest.processing(activity: .transcription)
        seenTitles.insert(bagTest.thinkingTitle)
    }
    checkEq("dictation title shuffle bag cycles through every word without repeating",
            seenTitles.count, RecordingBarModel.dictationTitles.count)
    bagTest.showRetry(attempt: 2, total: 5, offline: false)
    checkEq("retry state displays Retrying title", bagTest.thinkingTitle, "Retrying")
    checkEq("retry state displays attempt counter", bagTest.thinkingSubtitle, "2 / 5")
    bagTest.showEffortHint("High")
    check("effort hint clears any stale retry state", bagTest.retryState == nil)
    bagTest.processing(activity: .transcription)
    bagTest.showRetry(attempt: 1, total: 3, offline: false)
    bagTest.hide()
    check("hide clears any stale retry state", bagTest.retryState == nil)
    bagTest.processing(activity: .transcription)
    bagTest.showRetry(attempt: 2, total: 5, offline: false)
    bagTest.clearRetry()
    check("clearing retry restores dictation title", RecordingBarModel.dictationTitles.contains(bagTest.thinkingTitle))

    // Sequential Retry-Reconnect -> Cleanup handoff: cleanup waits for reconnectSnapDuration.
    var seqModel = RecordingBarModel()
    seqModel.processing(activity: .transcription)
    seqModel.showRetry(attempt: 1, total: 3, offline: false)
    let seqView = PillView(frame: NSRect(x: 0, y: 0, width: 182, height: PillView.height))
    seqView.reduceMotion = false
    seqView.model = seqModel
    let seqNow = ProcessInfo.processInfo.systemUptime
    seqView.advance(at: seqNow)
    _ = seqModel.beginCertification()
    seqView.model = seqModel
    for step in 1...4 { seqView.advance(at: seqNow + Double(step) * 0.05) }
    checkEq("cleanup defers title lift during reconnect snap", seqView.certificationMotion.lift, 0)
    for step in 5...11 { seqView.advance(at: seqNow + Double(step) * 0.05) }
    check("cleanup begins lifting smoothly after reconnect snap completes", seqView.certificationMotion.lift > 0)
    check("recognition leaves the second line empty", capsule.thinkingSubtitle == nil)
    let recognitionWidth = PillView.width(for: capsule, limit: 120)
    let liveView = PillView(frame: NSRect(x: 0, y: 0, width: recognitionWidth, height: PillView.height))
    liveView.reduceMotion = false
    liveView.model = capsule
    let now = ProcessInfo.processInfo.systemUptime
    liveView.advance(at: now)
    checkEq("recognition centers the title", liveView.certificationMotion.lift, 0)
    checkEq("recognition renders the 21-point title at 18 points", liveView.certificationMotion.titleScale, 18.0 / 21.0)
    check("cleanup starts only once", capsule.beginCertification() && !capsule.beginCertification())
    checkEq("cleanup retains the recognition title", capsule.thinkingTitle, recognitionTitle)
    let cleanupWidth = PillView.width(for: capsule, limit: 120)
    checkEq("cleanup keeps the recognition capsule width while adding dots", cleanupWidth, recognitionWidth)
    let beforeHandoff = PillView.wovenDot(5, time: 1, cleanupElapsed: nil)
    let atHandoff = PillView.wovenDot(5, time: 1, cleanupElapsed: 0)
    checkEq("the two-strand motion starts from the moving recognition dot", atHandoff.y, beforeHandoff.y)
    let wovenEven = PillView.wovenDot(6, time: 1.5, cleanupElapsed: 0.5)
    let wovenOdd = PillView.wovenDot(7, time: 1.5, cleanupElapsed: 0.5)
    check("the strands move in opposite horizontal directions", wovenEven.x * wovenOdd.x < 0)
    liveView.model = capsule
    checkEq("the cleanup word starts at zero opacity", liveView.certificationMotion.reveal, 0)
    liveView.reduceMotion = true
    check("reduced motion settles immediately",
          liveView.certificationMotion.lift == 8 && liveView.certificationMotion.reveal == 1)
    liveView.reduceMotion = false
    liveView.advance(at: now + 0.08)
    liveView.advance(at: now + 0.16)
    check("Thinking moves up before the word appears",
          liveView.certificationMotion.lift > 0 && liveView.certificationMotion.reveal == 0)
    liveView.advance(at: now + 0.24)
    check("the cleanup word fades in while Thinking is active",
          liveView.certificationMotion.reveal > 0 && liveView.certificationMotion.reveal < 1)
    liveView.advance(at: now + 0.27)
    let peak = liveView.certificationMotion.lift
    liveView.advance(at: now + 0.35)
    check("Thinking eases down from a small overshoot",
          peak > liveView.certificationMotion.lift && liveView.certificationMotion.lift > 8)
    liveView.advance(at: now + 0.43)
    checkEq("the title finishes at the stacked position", liveView.certificationMotion.lift, 8)
    checkEq("the stacked title renders at 15 points", liveView.certificationMotion.titleScale, 15.0 / 21.0)
    checkEq("the cleanup word finishes fading in", liveView.certificationMotion.reveal, 1)
    let scattered = NSPoint(x: 104, y: 3)
    checkEq("cleanup dots keep weaving until the paste finale starts",
            PillView.pasteFinaleDot(index: 0, elapsed: nil, from: scattered, left: 78, right: 152).center, scattered)
    let curve = (0..<20).map {
        PillView.pasteFinaleDot(index: $0, elapsed: 0.60, from: scattered, left: 78, right: 152).center
    }
    let upperWave = stride(from: 0, to: curve.count, by: 2).map { curve[$0] }
    let lowerWave = stride(from: 1, to: curve.count, by: 2).map { curve[$0] }
    check("the paste finale fills its expanded width with two staggered layers of a wave",
          curve[0].x == 78 && curve[19].x == 152
          && zip(curve, curve.dropFirst()).allSatisfy { $1.x - $0.x > 3.8 }
          && zip(upperWave, lowerWave).allSatisfy { $0.y - $1.y > 4.5 }
          && upperWave[4].y > upperWave[7].y + 4 && lowerWave[4].y > lowerWave[7].y + 4)
    let upperStart = PillView.pasteFinaleDot(index: 0, elapsed: 0.05, from: scattered, left: 78, right: 152)
    let lowerStart = PillView.pasteFinaleDot(index: 1, elapsed: 0.05, from: scattered, left: 78, right: 152)
    check("the lower layer follows the upper layer after a short pause",
          upperStart.progress > 0 && lowerStart.progress == 0)
    let justBeforeSettle = PillView.pasteFinaleDot(index: 19, elapsed: 0.57, from: scattered, left: 78, right: 152).center
    let atSettle = PillView.pasteFinaleDot(index: 19, elapsed: 0.59, from: scattered, left: 78, right: 152).center
    check("the last dot eases into its final position without a late shape change",
          hypot(justBeforeSettle.x - atSettle.x, justBeforeSettle.y - atSettle.y) < 0.05
          && abs(atSettle.x - curve[19].x) < 0.0001
          && abs(atSettle.y - curve[19].y) < 0.0001)
    var pasteFinaleCompletions = 0
    liveView.beginPasteFinale { pasteFinaleCompletions += 1 }
    for index in 1...12 { liveView.advance(at: now + 0.43 + Double(index) * 0.05) }
    checkEq("the finale holds its final pose before the capsule leaves", pasteFinaleCompletions, 0)
    liveView.advance(at: now + 1.08)
    liveView.advance(at: now + 1.13)
    checkEq("the finale reports its end exactly once", pasteFinaleCompletions, 1)
    var nextCapsule = capsule
    nextCapsule.hide()
    nextCapsule.processing()
    check("the next recording uses a different title", nextCapsule.thinkingTitle != recognitionTitle)

    var words = [capsule.thinkingSubtitle ?? ""]
    for _ in 0..<24 {
        capsule.hide()
        capsule.processing()
        _ = capsule.beginCertification()
        words.append(capsule.thinkingSubtitle ?? "")
    }
    checkEq("the cleanup word pool contains all twenty-four choices", Set(RecordingBarModel.cleanupSubtitles).count, 24)
    check("only cleanup words from the list are drawn", words.allSatisfy { RecordingBarModel.cleanupSubtitles.contains($0) })
    check("consecutive cleanup stages use different words", zip(words, words.dropFirst()).allSatisfy { $0.0 != $0.1 })
    capsule.processing(activity: .prompt)
    let promptLabel = capsule.thinkingSubtitle
    check("prompt mode uses its own words and avoids repeating Prompt immediately",
          !capsule.beginCertification() && promptLabel.map { $0 != "Prompt" && RecordingBarModel.promptSubtitles.contains($0) } == true)
    capsule.showThinking(detail: "Another progress event", activity: .prompt)
    checkEq("a prompt progress update preserves its chosen label", capsule.thinkingSubtitle, promptLabel)

    var typing = TypingHintWindow()
    check("60 key events do not trigger a tip", !typing.record(Array(repeating: 1, count: 60), in: "a", now: 1))
    check("the 61st event in the same app triggers a tip", typing.record([1], in: "a", now: 1))
    check("events do not carry across apps", !typing.record([1], in: "b", now: 1))
    check("old events fall out of the 60-second window", !typing.record(Array(repeating: 1, count: 60), in: "b", now: 62))
    let previous = Date(timeIntervalSince1970: 1)
    check("normal hints cool down for 48 hours", !TypingHintWindow.permitsReminder(lastShown: previous, now: previous.addingTimeInterval(172_799)))
    check("normal hints are eligible at the 48-hour boundary", TypingHintWindow.permitsReminder(lastShown: previous, now: previous.addingTimeInterval(172_800)))
}

// Slow device opening must not block UI events, and cancelling then starting
// again must close the abandoned device before opening its replacement.
do {
    func pumpStartup(until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        return condition()
    }
    let startup = RecordingStartup()
    let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    let eventsLock = NSLock()
    var events: [String] = []
    func event(_ value: String) { eventsLock.lock(); events.append(value); eventsLock.unlock() }
    var staleCompletions = 0, adopted = false, heartbeat = false
    startup.begin(open: {
        event(Thread.isMainThread ? "opened-on-main" : "worker-open")
        entered.signal()
        _ = release.wait(timeout: .now() + 3)
        return "old"
    }, discard: { event("discard-" + $0) }, completion: { _ in staleCompletions += 1 })
    check("audio opening runs on a worker", entered.wait(timeout: .now() + 1) == .success)
    DispatchQueue.main.async { heartbeat = true }
    check("main events run while the device is still opening", pumpStartup { heartbeat })
    startup.cancel()
    check("cancelling clears the pending recording immediately", !startup.isPending)
    startup.begin(open: { event("replacement-open"); return "new" }, discard: { event("discard-" + $0) }, completion: {
        adopted = (try? $0.get()) == "new" && Thread.isMainThread && !startup.isPending
    })
    release.signal()
    check("replacement capture is adopted on main", pumpStartup { adopted })
    checkEq("cancelled capture cannot deliver a late ready callback", staleCompletions, 0)
    eventsLock.lock(); let ordering = events; eventsLock.unlock()
    checkEq("old input closes before a replacement opens", ordering, ["worker-open", "discard-old", "replacement-open"])

    var failedOnMain = false
    startup.begin(open: { () throws -> String in throw NSError(domain: "fixture", code: 1) }, discard: { _ in }, completion: {
        if case .failure = $0 { failedOnMain = Thread.isMainThread && !startup.isPending }
    })
    check("audio startup failure returns to main and clears pending state", pumpStartup { failedOnMain })

    let recorder = Recorder()
    recorder.demoPCM = Data(repeating: 0, count: Recorder.bytesPerSecond)
    var cancelledReady = 0, liveReady = false
    recorder.startAsync { _ in cancelledReady += 1 }
    recorder.cancel()
    recorder.startAsync { liveReady = (try? $0.get()) != nil && recorder.isRecording }
    check("demo capture follows async readiness without a microphone", pumpStartup { liveReady })
    check("the adopted demo feeds audio on the main run loop", pumpStartup { recorder.byteCount > 0 })
    checkEq("cancelled recorder startup never turns ready later", cancelledReady, 0)
    recorder.cancel()
    check("cancelled async recording releases its UI state and audio", !recorder.isStarting && !recorder.isRecording && recorder.byteCount == 0)

    // A microphone that changes, or goes away, in the middle of a recording.
    final class FakeMic { var running = true; var closed = 0 }
    var mics: [FakeMic] = [], failures = 0, attempts = 0
    let switching = Recorder()
    switching.openForTests = {
        attempts += 1
        if failures > 0 { failures -= 1; throw RecorderError.noInputDevice }
        let mic = FakeMic(); mics.append(mic)
        return CaptureInput(isRunning: { mic.running }, close: { mic.closed += 1 })
    }
    var lost = 0
    switching.onInputLost = { lost += 1 }
    var switchReady = false
    switching.startAsync { switchReady = (try? $0.get()) != nil }
    check("the fixture microphone opens", pumpStartup { switchReady })
    let before = Data(repeating: 1, count: 32_000), after = Data(repeating: 2, count: 16_000)
    switching.appendSimulatedPCM(before)
    switching.inputMayHaveChanged()
    RunLoop.current.run(until: Date().addingTimeInterval(0.4))
    checkEq("a change that leaves the microphone running does not interrupt it", mics.count, 1)
    failures = 1
    mics[0].running = false
    for _ in 0..<5 { switching.inputMayHaveChanged() }
    check("a stopped microphone is replaced, retrying while the new one settles", pumpStartup { mics.count == 2 })
    RunLoop.current.run(until: Date().addingTimeInterval(0.4))
    checkEq("one burst of changes reopens once", attempts, 3)
    checkEq("the old microphone is closed once", mics[0].closed, 1)
    switching.appendSimulatedPCM(after)
    check("the recording goes on with everything said before the switch",
          switching.isRecording && switching.pcmSnapshot(fromByteOffset: 0).pcm == before + after)

    failures = 100
    mics[1].running = false
    switching.inputMayHaveChanged()
    let lostDeadline = Date().addingTimeInterval(4)
    while lost == 0, Date() < lostDeadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    checkEq("no microphone left is reported once", lost, 1)
    checkEq("the audio so far can still be finished", (try? switching.finishDetached())?.pcm, before + after)

    failures = 0; switchReady = false; mics = []
    switching.startAsync { switchReady = (try? $0.get()) != nil }
    check("the next recording opens normally", pumpStartup { switchReady })
    failures = 1
    mics[0].running = false
    switching.inputMayHaveChanged()
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    switching.cancel()
    RunLoop.current.run(until: Date().addingTimeInterval(0.6))
    check("stopping during a switch leaves no microphone open", mics.allSatisfy { $0.closed == 1 } && !switching.isRecording)
}

// A silent recorder fixture exercises take boundaries without contacting Doubao.
do {
    func pumpLive(_ ready: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(4)
        while !ready(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        return ready()
    }
    let recorder = Recorder()
    let fixture = Data((0..<16_000).map { UInt8(truncatingIfNeeded: $0) })
    recorder.demoPCM = fixture
    let lock = NSLock()
    var received = Data()
    var terminalPackets = 0
    var completed = false

    try recorder.start()
    let audio = DoubaoLiveAudio(recorder: recorder)
    let task = Task.detached {
        try await audio.send { packet, final in
            lock.withLock {
                received.append(packet)
                if final && !packet.isEmpty { terminalPackets += 1 }
            }
        }
        lock.withLock { completed = true }
    }
    check("Doubao sends PCM before the recording stops", pumpLive { lock.withLock { received.count >= 3_200 } })
    check("Doubao does not finalize a live recording", lock.withLock { !completed && terminalPackets == 0 })
    check("Doubao fixture reaches an exact packet boundary", pumpLive { recorder.byteCount == fixture.count })
    let finish = try recorder.finish()
    defer { try? FileManager.default.removeItem(at: finish.url) }
    audio.finish(byteCount: finish.bytes)
    check("Doubao flushes the final packet at stop", pumpLive { lock.withLock { completed } })
    checkEq("Doubao sends every captured byte once and in order", lock.withLock { received }, fixture)
    checkEq("Doubao sends one nonempty terminal packet", lock.withLock { terminalPackets }, 1)
    task.cancel()

    // Detached finish must preserve PCM for DoubaoLiveAudio so live streaming never stalls.
    var detachedReceived = Data()
    var detachedTerminals = 0
    var detachedDone = false
    try recorder.start()
    let detachedAudio = DoubaoLiveAudio(recorder: recorder)
    let detachedTask = Task.detached {
        try await detachedAudio.send { packet, final in
            lock.withLock {
                detachedReceived.append(packet)
                if final && !packet.isEmpty { detachedTerminals += 1 }
            }
        }
        lock.withLock { detachedDone = true }
    }
    check("Doubao detached fixture reaches packet boundary", pumpLive { recorder.byteCount == fixture.count })
    let detachedFinish = try recorder.finishDetached()
    detachedAudio.finish(byteCount: detachedFinish.bytes, pcm: detachedFinish.pcm)
    check("Doubao flushes the final packet after finishDetached", pumpLive { lock.withLock { detachedDone } })
    checkEq("Doubao finishDetached sends every captured byte once", lock.withLock { detachedReceived }, fixture)
    checkEq("Doubao finishDetached sends one nonempty terminal packet", lock.withLock { detachedTerminals }, 1)
    detachedTask.cancel()

    try recorder.start()
    let cancelledAudio = DoubaoLiveAudio(recorder: recorder)
    var sentWhileRecording = false
    var cancelledWithoutFinalizing = false
    let cancelled = Task.detached {
        do {
            try await cancelledAudio.send { _, final in
                lock.withLock { if !final { sentWhileRecording = true } }
            }
        } catch is CancellationError {
            lock.withLock { cancelledWithoutFinalizing = true }
        }
    }
    check("the next Doubao take streams independently", pumpLive { lock.withLock { sentWhileRecording } })
    cancelled.cancel()
    recorder.cancel()
    check("cancelling a Doubao take stops the uploader without finalizing it",
          pumpLive { lock.withLock { cancelledWithoutFinalizing } })

    // Rolling-segment Doubao streaming & offline PCM splitting must preserve every byte in order.
    var rollingBytes = Data()
    let frameBytes = Recorder.bytesPerSecond / 10
    for i in 0..<8 {
        var frame = Data(count: frameBytes)
        if i != 4 { // make frame 4 silent so soft split prefers it
            frame.withUnsafeMutableBytes { raw in
                let ptr = raw.bindMemory(to: Int16.self)
                for s in 0..<(frameBytes / 2) { ptr[s] = Int16(8000).littleEndian }
            }
        }
        rollingBytes.append(frame)
    }
    let splitOffline = OnlineASR.splitDoubaoPCM(rollingBytes, softMaxBytes: frameBytes * 3, hardMaxBytes: frameBytes * 6)
    checkEq("splitDoubaoPCM splits long audio into multiple segments", splitOffline.count, 2)
    checkEq("splitDoubaoPCM preserves every byte", splitOffline.reduce(Data()) { $0 + $1.pcm }, rollingBytes)
    checkEq("splitDoubaoPCM picks the quiet frame inside the soft-to-hard window", splitOffline[0].pcm.count, frameBytes * 5)
    checkEq("joinTranscriptSegments joins Chinese without extra spaces and separates ASCII words",
            OnlineASR.joinTranscriptSegments(["第一段。", "第二段", "hello", "world"]), "第一段。第二段hello world")

    let segAudio = DoubaoLiveAudio(recorder: recorder)
    segAudio.finish(byteCount: rollingBytes.count, pcm: rollingBytes)
    var segCollected = Data()
    var segCount = 0
    var segDone = false
    let segTask = Task.detached {
        var offset = 0
        while true {
            let step = try await segAudio.sendSegment(from: offset, softMaxBytes: frameBytes * 3, hardMaxBytes: frameBytes * 6) { chunk, _ in
                lock.withLock { segCollected.append(chunk) }
            }
            lock.withLock { segCount += 1 }
            offset = step.nextOffset
            if !step.moreAudio { break }
        }
        lock.withLock { segDone = true }
    }
    check("DoubaoLiveAudio.sendSegment finishes multi-segment rolling stream", pumpLive { lock.withLock { segDone } })
    checkEq("DoubaoLiveAudio.sendSegment rolls into 2 segments", lock.withLock { segCount }, 2)
    checkEq("DoubaoLiveAudio.sendSegment delivers every byte exactly once", lock.withLock { segCollected }, rollingBytes)
    segTask.cancel()

    var recoveryChecks: [(String, Bool)]?
    let recovery = Task.detached {
        var checks: [(String, Bool)] = []
        let cases: [(String, Error?, Bool)] = [
            ("live success", nil, false),
            ("lost connection", URLError(.networkConnectionLost), true),
            ("timeout", URLError(.timedOut), true),
            ("cancellation", CancellationError(), false),
            ("rejected credentials", URLError(.userAuthenticationRequired), false),
        ]
        for (label, error, retry) in cases {
            var attempts = 0
            let outcome: Result<String, Error>
            do {
                let text = try await OnlineASR.retryRecording(provider: .doubao, initial: {
                    if let error { throw error }
                    return "live transcript"
                }, replay: {
                    attempts += 1
                    let wav = try Data(contentsOf: finish.url)
                    guard wav.dropFirst(44).elementsEqual(fixture) else { throw URLError(.cannotDecodeContentData) }
                    return "replayed transcript"
                }, retryDelaysMilliseconds: [], onFailure: { _, _ in })
                outcome = .success(text)
            } catch {
                outcome = .failure(error)
            }
            let expected = retry ? "replayed transcript" : error == nil ? "live transcript" : nil
            checks.append(("Doubao handling of " + label, attempts == (retry ? 1 : 0) && (try? outcome.get()) == expected))
        }
        var attempts = 0
        do {
            _ = try await OnlineASR.retryRecording(provider: .doubao, initial: { throw URLError(.networkConnectionLost) }, replay: {
                attempts += 1
                throw URLError(.timedOut)
            }, retryDelaysMilliseconds: [], onFailure: { _, _ in })
            checks.append(("Doubao reports a failed replay", false))
        } catch {
            checks.append(("Doubao retries temporary failures up to 5 times before reporting error", attempts == 5 && (error as? URLError)?.code == .timedOut))
        }
        do {
            let cancelLock = NSLock()
            var cancelled = 0
            do {
                _ = try await OnlineASR.race(timeout: {
                    try await Task.sleep(for: .milliseconds(40))
                }, cancel: {
                    cancelLock.withLock { cancelled += 1 }
                }) { () async throws -> String in
                    // Simulate a URLSessionWebSocketTask call that ignores cancellation and never resumes.
                    try await withCheckedThrowingContinuation { (_: CheckedContinuation<String, Error>) in }
                }
                checks.append(("OnlineASR.race times out even when socket ignores cancellation", false))
            } catch let failure as OnlineASR.Failure {
                let hitCancel = cancelLock.withLock { cancelled > 0 }
                let isTimedOut: Bool
                if case .timedOut = failure { isTimedOut = true } else { isTimedOut = false }
                checks.append(("OnlineASR.race times out even when socket ignores cancellation", isTimedOut && hitCancel))
            } catch {
                checks.append(("OnlineASR.race times out even when socket ignores cancellation", false))
            }
        }
        do {
            let cancelLock = NSLock()
            var cancelled = 0
            let stuck = Task<String, Error> {
                try await OnlineASR.race(timeout: {
                    try await Task.sleep(for: .seconds(10))
                }, cancel: {
                    cancelLock.withLock { cancelled += 1 }
                }) { () async throws -> String in
                    try await withCheckedThrowingContinuation { (_: CheckedContinuation<String, Error>) in }
                }
            }
            try? await Task.sleep(for: .milliseconds(30))
            stuck.cancel()
            do {
                _ = try await stuck.value
                checks.append(("OnlineASR.race unwinds on task cancellation even when socket is wedged", false))
            } catch is CancellationError {
                let hitCancel = cancelLock.withLock { cancelled > 0 }
                checks.append(("OnlineASR.race unwinds on task cancellation even when socket is wedged", hitCancel))
            } catch {
                checks.append(("OnlineASR.race unwinds on task cancellation even when socket is wedged", false))
            }
        }
        do {
            let value = try? await OnlineASR.race(timeout: {
                try await Task.sleep(for: .seconds(5))
            }, cancel: {}) {
                "ok"
            }
            checks.append(("OnlineASR.race returns normal operation result", value == "ok"))
        }
        // Regression: splitDoubaoPCM on a non-zero-based Data slice (wav.dropFirst(44)) for > 3 min recordings
        // must never crash with Data.subdata out-of-bounds and must preserve 100% of PCM bytes.
        do {
            let pcmBytes = 240 * Recorder.bytesPerSecond // 4 minutes > 3 min hardMaxBytes
            let rawPCM = Data((0..<pcmBytes).map { UInt8($0 & 0xff) })
            let fullWav = Wav.wrap(pcm: rawPCM)
            let slicedPCM = fullWav.dropFirst(44)
            let segments = OnlineASR.splitDoubaoPCM(slicedPCM)
            let rejoined = segments.reduce(into: Data()) { $0.append($1.pcm) }
            let offsetsOK = segments.first?.offsetBytes == 0 && segments.count == 2
                && segments[1].offsetBytes == segments[0].pcm.count
            checks.append(("splitDoubaoPCM handles 4-min wav.dropFirst(44) slice without crashing",
                           slicedPCM.startIndex == 44 && offsetsOK && rejoined == rawPCM))
        }
        // Regression: DoubaoLiveAudio.waitForEndOfRecording must stay pending across rolled segments
        // even after Segment 1 cancels its waiter, and wake cleanly when finish() is called.
        do {
            let dummyRecorder = Recorder()
            let live = DoubaoLiveAudio(recorder: dummyRecorder)
            let seg1Waiter = Task { try await live.waitForEndOfRecording() }
            try? await Task.sleep(for: .milliseconds(25))
            seg1Waiter.cancel()
            _ = try? await seg1Waiter.value
            // Segment 2 starts waiting while recording is still active.
            let seg2DoneLock = NSLock()
            var seg2WokeEarly = false
            let seg2Waiter = Task {
                try await live.waitForEndOfRecording()
                seg2DoneLock.withLock { seg2WokeEarly = true }
            }
            try? await Task.sleep(for: .milliseconds(60))
            let stayedWaiting = !seg2DoneLock.withLock { seg2WokeEarly }
            live.finish(byteCount: 0, pcm: Data())
            try? await seg2Waiter.value
            let wokeOnFinish = seg2DoneLock.withLock { seg2WokeEarly }
            checks.append(("DoubaoLiveAudio.waitForEndOfRecording survives Segment 1 cancel and wakes Segment 2 on finish",
                           stayedWaiting && wokeOnFinish))
        }
        // Regression: URLError.badURL (-1000) from long-lived WebSocket teardown must be retryable.
        do {
            let f = OnlineASR.recognitionFailure(URLError(.badURL), provider: .doubao)
            checks.append(("Doubao treats URLError(-1000) as temporary retryable connection error",
                           f.kind == .temporary && f.code == "connection"))
        }
        // Stress + field check: 60-minute synthetic WAV (115.2 MB) slices cleanly with zero crash and zero byte loss.
        do {
            let sixtyMinPCM = Data(count: 3600 * Recorder.bytesPerSecond)
            let sixtyMinWav = Wav.wrap(pcm: sixtyMinPCM)
            let sliced = sixtyMinWav.dropFirst(44)
            let segments = OnlineASR.splitDoubaoPCM(sliced)
            let totalOut = segments.reduce(0) { $0 + $1.pcm.count }
            let monotonic = zip(segments, segments.dropFirst()).allSatisfy { $0.offsetBytes + $0.pcm.count == $1.offsetBytes }
            checks.append(("splitDoubaoPCM handles 60-min (115 MB) wav.dropFirst(44) slice cleanly",
                           segments.count >= 20 && segments.count <= 24 && totalOut == sixtyMinPCM.count && monotonic))
        }
        // Verify AgentDiagnostics synthetic WAV, secret scrubbing, and simulated PCM recorder feed.
        do {
            let synth = AgentDiagnostics.syntheticWav(seconds: 210)
            let segments = OnlineASR.splitDoubaoPCM(synth.dropFirst(44))
            let scrubbed = AgentDiagnostics.scrubSecrets("key is sk-secret-999999 done", secrets: ["sk-secret-999999"])
            let simRec = Recorder()
            simRec.appendSimulatedPCM(Data(repeating: 1, count: 6400))
            checks.append(("AgentDiagnostics synthetic WAV, secret scrub, and simulated PCM feed work cleanly",
                           Wav.isCanonical(synth) && segments.count == 2
                           && !scrubbed.contains("sk-secret-999999") && scrubbed.contains("[redacted]")
                           && simRec.byteCount == 6400))
        }
        // Regression: DoubaoLiveAudio.sendSegment catch-up uses 6400-byte frames and preserves 100% of bytes across segments.
        do {
            let totalBytes = 40_000 // > 6400 catch-up threshold, splits across 2 segments with 16000 soft/20000 hard
            let pcm = Data((0..<totalBytes).map { UInt8($0 & 0xff) })
            let simRec = Recorder()
            simRec.appendSimulatedPCM(pcm)
            let live = DoubaoLiveAudio(recorder: simRec)
            live.finish(byteCount: pcm.count, pcm: pcm)
            var collected = Data()
            var sawCatchUp6400 = false
            var offset = 0
            var segCount = 0
            while true {
                let res = try await live.sendSegment(from: offset, softMaxBytes: 16_000, hardMaxBytes: 20_000) { chunk, _ in
                    if chunk.count == 6_400 { sawCatchUp6400 = true }
                    collected.append(chunk)
                }
                segCount += 1
                offset = res.nextOffset
                if !res.moreAudio { break }
            }
            checks.append(("DoubaoLiveAudio.sendSegment paces catch-up in 6400B frames with zero byte loss across segments",
                           sawCatchUp6400 && segCount == 2 && collected == pcm))
        }
        lock.withLock { recoveryChecks = checks }
    }
    check("the Doubao recovery tests complete", pumpLive { lock.withLock { recoveryChecks != nil } })
    for (label, passed) in lock.withLock({ recoveryChecks ?? [] }) { check(label, passed) }
    recovery.cancel()
}

// MARK: 11. Recorder live level - voice-band FFT and RMS without a microphone

do {
    let sampleRate = 48_000.0
    let samplesPerTick = 2_400
    func tone(_ meter: VoiceCaptureMeter, hz: Double, amplitude: Float, ticks: Int) {
        meter.append(count: ticks * samplesPerTick) {
            amplitude * Float(sin(2 * .pi * hz * Double($0) / sampleRate))
        }
    }
    if let quiet = VoiceCaptureMeter(sampleRate: sampleRate), let loud = VoiceCaptureMeter(sampleRate: sampleRate),
       let hiss = VoiceCaptureMeter(sampleRate: sampleRate), let background = VoiceCaptureMeter(sampleRate: sampleRate) {
        tone(quiet, hz: 440, amplitude: 0.012, ticks: 5)
        tone(loud, hz: 440, amplitude: 0.12, ticks: 5)
        tone(hiss, hz: 3_000, amplitude: 0.8, ticks: 5)
        check("voice band preserves quiet speech and distinguishes louder speech",
              quiet.level > 0.25 && quiet.level < loud.level && loud.level <= 1)
        checkEq("strong sound outside the voice band is suppressed", hiss.level, 0)
        tone(background, hz: 440, amplitude: 0.022, ticks: 10)
        check("a new steady noise begins above the floor", background.level > 0)
        tone(background, hz: 440, amplitude: 0.022, ticks: 100)
        checkEq("the adaptive floor absorbs sustained background noise", background.level, 0)
        tone(background, hz: 660, amplitude: 0.09, ticks: 6)
        check("speech above the adapted floor still triggers the capsule", background.level > 0.5)
        tone(loud, hz: 440, amplitude: 0, ticks: 25)
        checkEq("a quiet pause clears the smoothed capture level", loud.level, 0)
    } else {
        check("system FFT setup is available", false)
    }
    checkEq("recorder smoothing attack weight", Recorder.levelAttack, 0.6)
    checkEq("recorder smoothing release weight", Recorder.levelRelease, 0.3)
    checkEq("recorder smoothing attacks fast (0.6 of a rise)", Recorder.smoothLevel(previous: 0, sample: 1), 0.6)
    checkEq("recorder smoothing releases 0.7 previous", Recorder.smoothLevel(previous: 1, sample: 0), 0.7)
    checkEq("recorder smoothing clamps negative input", Recorder.smoothLevel(previous: 1, sample: -5), 0.7)
    checkEq("recorder smoothing survives nan input", Recorder.smoothLevel(previous: 0.5, sample: Float.nan), 0.35)
    checkEq("recorder clamp nan", Recorder.clampLevel(Float.nan), 0)
    checkEq("recorder clamp infinity", Recorder.clampLevel(Float.infinity), 0)
    checkEq("recorder clamp negative", Recorder.clampLevel(-0.4), 0)
    checkEq("recorder clamp above one", Recorder.clampLevel(1.4), 1)
    // loudness: linear RMS -> 0...1 on a decibel scale
    checkEq("loudness of silence", Recorder.loudness(rms: 0), 0)
    checkEq("loudness of nan", Recorder.loudness(rms: Float.nan), 0)
    checkEq("loudness below the noise floor", Recorder.loudness(rms: 0.001), 0)
    checkEq("loudness at full scale", Recorder.loudness(rms: 1), 1)
    check("loudness at the ceiling reads as one",
          abs(Recorder.loudness(rms: Float(pow(10.0, Double(Recorder.loudnessCeilingDb) / 20))) - 1) < 0.001)
    check("loudness grows with the voice",
          Recorder.loudness(rms: 0.005) < Recorder.loudness(rms: 0.02)
          && Recorder.loudness(rms: 0.02) < Recorder.loudness(rms: 0.08))
    check("ordinary speech (-30 dBFS) lands mid-scale, not near zero",
          (0.45...0.75).contains(Recorder.loudness(rms: 0.0316)))

    let idle = Recorder()
    checkEq("recorder level starts at zero", idle.level(), 0)
    checkEq("recorder level is stable before any capture", idle.level(), 0)

    if let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
       let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 1600) {
        buf.frameLength = 1600
        if let data = buf.floatChannelData {
            for i in 0..<1600 { data[0][i] = 0 }
        }
        checkEq("rms of silence is zero", Recorder.rms(of: buf), 0)
        if let data = buf.floatChannelData {
            for i in 0..<1600 {
                data[0][i] = Float(sin(2.0 * Double.pi * 440.0 * Double(i) / 16000.0))
            }
        }
        let sine = Recorder.rms(of: buf)
        print("rms -> full-scale 440 Hz sine = " + String(sine) + " (expected ~0.7071)")
        check("rms of a full-scale sine is ~0.7071", abs(sine - 0.7071) < 0.01, "rms=" + String(sine))
        if let data = buf.floatChannelData {
            for i in 0..<1600 { data[0][i] = Float.nan }
        }
        checkEq("rms ignores non-finite samples", Recorder.rms(of: buf), 0)
    } else {
        check("rms float fixture", false, "could not create AVAudioPCMBuffer")
    }

    if let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
       let empty = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 64) {
        empty.frameLength = 0
        checkEq("rms of an empty buffer is zero", Recorder.rms(of: empty), 0)
    }

    if let fmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false),
       let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 800) {
        buf.frameLength = 800
        if let data = buf.int16ChannelData {
            for i in 0..<800 { data[0][i] = 16384 }
        }
        let half = Recorder.rms(of: buf)
        check("rms reads int16 buffers (0.5 full scale)", abs(half - 0.5) < 0.001, "rms=" + String(half))
    }
}

// MARK: 12. RecordingBar panel - focus contract and idle invisibility (real panel, never shown)

do {
    let bar = RecordingBar()
    checkEq("pill is off screen while idle", bar.isVisible, false)
    checkEq("pill phase is hidden while idle", bar.phase, RecordingBarModel.Phase.hidden)

    let policy = bar.focusPolicy
    check("pill panel is non-activating", policy.nonactivating)
    check("pill panel becomes key only if needed", policy.becomesKeyOnlyIfNeeded)
    check("pill panel is a floating panel", policy.floatingPanel)
    check("pill panel floats at status-bar level", policy.level >= Int(NSWindow.Level.floating.rawValue),
          "level=" + String(policy.level))
    check("pill panel joins all spaces", policy.joinsAllSpaces)
    check("pill panel shows over full-screen apps", policy.fullScreenAuxiliary)
    check("pill panel can never become key, so a paste never lands in it", !policy.canBecomeKey)
    check("pill panel can never become main", !policy.canBecomeMain)
    check("pill panel reports itself off screen", !policy.onScreen)

    var cancelFired = false
    bar.onCancel = { cancelFired = true }
    check("pill cancel hook is inert without a press", !cancelFired)
    bar.hide()
    checkEq("pill stays off screen after hide", bar.isVisible, false)
}

// MARK: 13. field context travels as base64 JSON in x-voice-context

state.mode = "health"
do {
    let context = FieldContext(before: "Hi 张伟，", selected: "", after: "", windowTitle: "New Message")
    _ = try client.dictateSync(wav: wav, language: "zh", appBundleId: "com.apple.mail", strength: "prompt",
                               fieldContext: context.encoded())
    let header = state.lastRequest?.header("x-voice-context") ?? ""
    let decoded = Data(base64Encoded: header).flatMap { try? JSONDecoder().decode(FieldContext.self, from: $0) }
    checkEq("context header decodes to the field context", decoded, context)
    _ = try client.dictateSync(wav: wav, language: "zh", appBundleId: "com.apple.mail", strength: "prompt")
    checkEq("no context means no header", state.lastRequest?.header("x-voice-context") ?? "", "")
    checkEq("empty context encodes to nothing", FieldContext(before: "", selected: "", after: "", windowTitle: "").encoded(), nil)
    let huge = Data(repeating: 65, count: ServiceClient.maxContextHeaderBytes)
    checkEq("oversized context is dropped, not truncated", ServiceClient.encodeContextHeader(huge), nil)
    checkEq("text inputs supply cursor context", FieldContextReader.isTextFieldRole("AXTextArea"), true)
    checkEq("text fields supply cursor context", FieldContextReader.isTextFieldRole("AXTextField"), true)
    checkEq("non-input chat groups do not supply cursor context", FieldContextReader.isTextFieldRole("AXGroup"), false)
} catch {
    check("field context header", false, String(describing: error))
}

// MARK: 14. Fn single-press recogniser

do {
    // 🌐 gate: a tap that switched the keyboard input source must not start a dictation
    check("fn gate starts when the input source is unchanged",
          FnTapGate.shouldStart(sourceAtPress: "com.apple.keylayout.US", sourceAfter: "com.apple.keylayout.US"))
    check("fn gate refuses when the tap switched the input source",
          !FnTapGate.shouldStart(sourceAtPress: "com.apple.keylayout.US", sourceAfter: "com.apple.inputmethod.SCIM.ITABC"))
    check("fn gate never blocks when the source is unknown",
          FnTapGate.shouldStart(sourceAtPress: nil, sourceAfter: "x") && FnTapGate.shouldStart(sourceAtPress: "x", sourceAfter: nil))
    check("fn gate waits briefly, well under half a second", FnTapGate.settleSeconds > 0 && FnTapGate.settleSeconds < 0.5)
    checkEq("Fn configured as Do Nothing has no artificial delay", FnTapGate.delay(systemUsageType: 0), 0)
    checkEq("HIToolbox AppleFnUsageType overrides missing global preference",
            FnTapGate.delay(systemUsageType: FnTapGate.resolveUsageType(hitoolbox: 0, global: nil)), 0)
    checkEq("global AppleFnUsageType remains a fallback when HIToolbox is unset",
            FnTapGate.delay(systemUsageType: FnTapGate.resolveUsageType(hitoolbox: nil, global: 0)), 0)
    checkEq("Fn input switching keeps its observation window", FnTapGate.delay(systemUsageType: 1), FnTapGate.settleSeconds)
    checkEq("unknown Fn settings retain input-switch protection", FnTapGate.delay(systemUsageType: nil), FnTapGate.settleSeconds)
    var fn = FnTapDetector()
    let fnStart: TimeInterval = 120
    fn.fnDown(at: fnStart, otherModifiersHeld: false)
    check("fn fires on releasing a clean press", fn.fnUp(at: fnStart + 0.2))
    fn.fnDown(at: fnStart, otherModifiersHeld: false)
    check("a clean fn release can start dictation after one second", fn.fnUp(at: fnStart + 1.0))
    fn.fnDown(at: fnStart, otherModifiersHeld: false)
    check("a chord stays eligible before the two-second deadline", fn.allowsChord(at: fnStart + 1.8))
    check("an expired fn press cannot trigger a chord", !fn.allowsChord(at: fnStart + 2.1))
    check("releasing a timed-out fn press does nothing", !fn.fnUp(at: fnStart + 2.2))
    fn.fnDown(at: fnStart, otherModifiersHeld: false)
    fn.otherInput()
    check("fn + another key is a chord, not a tap", !fn.fnUp(at: fnStart + 0.2))
    fn.fnDown(at: fnStart, otherModifiersHeld: true)
    check("⌘Fn is not a tap", !fn.fnUp(at: fnStart + 0.1))
    check("an Fn release without a press does nothing", !fn.fnUp(at: fnStart))
    fn.otherInput()
    fn.fnDown(at: fnStart, otherModifiersHeld: false)
    check("keys typed before Fn do not spoil the next tap", fn.fnUp(at: fnStart + 0.3))

    var harness = FnSpaceGesture()
    func fnChanged(_ down: Bool, _ time: TimeInterval) -> FnSpaceGesture.Result {
        harness.fnChanged(down: down, at: time)
    }
    func spaceChanged(_ down: Bool, _ time: TimeInterval, repeated: Bool = false) -> FnSpaceGesture.Result {
        harness.spaceChanged(down: down, repeated: repeated, canStart: true, otherModifiersHeld: false, at: time)
    }

    _ = fnChanged(true, 10)
    checkEq("Fn+Space opens on key down", spaceChanged(true, 10.3), .pressed)
    checkEq("Space autorepeat keeps the existing panel", spaceChanged(true, 10.8, repeated: true), .consumed)
    checkEq("releasing Space first keeps the panel open past the decision window", spaceChanged(false, 13), .consumed)
    checkEq("releasing Fn last closes the panel", fnChanged(false, 13.1), .released(consumingSpace: false))
    check("Fn+Space completion suppresses bare Fn dictation", harness.endFnGesture())

    _ = fnChanged(true, 20)
    checkEq("a fresh Fn+Space reopens the panel", spaceChanged(true, 20.1), .pressed)
    checkEq("releasing Fn first keeps the panel open", fnChanged(false, 20.2), .pass)
    check("releasing Fn first suppresses bare Fn dictation", harness.endFnGesture())
    checkEq("releasing Space last closes the panel and consumes the key-up", spaceChanged(false, 20.3),
            .released(consumingSpace: true))
    checkEq("a duplicate Space release cannot dismiss the panel twice", spaceChanged(false, 20.4), .pass)

    _ = fnChanged(true, 30)
    _ = spaceChanged(true, 30.1)
    _ = spaceChanged(false, 30.2)
    checkEq("Space can be pressed again while Fn keeps the panel open", spaceChanged(true, 30.3), .consumed)
    checkEq("releasing Fn now leaves the panel open while Space is down", fnChanged(false, 30.4), .pass)
    checkEq("releasing the re-pressed Space closes the panel", spaceChanged(false, 30.5), .released(consumingSpace: true))
    _ = harness.endFnGesture()
    _ = fnChanged(true, 40)
    checkEq("Fn+Space still requires the two-second decision window", spaceChanged(true, 42.1), .pass)
}

// MARK: 15. update offers and progress

do {
    let signed = "designated => identifier \"com.dsh.voice\" and certificate leaf = H\"0123456789abcdef\""
    let other = "designated => identifier \"com.dsh.voice\" and certificate leaf = H\"fedcba9876543210\""
    let adhoc = "designated => cdhash H\"0123456789abcdef\""
    let selfSigned = "designated => identifier \"com.dsh.voice\" and anchor = H\"0123456789abcdef\""
    check("same stable signing identity can bypass local re-signing", Updater.canKeepSignature(current: signed, update: signed))
    check("same self-signed anchor can bypass local re-signing", Updater.canKeepSignature(current: selfSigned, update: selfSigned))
    check("a different self-signed anchor cannot bypass local re-signing", !Updater.canKeepSignature(current: selfSigned, update: selfSigned + "00"))
    check("an ad-hoc signature cannot bypass local re-signing", !Updater.canKeepSignature(current: adhoc, update: adhoc))
    check("a different certificate cannot bypass local re-signing", !Updater.canKeepSignature(current: signed, update: other))
    check("a missing update identity cannot bypass local re-signing", !Updater.canKeepSignature(current: signed, update: nil))
    check("a missing current identity cannot bypass local re-signing", !Updater.canKeepSignature(current: nil, update: signed))
    check("publisher-signed installs never ask for the local signing key",
          !Updater.permitsLocalResigning(current: signed, certificateName: "TypeLeast Publisher Signing"))
    check("legacy local-certificate installs can keep their local identity",
          Updater.permitsLocalResigning(current: selfSigned, certificateName: Updater.signingIdentity))
    check("ad-hoc installs can make their initial transition to a stable identity",
          Updater.permitsLocalResigning(current: adhoc, certificateName: nil))
    // The update offer rule and the ring's steps.
    check("a quiet check offers a new version once", Updater.shouldOffer(latest: "1.18.0", offered: nil, interactive: false, busy: false))
    check("…not again", !Updater.shouldOffer(latest: "1.18.0", offered: "1.18.0", interactive: false, busy: false))
    check("…nor while dictating or Prompt Beta is open", !Updater.shouldOffer(latest: "1.18.0", offered: nil, interactive: false, busy: true))
    check("asking by hand always offers", Updater.shouldOffer(latest: "1.18.0", offered: "1.18.0", interactive: true, busy: true))
    checkEq("four update steps", UpdateStage.steps, ["下载", "校验", "签名", "安装"])
    checkEq("each stage has its step", [UpdateStage.preparing, .downloading(received: 1, total: 2, source: "GitHub"), .verifying, .signing, .installing].map(\.step), [0, 0, 1, 2, 3])
    checkEq("the amount under the percentage", UpdateStage.downloading(received: 33 << 20, total: 52 << 20, source: "GitHub").amount, "33.0 / 52.0 MB")
    checkEq("no amount outside the download", UpdateStage.signing.amount, nil)

    // Update progress text.
    checkEq("download progress is a fraction", UpdateStage.downloading(received: 25 << 20, total: 50 << 20, source: "GitHub").fraction, 0.5)
    checkEq("an unknown size shows a moving bar", UpdateStage.downloading(received: 1, total: nil, source: "GitHub").fraction, nil)
    checkEq("later stages show a moving bar", UpdateStage.signing.fraction, nil)
    check("the download line shows megabytes and the source", UpdateStage.downloading(received: 25 << 20, total: 50 << 20, source: "ghfast.top").label.contains("25.0 / 50.0") && UpdateStage.downloading(received: 1, total: 2, source: "ghfast.top").label.contains("ghfast.top"))
    let official = URL(string: "https://github.com/FlaxXTT/Typeleast/releases/download/v1.17.8/TypeLeast-1.17.8-macOS-AppleSilicon.zip")!
    let auto = UpdateSources.list(for: official, mode: "auto")
    checkEq("auto tries GitHub first", auto.first?.1, "GitHub")
    checkEq("…then mirrors with the full GitHub address", auto.dropFirst().first?.0.absoluteString, "https://ghfast.top/" + official.absoluteString)
    checkEq("mirrors-first ends with GitHub", UpdateSources.list(for: official, mode: "mirror").last?.1, "GitHub")
    checkEq("GitHub only means one source", UpdateSources.list(for: official, mode: "github").count, 1)
    checkEq("other addresses are never sent to a mirror", UpdateSources.list(for: URL(string: "https://example.com/x.zip")!, mode: "mirror").count, 1)
    let futureName = Updater.assetName(version: "1.25.0", arch: "arm64")
    let future = URL(string: "https://github.com/FlaxXTT/Typeleast/releases/download/v1.25.0/" + futureName)!
    for mode in UpdateSources.modes {
        check("every \(mode) update source uses the macOS 14 archive", UpdateSources.list(for: future, mode: mode).allSatisfy {
            $0.0.absoluteString.hasSuffix("/" + futureName) && !$0.0.absoluteString.hasSuffix("/TypeLeast-1.25.0-macOS-AppleSilicon.zip")
        })
    }
}

// MARK: 16. rich list pasting and pill sizing

do {
    // The named pasteboard requires a live macOS desktop session.
    if ProcessInfo.processInfo.environment["TYPELEAST_TEST_PASTEBOARD"] == "1" {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let inserter = Inserter(pasteboard: board)
        let richText = Data("{\\rtf1 previous}".utf8)
        let saved = NSPasteboardItem()
        saved.setString("previous copy", forType: .string)
        saved.setData(richText, forType: .rtf)
        board.clearContents()
        check("fixture writes plain and rich text to an isolated pasteboard", board.writeObjects([saved]))

        if let first = inserter.beginTemporaryPaste("听写\n第二行"),
           let staged = board.pasteboardItems?.first {
            checkEq("the regular paste action can read the staged multiline text", board.string(forType: .string), "听写\n第二行")
            check("temporary paste marks TransientType to skip clipboard history", staged.types.contains(Inserter.transientType))
            check("temporary paste marks ConcealedType to skip clipboard history", staged.types.contains(Inserter.concealedType))
            check("temporary paste marks AutoGeneratedType to skip clipboard history", staged.types.contains(Inserter.autoGeneratedType))
            check("a second temporary paste cannot snapshot the first one", inserter.beginTemporaryPaste("second paste") == nil)
            let republished = NSPasteboardItem()
            for type in staged.types {
                if let data = staged.data(forType: type) { republished.setData(data, forType: type) }
            }
            let originalCount = board.changeCount
            board.clearContents()
            check("republishing the same item changes the pasteboard count", board.writeObjects([republished]) && board.changeCount != originalCount)
            inserter.finishTemporaryPaste(first)
            checkEq("cleanup restores the old plain text after the counter changes", board.string(forType: .string), "previous copy")
            checkEq("cleanup restores the original rich-text data", board.data(forType: .rtf), richText)
            check("restored clipboard marks TransientType to avoid duplicate history entries",
                  board.pasteboardItems?.first?.types.contains(Inserter.transientType) == true)
        } else {
            check("temporary multiline paste can be staged", false)
        }

        if let first = inserter.beginTemporaryPaste("same text") {
            board.clearContents()
            board.setString("same text", forType: .string)
            inserter.finishTemporaryPaste(first)
            checkEq("a fresh user copy survives cleanup even when its text matches", board.string(forType: .string), "same text")
        } else {
            check("temporary text can be staged before a user copy", false)
        }

        board.clearContents()
        if let first = inserter.beginTemporaryPaste("first") {
            inserter.finishTemporaryPaste(first)
            check("cleanup returns an initially empty pasteboard to empty", board.pasteboardItems?.isEmpty ?? true)
            if inserter.beginTemporaryPaste("second") != nil {
                inserter.finishTemporaryPaste(first)
                checkEq("a stale cleanup callback cannot clear a newer paste", board.string(forType: .string), "second")
                inserter.finishTemporaryPaste()
                check("quit cleanup clears the pending temporary item", board.pasteboardItems?.isEmpty ?? true)
            } else {
                check("a new paste can be staged after cleanup", false)
            }
        } else {
            check("text can be staged with an empty pasteboard", false)
        }
    }

    checkEq("a list after text on the same line starts on a new line", Inserter.separatingList("1. 第一项\n2. 第二项", before: "他说的话"), "\n1. 第一项\n2. 第二项")
    checkEq("…and after text that could not be read", Inserter.separatingList("1、第一项", before: nil), "\n1、第一项")
    checkEq("a list at the start of a line is left alone", Inserter.separatingList("1. 第一项", before: "上一段\n"), "1. 第一项")
    checkEq("…as is a list in an empty field", Inserter.separatingList("- 第一项", before: ""), "- 第一项")
    checkEq("a bullet after text starts on a new line", Inserter.separatingList("- 第一项", before: "前文"), "\n- 第一项")
    checkEq("ordinary text is never moved", Inserter.separatingList("2026 年的计划", before: "他说的话"), "2026 年的计划")
    checkEq("…nor a decimal at the start", Inserter.separatingList("3.5 万元的预算", before: "他说的话"), "3.5 万元的预算")
    checkEq("delivery: a terminal gets one line, never a list break",
            Delivery.prepare("1. 第一项\n2. 第二项", appBundleId: "com.apple.Terminal", field: nil), "1. 第一项 2. 第二项")
    checkEq("delivery: elsewhere a list after unread text starts on a new line",
            Delivery.prepare("1. 第一项", appBundleId: "com.apple.Notes", field: nil), "\n1. 第一项")
    checkEq("selection: Chinese goes to the translate target", SelectionTranslator.target(for: "今天开会", preferred: "en"), "en")
    checkEq("selection: English with an English target comes back in Chinese", SelectionTranslator.target(for: "Ship it today", preferred: "en"), "zh")
    checkEq("selection: with a Chinese target, Chinese goes to English", SelectionTranslator.target(for: "今天开会", preferred: "zh"), "en")
    checkEq("selection: with a Chinese target, English goes to Chinese", SelectionTranslator.target(for: "Ship it today", preferred: "zh"), "zh")
    checkEq("selection: other targets are kept", SelectionTranslator.target(for: "Ship it today", preferred: "ja"), "ja")
    checkEq("Quick Translate keeps its English name", SelectionTranslator.featureName, "Quick Translate")
    checkEq("the shortcut starts English spoken translation when nothing is selected",
            TranslationShortcutAction.resolve(selection: nil, speechTarget: "en", selectionTarget: "ja"), .speech(target: "en"))
    checkEq("whitespace alone is not a translation selection",
            TranslationShortcutAction.resolve(selection: " \n", speechTarget: "en", selectionTarget: "ja"), .speech(target: "en"))
    checkEq("selected text uses its independent target and does not start recording",
            TranslationShortcutAction.resolve(selection: "今天开会", speechTarget: "en", selectionTarget: "ja"), .selectedText(target: "ja"))
    checkEq("the shortcut translates English selections back to Chinese when the target follows English",
            TranslationShortcutAction.resolve(selection: "Ship it today", speechTarget: "en", selectionTarget: "en"), .selectedText(target: "zh"))
    let translatedPreview = DictateResponse(text: "Send the report tomorrow.", raw: "明天发送报告。", fallback: false)
    checkEq("the translation panel exclusively shows translated text",
            DictationController.TranslationPreview.result(.success(translatedPreview)), .done("Send the report tomorrow."))
    let failedPreview = DictateResponse(text: "明天发送报告。", raw: "明天发送报告。", fallback: true)
    checkEq("a translation failure does not present the source as a successful translation",
            DictationController.TranslationPreview.result(.success(failedPreview)),
            .failed(ServiceError.translationFailed(reason: nil).description, partial: nil))
    let partialPreview = TranslationProgress(text: "Send the report", completed: 1, total: 2)
    let partialError = ServiceError.translationIncomplete(partialPreview)
    checkEq("the translation panel can show a partial translation with its error",
            DictationController.TranslationPreview.result(.failure(partialError)), .failed(partialError.description, partial: partialPreview.text))
    check("ordinary dictation stays eligible for history",
          DictationController.keepsHistory(translateTo: nil, response: translatedPreview))
    check("an explicit voice or selection translation skips history even if it returns the source",
          !DictationController.keepsHistory(translateTo: "en", response: failedPreview))
    var markedTranslation = translatedPreview
    markedTranslation.task = "translation"
    check("a response marked as translation skips history without a saved target",
          !DictationController.keepsHistory(translateTo: nil, response: markedTranslation))
    markedTranslation.task = nil
    markedTranslation.translated = "en"
    check("an older response with only a translation language also skips history",
          !DictationController.keepsHistory(translateTo: nil, response: markedTranslation))
    checkEq("a mixed selection adds Han characters and English words into one count",
            RecordingBarFormat.selectionCount("你好，TypeLeast is ready! 123 👋"), "5 words")
    checkEq("supplementary Han characters count once",
            RecordingBarFormat.selectionCount("𠮷，。"), "1 words")
    checkEq("contractions, compounds and accented words each count once",
            RecordingBarFormat.selectionCount("don't re-enter cafe\u{0301}"), "3 words")
    checkEq("numbers, punctuation and emoji are excluded from the selection count",
            RecordingBarFormat.selectionCount("42 · @# 🧪"), "0 words")
    checkEq("a rebuilt field: the cursor is found by the text around it", CaretAnchor.locate(before: "你好，", after: "世界", in: "前面的字你好，世界"), 7)
    checkEq("…and in an empty field there is one place", CaretAnchor.locate(before: "", after: "", in: ""), 0)
    checkEq("…but not in a field with other text", CaretAnchor.locate(before: "", after: "", in: "别的内容"), nil)
    checkEq("…nor where that text is gone", CaretAnchor.locate(before: "你好，", after: "世界", in: "完全不同"), nil)
    checkEq("…nor where it is there twice", CaretAnchor.locate(before: "你好", after: "", in: "你好你好"), nil)
    check("the first cursor still holds when text after it changed",
          CaretAnchor.stillValid(before: "你好，", selected: "", value: "你好，世界又多了几个字", location: 3, length: 0))
    check("…and when the selection then is still there",
          CaretAnchor.stillValid(before: "你好，", selected: "世界", value: "你好，世界", location: 3, length: 2))
    check("an edit before the first cursor drops the anchor",
          !CaretAnchor.stillValid(before: "你好，", selected: "", value: "您好，世界", location: 3, length: 0))
    check("…as does an offset past the end",
          !CaretAnchor.stillValid(before: "", selected: "", value: "短", location: 5, length: 0))
    var m = RecordingBarModel()
    m.showRecording(destination: "x")
    let normal = PillView.width(for: m, limit: 120)
    m.update(level: 0.2, elapsed: 110)
    check("the pill widens for the last-seconds countdown", PillView.width(for: m, limit: 120) > normal)
    m.showResult(String(repeating: "很长的结果", count: 40), warning: false)
    check("a long result never exceeds the pill's maximum width", PillView.width(for: m, limit: 120) <= 360)
}

// MARK: 17. never paste into a different app; resting bar off by default

do {
    check("paste goes into the app the dictation started in",
          PasteTarget.matches(expected: "com.apple.Notes", frontmost: "com.apple.Notes"))
    check("no paste after switching to another app",
          !PasteTarget.matches(expected: "com.apple.Notes", frontmost: "com.googlecode.iterm2"))
    check("no paste when nothing is frontmost any more",
          !PasteTarget.matches(expected: "com.apple.Notes", frontmost: ""))
    check("an unknown starting app cannot be checked and is allowed",
          PasteTarget.matches(expected: "", frontmost: "com.apple.Notes"))
    UserDefaults.standard.removeObject(forKey: "ui.showIdleBar.v2")
    checkEq("the resting voice bar is off by default", Settings.shared.showIdleBar, false)
    UserDefaults.standard.removeObject(forKey: "voice.fieldContext")
    checkEq("reading the field around the cursor is off by default", Settings.shared.readFieldContext, false)
}

// MARK: 18. own API key: route header, model list, URL rules, completeness

do {
    let route = LLMRoute(baseURL: "https://api.example.com/v1", model: "chat-model", apiKey: "sk-test")
    let header = ServiceClient.encodeRouteHeader(route) ?? ""
    let decoded = Data(base64Encoded: header).flatMap { try? JSONDecoder().decode(LLMRoute.self, from: $0) }
    checkEq("route header decodes to the route", decoded, route)
    checkEq("no route means no header", ServiceClient.encodeRouteHeader(nil), nil)
    let body = Data(#"{"object":"list","data":[{"id":"b-model"},{"id":"a-model"},{"x":1}]}"#.utf8)
    checkEq("model ids come sorted from /models", LLMCatalogModel.decode(body, baseURL: route.baseURL).map(\.id), ["a-model", "b-model"])
    checkEq("a malformed /models body gives no ids", LLMCatalogModel.decode(Data("nope".utf8), baseURL: route.baseURL), [])
    check("https base URLs may carry a key", LLMPreset.isAllowedBaseURL("https://api.deepseek.com/v1"))
    check("plain http to another host may not", !LLMPreset.isAllowedBaseURL("http://api.example.com/v1"))
    check("plain http to this Mac may (Ollama)", LLMPreset.isAllowedBaseURL("http://127.0.0.1:11434/v1"))
    check("every preset except custom has a usable base URL",
          LLMPreset.all.filter { $0.id != "custom" }.allSatisfy { LLMPreset.isAllowedBaseURL($0.baseURL) })

    // Never the real Keychain: a test must not read (or prompt for) the user's key.
    KeychainStore.stub = [:]
    let s = Settings.shared
    s.llmPresetID = "ollama"
    s.llmModel = ""
    checkEq("an incomplete route is not used", s.activeLLMRoute, nil)
    s.llmModel = "qwen2.5:7b"
    checkEq("a complete keyless local route is used", s.activeLLMRoute?.model, "qwen2.5:7b")
    checkEq("its base URL is the preset's", s.activeLLMRoute?.baseURL, "http://127.0.0.1:11434/v1")
    s.llmBaseURL = "http://example.com/v1"
    checkEq("an unsafe base URL disables the route", s.activeLLMRoute, nil)
    UserDefaults.standard.removeObject(forKey: "llm.baseURL.ollama")
    UserDefaults.standard.removeObject(forKey: "llm.model.ollama")
    s.llmPresetID = "deepseek"
    UserDefaults.standard.removeObject(forKey: "llm.model.deepseek")
    checkEq("no model yet means no route (dictation still works, unpolished)", s.activeLLMRoute, nil)
    UserDefaults.standard.set("maximal", forKey: "voice.strength")
    checkEq("a strength saved by an older build reads as natural cleanup", s.strength, "prompt")
    UserDefaults.standard.removeObject(forKey: "voice.strength")
    checkEq("three cleanup modes are offered", VoiceStrength.allCases.map(\.rawValue), ["concise", "prompt", "promptbeta"])
    UserDefaults.standard.set("off", forKey: "voice.strength")
    checkEq("retired verbatim setting reads as natural cleanup", s.strength, "prompt")
    for retired in ["promptbrief", "promptify"] {
        UserDefaults.standard.set(retired, forKey: "voice.strength")
        checkEq("the retired prompt-mode tier " + retired + " reads as concise", s.strength, "concise")
    }
    UserDefaults.standard.removeObject(forKey: "voice.strength")
}

// MARK: 19. the local service: finding Node.js, the ready line, model status

do {
    check("v22.11.0 parses", ServiceLocator.parseNodeVersion("v22.11.0\n").map { $0.major == 22 && $0.minor == 11 } == true)
    check("garbage is not a version", ServiceLocator.parseNodeVersion("node: command not found") == nil)
    check("Node 22 is supported", ServiceLocator.isSupported("v22.0.0"))
    check("Node 24 is supported", ServiceLocator.isSupported("v24.5.1"))
    check("Node 20 is too old", !ServiceLocator.isSupported("v20.18.0"))

    checkEq("the ready line gives the port",
            ServiceLocator.parseReadyLine(#"{"event":"ready","port":51234,"pid":4321,"version":"0.2.0"}"#), 51234)
    checkEq("a log line is not a ready line", ServiceLocator.parseReadyLine("[typeleast] listening"), nil)
    checkEq("a ready line without a valid port is ignored", ServiceLocator.parseReadyLine(#"{"event":"ready","port":0}"#), nil)

    let home = "/Users/someone"
    let listing: [String: [String]] = [
        home + "/.nvm/versions/node": ["v20.10.0", "v22.3.0", "v24.1.0", "notes.txt"],
        home + "/.local/share/fnm/node-versions": ["v22.12.0"],
    ]
    let candidates = ServiceLocator.nodeCandidates(home: home, list: { listing[$0] ?? [] })
    checkEq("Homebrew on Apple silicon is tried first", candidates.first, "/opt/homebrew/bin/node")
    let nvm = candidates.filter { $0.contains("/.nvm/") }
    checkEq("nvm versions are tried newest first", nvm.first, home + "/.nvm/versions/node/v24.1.0/bin/node")
    checkEq("non-version folders are skipped", nvm.count, 3)
    check("fnm installs are found", candidates.contains(home + "/.local/share/fnm/node-versions/v22.12.0/installation/bin/node"))
    checkEq("the system node is the last resort", candidates.last, "/usr/bin/node")

    let exists: (String) -> Bool = { $0 == "/App/Contents/Resources/service/bin/typeleast-service.mjs" || $0 == "/dev/service/bin/typeleast-service.mjs" }
    checkEq("the bundled service is used",
            ServiceLocator.serviceDirectory(resources: "/App/Contents/Resources", environment: [:], exists: exists),
            "/App/Contents/Resources/service")
    checkEq("an environment variable cannot replace the bundled service",
            ServiceLocator.serviceDirectory(resources: "/App/Contents/Resources", environment: ["TYPELEAST_SERVICE_DIR": "/dev/service"], exists: exists),
            "/App/Contents/Resources/service")
    checkEq("TYPELEAST_SERVICE_DIR is used when nothing is bundled (development)",
            ServiceLocator.serviceDirectory(resources: "/Other", environment: ["TYPELEAST_SERVICE_DIR": "/dev/service"], exists: exists),
            "/dev/service")
    let childEnv = ServiceLocator.serviceEnvironment(["PATH": "/usr/bin", "NODE_OPTIONS": "--require /tmp/x.js", "node_path": "/tmp",
                                                      "NODE_TLS_REJECT_UNAUTHORIZED": "0", "DYLD_INSERT_LIBRARIES": "/tmp/x.dylib",
                                                      "NODE_EXTRA_CA_CERTS": "/etc/ca.pem", "TYPELEAST_HOME": "/tmp/h", "HTTPS_PROXY": "http://p"])
    checkEq("the service environment drops code-loading variables",
            childEnv.keys.sorted(), ["HTTPS_PROXY", "NODE_EXTRA_CA_CERTS", "PATH", "TYPELEAST_HOME"])
    checkEq("no service folder is reported as nil",
            ServiceLocator.serviceDirectory(resources: "/Other", environment: [:], exists: exists), nil)

    checkEq("a release build's own Node.js is found",
            ServiceLocator.bundledNode(resources: "/App/Contents/Resources", exists: { $0 == "/App/Contents/Resources/node/bin/node" }),
            "/App/Contents/Resources/node/bin/node")
    checkEq("a build from source has no bundled Node.js",
            ServiceLocator.bundledNode(resources: "/App/Contents/Resources", exists: { _ in false }), nil)
    checkEq("first restart after one second", ServiceLocator.restartDelay(attempt: 1), 1)
    checkEq("restarts back off", ServiceLocator.restartDelay(attempt: 4), 30)
    checkEq("then it gives up and says why", ServiceLocator.restartDelay(attempt: 5), nil)
    var crashAttempt = 0
    for _ in 0..<5 { crashAttempt = ServiceLocator.nextRestartAttempt(previous: crashAttempt, readyFor: 2) }
    checkEq("five short-lived ready processes exhaust the restart allowance", ServiceLocator.restartDelay(attempt: crashAttempt), nil)
    checkEq("a stable service gets a fresh restart allowance", ServiceLocator.nextRestartAttempt(previous: crashAttempt, readyFor: 60), 1)

    let downloading = Data(#"{"ok":false,"service":"typeleast","speech":{"providerId":"sensevoice-local","phase":"downloading","ready":false,"download":{"received":60000000,"total":240000000},"modelBytes":241357257}}"#.utf8)
    let h = try? JSONDecoder().decode(HealthResponse.self, from: downloading)
    checkEq("health names the TypeLeast service", h?.service, "typeleast")
    check("download progress is decoded", h?.speech?.downloadFraction.map { abs($0 - 0.25) < 0.0001 } == true)
    checkEq("the model size is decoded", h?.speech?.modelBytes, 241357257)
    let missing = Data(#"{"ok":false,"speech":{"phase":"missing-model","ready":false}}"#.utf8)
    checkEq("missing models are recognised",
            (try? JSONDecoder().decode(HealthResponse.self, from: missing))?.speech?.modelsMissing, true)
    check("the state folder is TypeLeast's own",
          ServiceClient.stateDirectory.hasSuffix("/TypeLeast") || ProcessInfo.processInfo.environment["TYPELEAST_HOME"] != nil)
    check("the token lives in the state folder", ServiceClient().tokenPath.hasSuffix("TypeLeast/api-token") || ProcessInfo.processInfo.environment["TYPELEAST_HOME"] != nil)
}

// MARK: 21. the cue sounds are a soft 登登: low, quiet, rising to start and falling to stop
do {
    func samples(_ pcm: Data) -> [Int16] { pcm.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) } }
    let rate = Int(StartChime.sampleRate)
    /// Zero crossings over a window, as a rough pitch in Hz.
    func pitch(_ s: [Int16], from: Double, to: Double) -> Int {
        let part = Array(s[Int(from * Double(rate))..<Int(to * Double(rate))])
        var crossings = 0
        for i in 1..<part.count where (part[i - 1] < 0) != (part[i] < 0) { crossings += 1 }
        return Int(Double(crossings) / 2 / (to - from))
    }
    let start = samples(StartChime.pcm()), stop = samples(StartChime.stopPCM())
    check("the cues last under half a second", start.count == Int(Double(rate) * 0.46) && stop.count == start.count)
    let peak = start.map { abs(Int($0)) }.max() ?? 0
    check("the cues are audible but quiet", peak > 3000 && peak < Int(Int16.max) / 4)
    let low = pitch(start, from: 0.02, to: 0.08), high = pitch(start, from: 0.20, to: 0.28)
    check("the start cue rises", high > low)
    check("…and stays low, not shrill", low > 300 && high < 600)
    check("the stop cue falls", pitch(stop, from: 0.02, to: 0.08) > pitch(stop, from: 0.20, to: 0.28))
    let tail = start.suffix(rate / 100).map { abs(Int($0)) }.max() ?? 0
    check("the cues have died away by the end", tail < peak / 20)
    check("the cue is a valid WAV", Wav.parse(Wav.wrap(pcm: StartChime.pcm(), sampleRate: StartChime.sampleRate)) != nil)
}

// MARK: 22. in-app update: versions, the right download, checksums
do {
    checkEq("a leading v is dropped", Updater.version(fromTag: "v1.4.0\n"), "1.4.0")
    check("1.4.0 is newer than 1.3.0", Updater.isNewer("1.4.0", than: "1.3.0"))
    check("1.10.0 is newer than 1.9.3 (numbers, not text)", Updater.isNewer("1.10.0", than: "1.9.3"))
    check("the same version is not newer", !Updater.isNewer("1.3.0", than: "1.3.0"))
    check("1.3 equals 1.3.0", !Updater.isNewer("1.3", than: "1.3.0") && !Updater.isNewer("1.3.0", than: "1.3"))
    check("an older version is not offered", !Updater.isNewer("1.2.0", than: "1.3.0"))
    let testMacOS = OperatingSystemVersion(majorVersion: 13, minorVersion: 6, patchVersion: 1)
    check("a newer system requirement blocks an update", !Updater.supportsSystem(minimum: "14.0", current: testMacOS))
    check("a supported system requirement allows an update", Updater.supportsSystem(minimum: "13.6.1", current: testMacOS))
    check("missing or invalid system requirements block an update", !Updater.supportsSystem(minimum: nil, current: testMacOS) && !Updater.supportsSystem(minimum: "13.bad", current: testMacOS))
    checkEq("Apple silicon downloads the macOS 14 ZIP", Updater.assetName(version: "1.25.0", arch: "arm64"), "TypeLeast-1.25.0-macOS14-AppleSilicon.zip")
    check("future releases also differ from every old updater ZIP name", ["1.25.0", "2.0.0", "9.99.123"].allSatisfy {
        Updater.assetName(version: $0, arch: "arm64") != "TypeLeast-\($0)-macOS-AppleSilicon.zip"
    })
    let namesScript = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("scripts/package-names.sh").path
    for version in ["1.25.0", "2.0.0", "9.99.123"] {
        let packaged = Updater.run("/bin/bash", ["-c", "source \"$1\"; typeleast_macos_zip_name \"$2\" AppleSilicon", "test", namesScript, version])
        check("package and updater agree on the archive for \(version)", packaged.status == 0 &&
              packaged.out.trimmingCharacters(in: .whitespacesAndNewlines) == Updater.assetName(version: version, arch: "arm64"))
    }
    checkEq("Intel downloads the Intel zip", Updater.assetName(version: "1.4.0", arch: "x86_64"), "TypeLeast-1.4.0-macOS-Intel.zip")
    checkEq("Intel Macs get no new versions", Updater.intelDiscontinued(arch: "x86_64"), true)
    checkEq("Apple silicon keeps updating", Updater.intelDiscontinued(arch: "arm64"), false)
    let sums = "AAAA1111  TypeLeast-1.4.0-macOS-AppleSilicon.dmg\nbbbb2222  TypeLeast-1.4.0-macOS14-AppleSilicon.zip\ncccc3333 *TypeLeast-1.4.0-macOS-Intel.zip\n"
    checkEq("the current zip's manifest entry is found", Updater.checksum(for: "TypeLeast-1.4.0-macOS14-AppleSilicon.zip", in: sums), "bbbb2222")
    checkEq("the legacy name cannot be accepted from any mirror", Updater.checksum(for: "TypeLeast-1.4.0-macOS-AppleSilicon.zip", in: sums), nil)
    checkEq("binary-mode lines work too", Updater.checksum(for: "TypeLeast-1.4.0-macOS-Intel.zip", in: sums), "cccc3333")
    checkEq("a missing file has no hash", Updater.checksum(for: "other.zip", in: sums), nil)
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("typeleast-sha-" + UUID().uuidString)
    try? Data("abc".utf8).write(to: tmp)
    checkEq("SHA-256 of a file", try? Updater.sha256Hex(of: tmp), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    try? FileManager.default.removeItem(at: tmp)
}

// UI language and privacy regressions.
do {
    checkEq("invalid UI preference follows system", L10n.normalized("bad"), "system")
    checkEq("Chinese system uses Simplified Chinese", L10n.resolve("system", preferred: ["zh-Hant-TW"]), "zh-Hans")
    checkEq("other systems use English", L10n.resolve(nil, preferred: ["ja-JP"]), "en")
    checkEq("manual English overrides system", L10n.resolve("en", preferred: ["zh-CN"]), "en")
    checkEq("saved Traditional Chinese UI preference migrates", L10n.resolve("zh-Hant", preferred: ["en-US"]), "zh-Hans")
    checkEq("translated label", L10n.render("设置", arguments: [], language: "en"), "Settings")
    checkEq("the contact icon has a localized English label", L10n.render("联系我们", arguments: [], language: "en"), "Contact Us")
    checkEq("the concise translation setting has an English label",
            L10n.render("选中文本时显示。", arguments: [], language: "en"), "Appears beside selected text.")
    checkEq("content slots are not translated or expanded", L10n.render("常被识别成「{0}」", arguments: ["用户 {1}"], language: "en"), "Heard as “用户 {1}”")
    let previous = Settings.shared.interfaceLanguage
    Settings.shared.interfaceLanguage = "en"
    checkEq("language preference persists", UserDefaults.standard.string(forKey: L10n.preferenceKey), "en")
    checkEq("saving does not switch the running UI", L10n.language, "zh-Hans")
    Settings.shared.interfaceLanguage = previous
    check("URL credentials rejected", !LLMPreset.isAllowedBaseURL("https://someone:fake@api.example.com/v1"))
    check("URL query credentials rejected", !LLMPreset.isAllowedBaseURL("https://api.example.com/v1?key=fake"))
    checkEq("diagnostics omit raw error text", DiagnosticsLog.safeField("error", "fake-private-content"), "[omitted]")
    checkEq("diagnostics keep status", DiagnosticsLog.safeField("status", "-25293"), "-25293")
}

do {
    let catalog = try client.speechModelsSync()
    checkEq("catalog request path", state.lastRequest?.path, "/api/voice-polish/models")
    checkEq("catalog preserves selected default", catalog.activeModelId, "sensevoice-small")
    checkEq("catalog decodes installed model", catalog.models.first?.installed, true)
    let formatCatalog = try JSONDecoder().decode(SpeechModelCatalog.self, from: Data(#"{"activeModelId":"","models":[{"id":"qwen3-asr-1.7b-fp16","name":"Qwen3-ASR-1.7B","modelBytes":4731171333,"sourceUrl":"https://huggingface.co/example/model","licenseUrl":"https://example.com/license","canSetLanguage":true,"installed":false,"category":"primary","precision":"fp16","downloadable":true}]}"#.utf8))
    checkEq("no model is implicitly selected", formatCatalog.activeModelId, "")
    checkEq("model precision survives decoding", formatCatalog.models.first?.precision, "fp16")
    checkEq("model category survives decoding", formatCatalog.models.first?.category, "primary")
    _ = try client.localModelActionSync(path: "register-known", body: ["modelId": "sensevoice-small"])
    checkEq("known model configuration path", state.lastRequest?.path, "/api/voice-polish/models/register-known")
    checkEq("catalog waiting blocks repeat actions", catalog.operation?.running, true)
    try client.speechModelActionSync(id: "fun-asr-nano", download: true, endpoint: "https://mirror.example.com")
    checkEq("candidate download method", state.lastRequest?.method, "POST")
    let body = try JSONSerialization.jsonObject(with: state.lastRequest!.body) as! [String: Any]
    checkEq("candidate download identifies model", body["modelId"] as? String, "fun-asr-nano")
    checkEq("candidate download requests activation", body["activate"] as? Bool, true)
    checkEq("candidate download retains mirror", body["endpoint"] as? String, "https://mirror.example.com")
    try client.speechModelActionSync(id: "qwen3-asr-0.6b")
    checkEq("installed model activation method", state.lastRequest?.method, "PUT")
    checkEq("installed model activation path", state.lastRequest?.path, "/api/voice-polish/models/active")
    try client.speechModelActionSync(id: "fun-asr-nano", cancel: true)
    checkEq("candidate cancel method", state.lastRequest?.method, "POST")
    checkEq("candidate cancel path", state.lastRequest?.path, "/api/voice-polish/models/download/cancel")
    let status = try JSONDecoder().decode(SpeechStatus.self, from: Data(#"{"modelId":"fun-asr-nano","modelName":"Fun-ASR-Nano","ready":true,"canSetLanguage":true,"languages":["auto","zh","en","ja"]}"#.utf8))
    checkEq("health identifies actual recognizer", status.modelName, "Fun-ASR-Nano")
    checkEq("health exposes language capabilities", status.languages, ["auto", "zh", "en", "ja"])
    checkEq("natural cleanup English label", L10n.render("自然整理", arguments: [], language: "en"), "Natural")
} catch { check("speech model client contract", false, String(describing: error)) }

// MARK: 23. Prompt Beta: questions come back with a session; the answer carries it
do {
    let asked = try JSONDecoder().decode(DictateResponse.self, from: Data(#"{"text":"","raw":"r","fallback":false,"beta":{"sessionId":"s-1","questions":["给谁看？","要多长？"]}}"#.utf8))
    checkEq("questions are read", asked.betaQuestions, ["给谁看？", "要多长？"])
    checkEq("session id is read", asked.beta?.sessionId, "s-1")
    let done = try JSONDecoder().decode(DictateResponse.self, from: Data(###"{"text":"## 目标","raw":"r","fallback":false,"beta":{"issues":2,"patched":true}}"###.utf8))
    checkEq("a finished prompt has no questions", done.betaQuestions, [String]())
    let plain = try JSONDecoder().decode(DictateResponse.self, from: Data(#"{"text":"x","raw":"x","fallback":false}"#.utf8))
    checkEq("older services without beta still decode", plain.betaQuestions, [String]())
    state.mode = "health"
    _ = try? client.dictateSync(wav: wav, language: "zh", appBundleId: "com.apple.TextEdit", strength: "promptbeta", betaSession: "s-1")
    checkEq("the answer carries the session", state.lastRequest?.header("x-voice-beta-session"), "s-1")
    checkEq("Prompt Beta strength is sent", state.lastRequest?.header("x-voice-strength"), "promptbeta")
    _ = try? client.dictateSync(wav: wav, language: "zh", appBundleId: "com.apple.TextEdit", strength: "prompt")
    checkEq("ordinary dictation sends no session", state.lastRequest?.header("x-voice-beta-session"), "")
} catch {
    check("Prompt Beta decoding", false, String(describing: error))
}

// MARK: 24. the app's own menu bar: TypeLeast / Edit / Window, with the standard shortcuts
do {
    let menus = MainMenu()
    var opened = 0
    menus.openSettings = { opened += 1 }
    let bar = menus.build()
    checkEq("three menus in the menu bar", bar.menu.items.count, 3)
    checkEq("the window menu is handed back", bar.menu.items[2].submenu === bar.windows, true)
    func find(_ key: String, _ mask: NSEvent.ModifierFlags = .command) -> NSMenuItem? {
        bar.menu.items.compactMap(\.submenu).flatMap(\.items)
            .first { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == mask }
    }
    checkEq("⌘C copies via the first responder", find("c")?.action, #selector(NSText.copy(_:)))
    checkEq("⌘V pastes", find("v")?.action, #selector(NSText.paste(_:)))
    checkEq("⌘X cuts", find("x")?.action, #selector(NSText.cut(_:)))
    checkEq("⌘A selects all", find("a")?.action, #selector(NSText.selectAll(_:)))
    checkEq("⌘Z undoes", find("z")?.action, Selector(("undo:")))
    checkEq("⇧⌘Z redoes", find("z", [.command, .shift])?.action, Selector(("redo:")))
    checkEq("edit actions have no fixed target", find("v")?.target == nil, true)
    checkEq("⌘W closes the window", find("w")?.action, #selector(NSWindow.performClose(_:)))
    checkEq("⌘M minimises", find("m")?.action, #selector(NSWindow.performMiniaturize(_:)))
    checkEq("⌘H hides the app", find("h")?.action, #selector(NSApplication.hide(_:)))
    checkEq("⌥⌘H hides the others", find("h", [.command, .option])?.action, #selector(NSApplication.hideOtherApplications(_:)))
    checkEq("⌘Q and ⌘, are there", find("q") != nil && find(",") != nil, true)
    if let settings = find(","), let action = settings.action { _ = (settings.target as? NSObject)?.perform(action) }
    checkEq("⌘, opens settings", opened, 1)
}

// MARK: 25. 翻译 and 语言变体: headers, decoding, settings
do {
    state.mode = "health"
    _ = try? client.dictateSync(wav: wav, language: "zh", appBundleId: "com.apple.TextEdit", strength: "prompt",
                                translateTo: "en", variants: "zh=tw,en=gb")
    checkEq("the target language is sent", state.lastRequest?.header("x-voice-translate"), "en")
    checkEq("the variants are sent", state.lastRequest?.header("x-voice-variants"), "zh=tw,en=gb")
    _ = try? client.dictateSync(wav: wav, language: "zh", appBundleId: "com.apple.TextEdit", strength: "prompt")
    checkEq("ordinary dictation sends no target", state.lastRequest?.header("x-voice-translate"), "")
    let r = try JSONDecoder().decode(DictateResponse.self, from: Data(#"{"text":"Hello","raw":"你好","fallback":false,"translated":"en"}"#.utf8))
    checkEq("the translated language is read", r.translated, "en")
    let old = try JSONDecoder().decode(LocalHistoryEntry.self, from: Data(#"{"id":"a","ts":0,"language":"zh","strength":"prompt","raw":"r","text":"t","fallback":false,"inserted":true}"#.utf8))
    checkEq("older history entries still decode", old.translated, nil)
    let s = Settings.shared
    let saved = (s.zhVariant, s.translateTarget)
    s.zhVariant = "hans"
    checkEq("default variants send nothing", s.variantsHeader, nil)
    s.zhVariant = "tw"
    checkEq("a chosen variant makes the header", s.variantsHeader, "zh=tw")
    s.zhVariant = "nonsense"
    checkEq("an unknown variant reads as Simplified", s.zhVariant, "hans")
    s.translateTarget = "xx"
    checkEq("an unknown target reads as English", s.translateTarget, "en")
    checkEq("the translate shortcut defaults to Fn + Left Shift", HotKeyBinding.translateDefault.fnChord, .leftShift)
    s.zhVariant = saved.0; s.translateTarget = saved.1
} catch {
    check("translate decoding", false, String(describing: error))
}

/// Compare actual antialiased pixels, including rounded corners and fractional cell sizes.
@MainActor
func checkCadenceRim() {
    for scheme in [ColorScheme.light, .dark] {
        let width: CGFloat = scheme == .light ? 1 : 0.75
        for scale in [CGFloat(1), 2, 3] {
            func bitmap<V: View>(_ view: V) -> NSBitmapImageRep {
                let content = view.frame(width: 16.5, height: 16.5).padding(2)
                    .background(Color.black).environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: content)
                renderer.scale = scale
                return NSBitmapImageRep(cgImage: renderer.cgImage!)
            }
            func rgb(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) -> [Int] {
                var pixel = [Int](repeating: 0, count: 4)
                image.getPixel(&pixel, atX: x, y: y)
                return Array(pixel.prefix(3))
            }
            let shape = RoundedRectangle(cornerRadius: Theme.heatCellRadius, style: .continuous)
            let interior = bitmap(shape.inset(by: width).fill(.white))
            let empty = bitmap(CadenceSquare(fill: Theme.heatEmpty))
            let label = "\(scheme) at \(scale)x"
            for (level, color) in Theme.heat.enumerated() {
                let hidden = bitmap(CadenceSquare(fill: color, cover: 1))
                let partial = bitmap(CadenceSquare(fill: color, cover: 0.5))
                let shown = bitmap(CadenceSquare(fill: color))
                var cleanStart = true, stableRim = true
                for y in 0..<empty.pixelsHigh {
                    for x in 0..<empty.pixelsWide {
                        let neutral = rgb(empty, x, y)
                        if rgb(hidden, x, y) != neutral { cleanStart = false }
                        if rgb(interior, x, y)[0] == 0 {
                            if rgb(partial, x, y) != neutral || rgb(shown, x, y) != neutral { stableRim = false }
                        }
                    }
                }
                let c = empty.pixelsWide / 2
                check("Cadence level \(level + 1) starts entirely neutral in \(label)", cleanStart)
                check("Cadence level \(level + 1) stays inside the rim in \(label)", stableRim)
                let mid = rgb(partial, c, c)
                check("Cadence level \(level + 1) reveals its solid face in \(label)",
                      rgb(hidden, c, c) != mid && mid != rgb(shown, c, c))
            }
        }
    }
}

MainActor.assumeIsolated { checkCadenceRim() }

// MARK: 26. activity heatmap: counts per day, streaks, levels; never any text
do {
    let suite = "typeleast.tests.activity"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let log = ActivityLog(defaults: defaults, calendar: calendar)
    func day(_ d: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 10, day: d, hour: 12))! }
    checkEq("a new log is empty", log.activeDays, 0)
    log.seedIfNeeded(from: [(date: day(10), words: 30), (date: day(10), words: 5), (date: day(11), words: 8)])
    checkEq("seeding counts per day", log.day(day(10)), ActivityDay(dictations: 2, words: 35))
    log.seedIfNeeded(from: [(date: day(1), words: 1)])
    checkEq("seeding happens only once", log.day(day(1)).dictations, 0)
    log.record(words: 12, at: day(12))
    log.record(words: 3, at: day(14))
    log.record(words: 4, at: day(15))
    checkEq("active days", log.activeDays, 5)
    let today = log.streaks(today: day(15))
    checkEq("current streak ends today", today.current, 2)
    checkEq("longest streak", today.longest, 3)
    checkEq("a streak survives until the day is over", log.streaks(today: day(16)).current, 2)
    checkEq("and breaks after a missed day", log.streaks(today: day(17)).current, 0)
    checkEq("levels", [0, 1, 4, 10, 25].map(ActivityLog.level), [0, 1, 2, 3, 4])
    let reloaded = ActivityLog(defaults: defaults, calendar: calendar)
    checkEq("counts persist", reloaded.day(day(12)), ActivityDay(dictations: 1, words: 12))
    let stored = String(data: defaults.data(forKey: "voice.activity.v1") ?? Data(), encoding: .utf8) ?? ""
    checkEq("only dates and counts are stored", stored.contains("2026-10-12") && !stored.contains("text"), true)
    reloaded.clear()
    checkEq("clearing empties it", reloaded.activeDays, 0)
    defaults.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)
}

do {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: -8 * 3600)!
    let utc = ISO8601DateFormatter().date(from: "2026-11-25T02:00:00Z")!
    let suite = "typeleast-test-cadence-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let legacy = Data(#"{"2026-11-24":{"dictations":1,"words":100}}"#.utf8)
    defaults.set(legacy, forKey: "voice.activity.v1")
    let log = ActivityLog(defaults: defaults, calendar: calendar)
    checkEq("heatmap token counts use the displayed local day", log.dayKey(utc), "2026-11-24")
    checkEq("old activity without the language breakdown can show tokens", log.day(utc).estimatedTokens, 72)
    log.record(words: 110, latinWords: 10, at: utc)
    let reloaded = ActivityLog(defaults: defaults, calendar: calendar)
    checkEq("historic counts and new Latin words are combined without recounting", reloaded.day(utc).estimatedTokens, 156)
    checkEq("an empty day has zero tokens", ActivityDay().estimatedTokens, 0)
    log.clear()
    checkEq("clearing activity also clears derived tokens", log.day(utc).estimatedTokens, 0)

    var words = CadenceIdleWords()
    let firstCycle = (0..<20).map { _ in words.next() }
    let secondCycle = (0..<20).map { _ in words.next() }
    checkEq("idle Cadence words are unique within a cycle", Set(firstCycle).count, 20)
    checkEq("reshuffling uses the same vocabulary", Set(secondCycle), Set(firstCycle))
    check("idle Cadence words do not repeat across cycles", firstCycle.last != secondCycle.first)

    calendar.firstWeekday = 1
    let range = ActivityRange(endingOn: utc, calendar: calendar)
    let grid = ActivityHoverGrid(range: range, columnStep: 22, rowStep: 26, cellSize: 18, position: 0)
    let right = CGFloat(range.weekCount - 1) * 22
    let tuesday = CGPoint(x: right + 8, y: 2 * 26 + 8)
    checkEq("Cadence hover targets the actual date under the pointer", grid.cell(at: tuesday, calendar: calendar)?.date, range.today)
    checkEq("Cadence hover ignores the gaps", grid.cell(at: CGPoint(x: right - 2, y: tuesday.y), calendar: calendar), nil)
    checkEq("Cadence hover ignores cells after today", grid.cell(at: CGPoint(x: tuesday.x, y: tuesday.y + 26), calendar: calendar), nil)
    let earlier = ActivityHoverGrid(range: range, columnStep: 22, rowStep: 26, cellSize: 18, position: -4)
    let lastMonth = calendar.date(byAdding: .day, value: -28, to: range.today)
    checkEq("Cadence hover follows week navigation", earlier.cell(at: tuesday, calendar: calendar)?.date, lastMonth)
    let tip = ActivityHoverGrid.tipFrame(for: CGRect(x: right, y: 0, width: 18, height: 18),
        size: CGSize(width: 148, height: 55), in: CGSize(width: right + 18, height: 200))
    check("the tooltip fits and stays clear of the hovered corner", tip.minY > 18 && tip.maxX <= right + 18, "\(tip)")

    let tracker = ActivityHoverView(frame: CGRect(x: 0, y: 0, width: 400, height: 180))
    var pointer: CGPoint?
    tracker.onPoint = { pointer = $0 }
    tracker.updateTrackingAreas()
    let motion = NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: 50, y: 75), modifierFlags: [],
                                    timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
    tracker.mouseMoved(with: motion)
    check("the native Cadence tracking view forwards mouse movement", pointer != nil)
    tracker.mouseExited(with: motion)
    checkEq("the native Cadence tracking view clears the hover on exit", pointer, nil)
}

do {
    let size = CGSize(width: 100, height: 32)
    let feedback = ControlHoverFeedback.magnetic
    let corner = feedback.follow(CGPoint(x: 0, y: 0), in: size)
    check("magnetic feedback follows the pointer without exceeding two points",
          corner.width < 0 && corner.height < 0 && hypot(corner.width, corner.height) <= 2.001)
    checkEq("the center of a magnetic button adds no directional movement",
            feedback.follow(CGPoint(x: 50, y: 16), in: size), .zero)
    checkEq("ordinary feedback disregards pointer position",
            ControlHoverFeedback.standard.follow(CGPoint(x: 0, y: 0), in: size), .zero)

    let parent = NSView(frame: CGRect(x: 0, y: 0, width: 140, height: 60))
    let frame = CGRect(x: 12, y: 12, width: 100, height: 32)
    let button = NSButton(frame: frame)
    button.wantsLayer = true
    parent.addSubview(button)
    let edge = CGPoint(x: frame.midX, y: frame.minY + 0.25)
    check("a native button accepts its lower edge at rest", parent.hitTest(edge) === button)
    button.setControlLift(1)
    checkEq("native feedback preserves the button frame", button.frame, frame)
    check("a lifted native button still accepts its original lower edge", parent.hitTest(edge) === button)

    let card = CGRect(x: 0, y: 0, width: 100, height: 70)
    let tilt = HoverCardAngle(at: CGPoint(x: 1, y: 1), in: card, overControl: false)
    check("card tilt follows the pointer with a one-degree limit",
          tilt.pitch > 0 && tilt.yaw < 0 && hypot(tilt.pitch, tilt.yaw) <= 1.001)
    checkEq("card tilt pauses over a control",
            HoverCardAngle(at: CGPoint(x: 1, y: 1), in: card, overControl: true), HoverCardAngle())
    checkEq("card tilt is neutral outside the card",
            HoverCardAngle(at: CGPoint(x: 101, y: 35), in: card, overControl: false), HoverCardAngle())
}

func testHistoryDB(_ suite: String) -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("typeleast-test-\(getpid())-\(suite).sqlite")
}
func removeTestHistoryDB(_ suite: String) {
    let path = testHistoryDB(suite).path
    for name in [path, path + "-journal"] { try? FileManager.default.removeItem(atPath: name) }
}

// History moved from the preferences to SQLite.
do {
    KeychainStore.stub = [:]
    HistorySeal.reset()
    let suite = "typeleast.tests.sqlite"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)
    func entry(_ id: String, _ text: String, age: TimeInterval) -> LocalHistoryEntry {
        LocalHistoryEntry(id: id, ts: Date().addingTimeInterval(-age), app: "com.apple.Notes", language: "zh", strength: "prompt", raw: "原话" + text, text: text,
                          fallback: false, fallbackReason: nil, model: "m", msTotal: 5, audioPath: nil, inserted: true, seconds: 2)
    }
    let key = HistorySeal.key(create: true)!
    let old = [entry("b", "第二条机密", age: 10), entry("a", "第一条机密", age: 20)]
    defaults.set(HistorySeal.seal(try! JSONEncoder().encode(old), key: key)!, forKey: "voice.history.sealed.v1")
    defaults.set(HistorySeal.seal(Data("做仿真的人".utf8), key: key)!, forKey: "voice.profile.sealed.v1")
    let store = HistoryStore(defaults: defaults, databaseURL: testHistoryDB(suite))
    checkEq("the old sealed history moves to the database", store.entries.map(\.id), ["b", "a"])
    checkEq("the old copy is gone once saved", defaults.data(forKey: "voice.history.sealed.v1"), nil)
    checkEq("so is the old description", defaults.data(forKey: "voice.profile.sealed.v1"), nil)
    store.keepsNothing = { false }
    store.add(entry("c", "第三条机密", age: 0))
    store.update(id: "a") { $0.inserted = false }
    store.remove(id: "b")
    let again = HistoryStore(defaults: defaults, databaseURL: testHistoryDB(suite))
    checkEq("rows come back newest first", again.entries.map(\.id), ["c", "a"])
    checkEq("an update is saved", again.entries.last?.inserted, false)
    checkEq("the whole entry survives", again.entries.first?.raw, "原话第三条机密")
    let file = String(decoding: (try? Data(contentsOf: testHistoryDB(suite))) ?? Data(), as: UTF8.self)
    check("no words are in the file", !file.contains("机密") && !file.contains("原话") && !file.contains("仿真"))
    check("what can be queried is", file.contains("com.apple.Notes"))
    let mode = (try? FileManager.default.attributesOfItem(atPath: testHistoryDB(suite).path))?[.posixPermissions] as? Int
    checkEq("only this user can read the file", mode, 0o600)
    again.keepsNothing = { false }
    again.clear()
    checkEq("clearing empties the database", HistoryDatabase(url: testHistoryDB(suite))?.count, 0)
    defaults.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)
    KeychainStore.stub = [:]
    HistorySeal.reset()
    check("a browser's or terminal's window title names the tool",
          ModelAdvisor.titleNamesTool(bundleId: "com.google.Chrome") && ModelAdvisor.titleNamesTool(bundleId: "com.apple.Safari") && ModelAdvisor.titleNamesTool(bundleId: "com.googlecode.iterm2"))
    check("elsewhere the title is not read", !ModelAdvisor.titleNamesTool(bundleId: "com.apple.Notes"))
    let reply = try! JSONDecoder().decode(ModelRecommendationReply.self, from: Data(#"{"recommendation":{"app":"Claude","model":"Claude Opus 5.5","reason":"r","source":"platform.claude.com"},"notice":null}"#.utf8))
    checkEq("the recommendation is read", reply.recommendation?.model, "Claude Opus 5.5")
    checkEq("an older service has no thinking advice", reply.recommendation?.thinking, nil)
    checkEq("an older service has no effort advice", reply.recommendation?.effort, nil)
    check("an older recommendation never invents an effort", reply.recommendation?.hasSupportedAdvice == false)
    let updated = try! JSONDecoder().decode(ModelRecommendationReply.self, from: Data(#"{"recommendation":{"app":"Claude","model":"Claude Opus","reason":"r","source":"platform.claude.com","thinking":"adaptive","effort":"high","effortReason":"多步骤任务","capabilitySource":"https://code.claude.com/docs/en/model-config","capabilityModelSource":"https://developers.openai.com/api/docs/models/gpt-6.1-sol","capabilityBasis":"verified-reference","capabilityVerifiedAt":"2026-11-06"}}"#.utf8))
    checkEq("the recommendation keeps the thinking setting", updated.recommendation?.thinking, "adaptive")
    checkEq("the recommendation keeps the effort setting", updated.recommendation?.effort, "high")
    checkEq("the recommendation keeps its product source", updated.recommendation?.capabilitySourceURL?.host, "code.claude.com")
    checkEq("the recommendation keeps its model source", updated.recommendation?.capabilityModelSourceURL?.host, "developers.openai.com")
    checkEq("cached source keeps its verification date", updated.recommendation?.capabilityDate, "2026-11-06")
    let unknown = try! JSONDecoder().decode(ModelRecommendation.self, from: Data(#"{"app":"Example","model":"Model","reason":"r","source":"example.com","thinking":"auto-run","effort":"ultra","effortReason":"ignored","capabilitySource":"http://example.com"}"#.utf8))
    check("unknown recommendation values do not become advice", !unknown.hasSupportedAdvice)
    checkEq("an insecure source is not presented", unknown.capabilitySourceURL, nil)
    let unsupportedEvidence = try! JSONDecoder().decode(ModelRecommendation.self, from: Data(#"{"app":"Example","model":"Model","reason":"r","source":"example.com","effort":"high","capabilitySource":"https://example.com/","capabilityBasis":"verified-reference"}"#.utf8))
    check("an unreviewed source cannot authorize advice", !unsupportedEvidence.hasSupportedAdvice)
    let missingBasis = try! JSONDecoder().decode(ModelRecommendation.self, from: Data(#"{"app":"Claude","model":"Model","reason":"r","source":"example.com","effort":"high","capabilitySource":"https://code.claude.com/docs/en/model-config"}"#.utf8))
    check("an unspecified source basis cannot authorize advice", !missingBasis.hasSupportedAdvice)
    let malformed = try! JSONDecoder().decode(ModelRecommendation.self, from: Data(#"{"app":"Example","model":"Model","reason":"r","source":"example.com","thinking":3,"effort":[],"effortReason":true}"#.utf8))
    checkEq("bad optional advice does not hide the model", malformed.model, "Model")
    check("bad optional advice is ignored", !malformed.hasSupportedAdvice && malformed.effortReason == nil)
}

// MARK: 27. security: sealed history, terminal paste, own signature, the one service
do {
    KeychainStore.stub = [:]
    HistorySeal.reset()
    let suite = "typeleast.tests.history"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)
    let old = [LocalHistoryEntry(id: "a", ts: Date(), app: "x", language: "zh", strength: "prompt", raw: "明天三点开会",
                                 text: "明天三点开会。", fallback: false, fallbackReason: nil, model: nil, msTotal: nil,
                                 audioPath: nil, inserted: true, seconds: 2)]
    defaults.set(try! JSONEncoder().encode(old), forKey: "voice.history.v1")
    let store = HistoryStore(defaults: defaults, databaseURL: testHistoryDB(suite))
    checkEq("plain history from older versions is read", store.entries.first?.text, "明天三点开会。")
    checkEq("and then removed", defaults.data(forKey: "voice.history.v1"), nil)
    checkEq("each entry is a row in the database", HistoryDatabase(url: testHistoryDB(suite))?.count, 1)
    let sealed = (try? Data(contentsOf: testHistoryDB(suite))) ?? Data()
    check("the database file exists", !sealed.isEmpty)
    checkEq("the database shows no words", String(decoding: sealed, as: UTF8.self).contains("开会"), false)
    checkEq("the key is in the Keychain, not the preferences", KeychainStore.stub?[HistorySeal.account] != nil, true)
    HistorySeal.reset()
    checkEq("a new start reads it back", HistoryStore(defaults: defaults, databaseURL: testHistoryDB(suite)).entries.count, 1)
    KeychainStore.stub = [:]
    HistorySeal.reset()
    checkEq("without the key nothing is readable", HistoryStore(defaults: defaults, databaseURL: testHistoryDB(suite)).entries.count, 0)
    defaults.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)

    let wavPath = NSTemporaryDirectory() + "dsh-voice-test-" + UUID().uuidString + ".wav"
    FileManager.default.createFile(atPath: wavPath, contents: Data([1, 2, 3, 4]))
    let sealedPath = HistorySeal.sealFile(atPath: wavPath)
    checkEq("a kept recording is sealed", sealedPath, wavPath + ".sealed")
    checkEq("the plain recording is gone", FileManager.default.fileExists(atPath: wavPath), false)
    checkEq("it reads back in memory", try? HistorySeal.readAudio(URL(fileURLWithPath: sealedPath ?? "")), Data([1, 2, 3, 4]))
    checkEq("its file is owner-only", ((try? FileManager.default.attributesOfItem(atPath: sealedPath ?? ""))?[.posixPermissions] as? Int), 0o600)
    try? FileManager.default.removeItem(atPath: sealedPath ?? "")
    KeychainStore.stub = [:]
    HistorySeal.reset()
}
checkEq("ordinary apps get the text unchanged", TerminalGuard.safeText("第一行\n第二行", bundleId: "com.apple.Notes"), "第一行\n第二行")
checkEq("a terminal gets one line", TerminalGuard.safeText("ls\nrm -rf ~\n", bundleId: "com.apple.Terminal"), "ls rm -rf ~")
checkEq("escape sequences are dropped", TerminalGuard.safeText("echo hi\u{1b}[201~\r\nwhoami", bundleId: "com.googlecode.iterm2"), "echo hi[201~ whoami")
checkEq("Apple's own apps pass the signature check", SelfIntegrity.problem(bundleURL: URL(fileURLWithPath: "/System/Applications/TextEdit.app")), nil)
let unsignedDir = URL(fileURLWithPath: NSTemporaryDirectory() + "typeleast-unsigned-" + UUID().uuidString + ".app")
try? FileManager.default.createDirectory(at: unsignedDir, withIntermediateDirectories: true)
checkEq("an unsigned folder does not", SelfIntegrity.problem(bundleURL: unsignedDir) != nil, true)
try? FileManager.default.removeItem(at: unsignedDir)

// Upgrade retained recordings using fixture data only.
do {
    KeychainStore.stub = [:]; HistorySeal.reset()
    let suite = "typeleast.tests.audio-migration"
    let d = UserDefaults(suiteName: suite)!
    d.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)
    let path = NSTemporaryDirectory() + "dsh-voice-upgrade-" + UUID().uuidString + ".wav"
    try! Data([7, 8, 9]).write(to: URL(fileURLWithPath: path))
    let entry = LocalHistoryEntry(id: "migration", ts: Date(), app: nil, language: "auto", strength: "prompt",
        raw: "fixture", text: "fixture", fallback: false, fallbackReason: nil, model: nil, msTotal: nil,
        audioPath: path, inserted: false)
    d.set(try! JSONEncoder().encode([entry]), forKey: "voice.history.v1")
    let store = HistoryStore(defaults: d, databaseURL: testHistoryDB(suite))
    checkEq("legacy audio path migrates", store.last?.audioPath, path + ".sealed")
    checkEq("legacy audio plaintext is removed after history save", FileManager.default.fileExists(atPath: path), false)
    checkEq("migrated audio can be retried", try? HistorySeal.readAudio(URL(fileURLWithPath: path + ".sealed")), Data([7, 8, 9]))
    checkEq("migrated audio path survives reload", HistoryStore(defaults: d, databaseURL: testHistoryDB(suite)).last?.audioPath, path + ".sealed")
    try? FileManager.default.removeItem(atPath: path + ".sealed")
    d.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)
    // An unavailable encryption key must not remove either legacy file.
    try! Data([7, 8, 9]).write(to: URL(fileURLWithPath: path))
    let original = try! JSONEncoder().encode([entry])
    d.set(original, forKey: "voice.history.v1")
    KeychainStore.stub = [HistorySeal.account: "invalid fixture key"]; HistorySeal.reset()
    let failedMigration = HistoryStore(defaults: d, databaseURL: testHistoryDB(suite))
    check("failed audio migration reports a problem", failedMigration.persistenceProblem != nil)
    checkEq("failed audio migration preserves the legacy history", d.data(forKey: "voice.history.v1"), original)
    checkEq("failed audio migration preserves the original audio", try? Data(contentsOf: URL(fileURLWithPath: path)), Data([7, 8, 9]))
    try? FileManager.default.removeItem(atPath: path)
    d.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)
    KeychainStore.stub = [:]; HistorySeal.reset()
    // A damaged legacy store must remain available for recovery.
    let invalid = Data("not JSON".utf8)
    d.set(invalid, forKey: "voice.history.v1")
    let broken = HistoryStore(defaults: d, databaseURL: testHistoryDB(suite))
    broken.save()
    checkEq("invalid legacy history is preserved", d.data(forKey: "voice.history.v1"), invalid)
    check("invalid legacy history reports failure", broken.persistenceProblem != nil)
    d.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)
    KeychainStore.stub = [:]; HistorySeal.reset()
}

// Verify a signed resource bundle, without starting an app or reading any user data.
do {
    let root = URL(fileURLWithPath: NSTemporaryDirectory() + "typeleast-integrity-" + UUID().uuidString + ".app")
    let contents = root.appendingPathComponent("Contents")
    let executable = contents.appendingPathComponent("MacOS/Fixture")
    let resource = contents.appendingPathComponent("Resources/fixture.txt")
    try! FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! FileManager.default.createDirectory(at: resource.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! FileManager.default.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]), to: executable)
    let plist: [String: Any] = ["CFBundleIdentifier": "test.typeleast.integrity", "CFBundleExecutable": "Fixture", "CFBundlePackageType": "APPL"]
    try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
    try! Data("original fixture".utf8).write(to: resource)
    let signer = Process()
    signer.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    signer.arguments = ["--force", "--sign", "-", "--timestamp=none", "--options", "runtime", root.path]
    signer.standardError = FileHandle.nullDevice
    try! signer.run(); signer.waitUntilExit()
    checkEq("fixture signs with Hardened Runtime", signer.terminationStatus, 0)
    checkEq("intact signed resources pass", SelfIntegrity.problem(bundleURL: root), nil)
    try! Data("changed fixture".utf8).write(to: resource)
    check("modified signed resources are rejected", SelfIntegrity.problem(bundleURL: root) != nil)
    func signFixture() {
        let sign = Process(); sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", "--timestamp=none", "--options", "runtime", root.path]
        sign.standardError = FileHandle.nullDevice
        try! sign.run(); sign.waitUntilExit()
        checkEq("fixture re-sign succeeds", sign.terminationStatus, 0)
    }
    for variant in ["unchanged", "modified", "resigned"] {
        try! Data("original fixture".utf8).write(to: resource)
        signFixture()
        let probe = Process(), input = Pipe(), output = Pipe()
        probe.executableURL = executable; probe.arguments = ["--integrity-probe"]
        probe.standardInput = input; probe.standardOutput = output; probe.standardError = FileHandle.nullDevice
        try! probe.run()
        let first = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        checkEq("running fixture initially validates: " + variant, first.trimmingCharacters(in: .whitespacesAndNewlines), "ready")
        if variant != "unchanged" { try! Data("modified during GUI lifetime".utf8).write(to: resource) }
        if variant == "resigned" { signFixture() }
        try? input.fileHandleForWriting.write(contentsOf: Data("continue\n".utf8))
        try? input.fileHandleForWriting.close()
        probe.waitUntilExit()
        checkEq("running identity check after " + variant, probe.terminationStatus == 0, variant == "unchanged")
    }
    try? FileManager.default.removeItem(at: root)
}

// Failure paths must not overwrite a locked encrypted store or write new plaintext.
do {
    let suite = "typeleast.tests.history-failures"
    let d = UserDefaults(suiteName: suite)!
    d.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)
    KeychainStore.stub = [:]; HistorySeal.reset()
    let store = HistoryStore(defaults: d, databaseURL: testHistoryDB(suite))
    store.add(LocalHistoryEntry(id: "f", ts: Date(), app: "x", language: "zh", strength: "prompt", raw: "r", text: "t",
                                fallback: false, fallbackReason: nil, model: nil, msTotal: nil, audioPath: nil, inserted: true, seconds: 1))
    let saved = try? Data(contentsOf: testHistoryDB(suite))
    KeychainStore.stub = [:]; HistorySeal.reset()
    let locked = HistoryStore(defaults: d, databaseURL: testHistoryDB(suite))
    locked.save()
    checkEq("locked history preserves ciphertext", try? Data(contentsOf: testHistoryDB(suite)), saved)
    checkEq("locked history never writes plaintext", d.data(forKey: "voice.history.v1"), nil)
    check("locked history exposes a storage problem", locked.persistenceProblem != nil)
    KeychainStore.stub = [HistorySeal.account: "invalid fixture key"]; HistorySeal.reset()
    checkEq("invalid stored key is never replaced", HistorySeal.key(create: true) == nil, true)
    checkEq("existing key remains intact", KeychainStore.stub?[HistorySeal.account], "invalid fixture key")
    locked.clear()
    checkEq("explicit clear removes locked ciphertext", HistoryDatabase(url: testHistoryDB(suite))?.count, 0)
    let empty = HistoryStore(defaults: d, databaseURL: testHistoryDB(suite))
    empty.save()
    checkEq("failed encryption never writes plaintext", d.data(forKey: "voice.history.v1"), nil)
    check("failed encryption is reported", empty.persistenceProblem != nil)
    d.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)
    KeychainStore.stub = [:]; HistorySeal.reset()
    let dir = NSTemporaryDirectory() + "typeleast-instance-" + UUID().uuidString
    var first: InstanceLock? = InstanceLock(directory: dir)
    let second = InstanceLock(directory: dir)
    checkEq("first instance owns the lock", first?.acquire(), true)
    checkEq("simultaneous second instance is rejected", second.acquire(), false)
    first = nil
    checkEq("lock releases when owner exits", second.acquire(), true)
    try? FileManager.default.removeItem(atPath: dir)
}

// Multi-round waiting never leaks the latest answer into the insertion path.
do {
    let waiting = try JSONDecoder().decode(DictateResponse.self, from: Data(#"{"text":"","raw":"latest answer","fallback":false,"beta":{"sessionId":"s","questions":[],"confirmed":["confirmed"],"round":3,"ready":true,"notice":"beta-validation"}}"#.utf8))
    check("ready clarification still waits for the user's Generate", waiting.betaWaiting)
    checkEq("ready clarification inserts nothing", waiting.insertableText, "")
    let heldNoise = try JSONDecoder().decode(DictateResponse.self, from: Data(#"{"text":"incorrect","raw":"incorrect","noiseSuspected":true,"noiseCandidate":"candidate","fallback":true}"#.utf8))
    check("noise is marked for review", heldNoise.noiseSuspected)
    checkEq("noise never inserts text or raw", heldNoise.insertableText, "")
    checkEq("noise candidate is preserved for review", heldNoise.noiseCandidate, "candidate")
    checkEq("round metadata decodes", waiting.beta?.round, 3)
    checkEq("confirmed metadata decodes", waiting.beta?.confirmed, ["confirmed"])
    checkEq("notice metadata decodes", waiting.beta?.notice, "beta-validation")
} catch { check("new Beta/config decoding", false) }

// A review must not interrupt another task or submit a stale assistant answer.
do {
    var round = BetaInfo(); round.sessionId = "fictional-session"; round.round = 1
    var later = round; later.round = 2
    func decision(_ phase: AppPhase, _ strength: String, _ target: String?, _ original: String?, _ info: BetaInfo?, _ current: String?, _ currentInfo: BetaInfo?) -> DictationController.ReviewContinuation {
        DictationController.reviewContinuation(phase: phase, strength: strength, translateTo: target,
            originalSession: original, originalInfo: info, currentSession: current, currentInfo: currentInfo)
    }
    checkEq("review waits while another recording is active", decision(.recording, "prompt", nil, nil, nil, nil, nil), .busy)
    checkEq("review waits while another request is active", decision(.thinking, "prompt", nil, nil, nil, nil, nil), .busy)
    checkEq("review continues the same assistant round", decision(.idle, "promptbeta", nil, "fictional-session", round, "fictional-session", round), .ready)
    checkEq("review rejects an assistant round that advanced", decision(.idle, "promptbeta", nil, "fictional-session", round, "fictional-session", later), .sessionChanged)
    checkEq("review rejects an ended assistant", decision(.idle, "promptbeta", nil, "fictional-session", round, nil, nil), .sessionChanged)
    checkEq("first assistant review cannot replace a later session", decision(.idle, "promptbeta", nil, nil, nil, "fictional-session", round), .sessionChanged)
    checkEq("translation review is independent of a waiting assistant", decision(.idle, "prompt", "en", nil, nil, "fictional-session", round), .ready)
    let fallback = DictateResponse(text: "原文", raw: "原文", fallback: true)
    let finished = DictateResponse(text: "整理结果", raw: "原文", fallback: false)
    let waiting = try JSONDecoder().decode(DictateResponse.self, from: Data(#"{"text":"","raw":"answer","beta":{"sessionId":"fictional-session"}}"#.utf8))
    check("reviewed fallback must return to review", DictationController.reviewNeedsRetry(.success(fallback)))
    var unverified = DictateResponse(text: "原文", raw: "原文", fallback: true)
    unverified.fallbackReason = "fact-check-unavailable"
    check("an unavailable cleanup verifier does not reopen an already approved recognition", !DictationController.reviewNeedsRetry(.success(unverified)))
    check("reviewed empty result must return to review", DictationController.reviewNeedsRetry(.success(DictateResponse())))
    check("reviewed service error must return to review", DictationController.reviewNeedsRetry(.failure(ServiceError.transport("fictional failure"))))
    check("reviewed finished result can continue", !DictationController.reviewNeedsRetry(.success(finished)))
    check("reviewed assistant question can continue", !DictationController.reviewNeedsRetry(.success(waiting)))
    let quantity = try JSONDecoder().decode(DictateResponse.self, from: Data(#"{"text":"","raw":"","fallback":true,"qualityReview":{"kind":"quantity","original":"不超过三页","candidate":"不超过三月"}}"#.utf8))
    checkEq("quantity review keeps the original", quantity.qualityReview?.original, "不超过三页")
    checkEq("quantity review keeps the candidate", quantity.qualityReview?.candidate, "不超过三月")
    checkEq("quantity review cannot insert either text before selection", quantity.insertableText, "")
    check("a reviewed noise candidate can proceed to quantity review", !DictationController.reviewNeedsRetry(.success(quantity)))
} catch { check("review behavior decoding", false, String(describing: error)) }

// A new history entry gets its own sealed recording; failure never deletes the prior recording.
do {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("typeleast-review-audio-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let original = directory.appendingPathComponent("fixture.wav.sealed")
    let bytes = Data([8, 7, 6, 5])
    try bytes.write(to: original)
    checkEq("unavailable history does not retain retry audio", DictationController.retainAudioForHistory(original.path, canPersist: false), nil)
    checkEq("unavailable history leaves the old sealed recording intact", try? Data(contentsOf: original), bytes)
    let copied = DictationController.retainAudioForHistory(original.path, canPersist: true)
    check("a retry gets a different sealed path", copied != nil && copied != original.path)
    checkEq("a retry copy keeps sealed bytes unchanged", copied.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }, bytes)
    if let copied { try FileManager.default.removeItem(atPath: copied) }
    checkEq("deleting the new entry's audio leaves the prior recording intact", try? Data(contentsOf: original), bytes)
} catch { check("review retry audio is isolated", false, String(describing: error)) }

// Exercise the same controller that receives a stopped recording and handles History's retry button.
do {
    let suite = "typeleast.tests.dictation-recovery"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    removeTestHistoryDB(suite)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let savedKeys = KeychainStore.stub
    let savedDelays = OnlineASR.defaultRetryDelaysMilliseconds
    OnlineASR.defaultRetryDelaysMilliseconds = []
    KeychainStore.stub = [:]
    HistorySeal.reset()
    defer {
        OnlineASR.defaultRetryDelaysMilliseconds = savedDelays
        defaults.removePersistentDomain(forName: suite)
        removeTestHistoryDB(suite)
        try? FileManager.default.removeItem(at: folder)
        KeychainStore.stub = savedKeys
        HistorySeal.reset()
    }
    // Existing installations may still have a separate short-dictation model saved.
    defaults.set("smallModel", forKey: "voice.shortDictationMode")
    defaults.set("legacy-small-model", forKey: "voice.shortDictationModel.custom")
    defaults.set("custom", forKey: "voice.shortDictationProvider")
    let settings = Settings(defaults: defaults, promptDirectory: folder)
    settings.onlineASRProvider = .doubao
    defaults.set(false, forKey: "voice.dictationCleanupEnabled") // legacy preference must not bypass cleanup
    settings.keepAudio24h = true
    let history = HistoryStore(defaults: defaults, databaseURL: testHistoryDB(suite))
    let model = AppModel(loadCacheImmediately: false)
    let recorder = Recorder()
    let bar = RecordingBar()
    defer {
        bar.hide()
        let deadline = Date().addingTimeInterval(2)
        while bar.isVisible, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }
    let beta = BetaController(host: .init(show: { _, _, _ in }, hide: {}, busy: { _ in }, cancel: { _ in }))
    let recorded = Wav.wrap(pcm: Data(repeating: 10, count: Recorder.bytesPerSecond * 48))
    let audio = folder.appendingPathComponent("dsh-voice-test.wav")
    try recorded.write(to: audio)
    var copies: [String] = []
    let lock = NSLock()
    var replays: [OnlineASRProvider] = []
    var replayedExactAudio = true
    let fakeCloud: (Data, String, OnlineASRConfiguration) async throws -> String = { wav, _, config in
        let attempt = lock.withLock {
            replays.append(config.provider)
            replayedExactAudio = replayedExactAudio && wav == recorded
            return replays.count
        }
        if attempt <= 6 { throw OnlineASR.Failure.rejected("55000000") }
        return "Recovered from the original recording."
    }
    let dictation = DictationController(host: .init(settings: settings, client: client, model: model,
        beta: beta, recorder: recorder, recordingBar: bar, idleBar: IdleBar(),
        applyState: {}, updateIdleBar: {}, setHint: { _, _ in }, hint: { nil },
        registerEscape: {}, unregisterEscape: {}, showSettings: {}, scheduleHealthRetry: {},
        copyRetryResult: { copies.append($0) }), history: history, recognizeOnline: fakeCloud)
    func settled() -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while dictation.phase != .idle, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.015))
        }
        return dictation.phase == .idle
    }
    let serviceFailure = Task<OnlineASRTranscript, Error> { throw OnlineASR.Failure.rejected("55000000") }
    dictation.sendToServer(audioURL: audio, appBundleId: "fixture.editor", language: "auto",
                           strength: "prompt", keepAudioPath: audio.path, seconds: 48, field: nil,
                           insert: false, liveDoubao: serviceFailure)
    check("a failed Doubao recording completes", settled())
    checkEq("Doubao's 55000000 automatically replays 5 times before surfacing error", lock.withLock { replays }, Array(repeating: .doubao, count: 5))
    let failedEntry = try { () throws -> LocalHistoryEntry in
        guard let entry = history.last, entry.recognitionFailure != nil else { throw CocoaError(.fileReadNoSuchFile) }
        return entry
    }()
    checkEq("the failed row identifies the temporary error", failedEntry.recognitionFailure?.kind, .temporary)
    checkEq("a failed row does not become Paste Last", history.lastPasteCandidate, nil)
    let retryFile = failedEntry.retryAudioURL()
    check("failed audio is encrypted and the plaintext is erased",
          retryFile?.pathExtension == "sealed" && !FileManager.default.fileExists(atPath: audio.path))
    checkEq("History can recover the original WAV bytes", retryFile.flatMap { try? HistorySeal.readAudio($0) }, recorded)
    let reopened = HistoryStore(defaults: defaults, databaseURL: testHistoryDB(suite))
    checkEq("the encrypted database preserves the failed row and retry target", reopened.last, failedEntry)
    checkEq("expired recordings cannot start another retry", failedEntry.retryAudioURL(now: failedEntry.ts.addingTimeInterval(300)), nil)
    settings.onlineASRProvider = .funASR
    dictation.retryHistoryEntry(id: failedEntry.id)
    checkEq("changing providers does not re-send saved audio to a different service", lock.withLock { replays.count }, 5)
    settings.onlineASRProvider = .doubao
    dictation.retryHistoryEntry(id: failedEntry.id)
    check("a failed manual retry completes", settled())
    checkEq("one manual click makes one attempt", lock.withLock { replays.count }, 6)
    checkEq("a failed manual retry does not extend the timestamp", history.last?.ts, failedEntry.ts)
    dictation.retryHistoryEntry(id: failedEntry.id)
    check("the next manual retry completes", settled())
    checkEq("all attempts use the same recording and service", lock.withLock { replayedExactAudio && replays == Array(repeating: .doubao, count: 7) }, true)
    checkEq("the recovered transcript replaces the failure in the same History row", history.last?.id, failedEntry.id)
    checkEq("a recovered row is no longer marked failed", history.last?.recognitionFailure, nil)
    checkEq("the successful manual retry returns the cleaned result", copies.last, "Polish done.")
    checkEq("retrying never creates duplicate entries", history.entries.count, 1)

    try recorded.write(to: audio)
    settings.keepAudio24h = false
    dictation.sendToServer(audioURL: audio, appBundleId: "fixture.editor", language: "auto",
                           strength: "prompt", keepAudioPath: nil, seconds: 48, field: nil,
                           insert: false, deleteWhenDone: true,
                           liveDoubao: Task { throw OnlineASR.Failure.rejected("794001") })
    check("an unknown error also completes", settled())
    checkEq("unknown errors respect the disabled recording setting",
            history.last?.recognitionFailure?.kind, .unknown)
    checkEq("no retry file is kept when disabled", history.last?.retryAudioURL(), nil)
    check("the unknown provider error does not auto-replay", lock.withLock { replays.count == 7 })

    settings.onlineASRProvider = .local
    let copiesBeforeFailedCleanup = copies.count
    state.mode = "recovery-cleanup-fails"
    defer { state.mode = "health" }
    model.health = try JSONDecoder().decode(HealthResponse.self, from:
        Data(#"{"ok":true,"speech":{"providerId":"fixture","ready":true,"phase":"ready","modelId":"fixture-local"}}"#.utf8))
    try recorded.write(to: audio)
    dictation.sendToServer(audioURL: audio, appBundleId: "fixture.editor", language: "auto",
                           strength: "prompt", keepAudioPath: nil, seconds: 48, field: nil,
                           insert: false, deleteWhenDone: true)
    check("local recognition followed by a cleanup error completes", settled())
    checkEq("failed cleanup leaves clipboard unchanged", copies.count, copiesBeforeFailedCleanup)
    checkEq("failed cleanup holds the deliverable", history.last?.displayText, "")
    checkEq("the local raw transcript survives for retry only", history.last?.raw, "Original local transcript.")
    checkEq("the recognized language is carried to History", history.last?.language, "en")
    check("a saved local transcript can retry cleanup without audio", history.last?.canRetryCleanup == true)
    if let id = history.last?.id {
        state.mode = "health"
        let before = state.requestCount
        dictation.retryHistoryEntry(id: id)
        check("cleanup can be retried from the saved transcript", settled())
        checkEq("retrying cleanup updates the existing row", history.last?.id, id)
        checkEq("retrying cleanup requests only the polish endpoint", state.lastRequest?.path, "/api/voice-polish/polish")
        let request = try JSONSerialization.jsonObject(with: state.lastRequest!.body) as! [String: Any]
        check("short history text does not reactivate the saved small-model route", request["shortCleanup"] == nil)
        checkEq("the saved text reaches ordinary cleanup", request["text"] as? String, "Original local transcript.")
        checkEq("retrying cleanup sends a single request", state.requestCount - before, 1)
        checkEq("cleanup retry produces the resulting text", history.last?.displayText, "Polish done.")
    }
} catch { check("dictation recovery simulation", false, String(describing: error)) }

// The real local HTTP request preserves each reviewed task and its original context.
do {
    let context = Data(#"{"before":"fictional context","after":""}"#.utf8)
    _ = try client.polishSync(text: "虚构候选", language: "zh", strength: "promptbeta", llm: nil,
                              translateTo: nil, variants: "zh=tw",
                              fieldContext: context, betaSession: "fictional-session", baseline: "fictional draft", appHint: "example.editor")
    let betaBody = (try? JSONSerialization.jsonObject(with: state.lastRequest?.body ?? Data())) as? [String: Any] ?? [:]
    checkEq("reviewed assistant keeps its task", betaBody["task"] as? String, "assistant")
    checkEq("reviewed assistant keeps its session", betaBody["betaSession"] as? String, "fictional-session")
    checkEq("reviewed assistant keeps its initial draft", betaBody["baseline"] as? String, "fictional draft")
    checkEq("reviewed assistant keeps the source app", betaBody["appHint"] as? String, "example.editor")
    checkEq("reviewed assistant keeps its context", (betaBody["fieldContext"] as? [String: String])?["before"], "fictional context")
    _ = try client.polishSync(text: "虚构候选", language: "zh", strength: "prompt", llm: nil,
                              translateTo: "en", variants: nil)
    let translationBody = (try? JSONSerialization.jsonObject(with: state.lastRequest?.body ?? Data())) as? [String: Any] ?? [:]
    checkEq("reviewed translation keeps its task", translationBody["task"] as? String, "translation")
    checkEq("reviewed translation keeps its target", translationBody["translateTo"] as? String, "en")
    _ = try client.polishSync(text: "虚构候选", language: "zh", strength: "prompt", llm: nil,
                              translateTo: nil, variants: nil)
    let dictationBody = (try? JSONSerialization.jsonObject(with: state.lastRequest?.body ?? Data())) as? [String: Any] ?? [:]
    checkEq("reviewed dictation keeps its task", dictationBody["task"] as? String, "dictation")
    let ticket = client.generationTicket()
    client.cancelGeneration()
    let requestsBeforeCancelledReview = state.requestCount
    do {
        _ = try client.polishSync(text: "取消后的虚构候选", language: "zh", strength: "prompt", llm: nil,
                                  translateTo: nil, variants: nil, generationTicket: ticket)
        check("review cancelled before dispatch is rejected", false)
    } catch {
        check("review cancelled before dispatch is rejected", true)
        checkEq("cancelled review does not send a request", state.requestCount, requestsBeforeCancelledReview)
    }
} catch { check("reviewed task request encoding", false, String(describing: error)) }

do {
    let catalog = Data(#"{"data":[{"id":"from-metadata","effort":{"supported_levels":["low","high","max"],"default_level":"high"}},{"id":"no-metadata"}]}"#.utf8)
    let entries = LLMCatalogModel.decode(catalog, baseURL: "https://api.deepseek.com")
    checkEq("catalog exposes documented thinking levels for an unfamiliar model id",
            entries.first?.thinking, LLMThinkingCapability(mode: .toggle, control: .thinking,
                                                          effortLevels: ["low", "high", "max"], defaultEffort: "high"))
    checkEq("a model without catalog metadata has no thinking switch", entries.last?.thinking, nil)
    checkEq("effort metadata alone on an unrelated endpoint does not establish a switch",
            LLMCatalogModel.decode(catalog, baseURL: "https://example.com").first?.thinking?.mode, .observed)
    let suite = "typeleast-thinking-test-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let cache = LLMThinkingCache(defaults: defaults)
    let now = Date()
    let verified = LLMThinkingCapability(mode: .toggle, control: .enableThinking)
    cache.store(["fixture-model": verified], for: "https://EXAMPLE.com/v1/", now: now)
    checkEq("verified controls survive reopening settings", LLMThinkingCache(defaults: defaults)
        .capabilities(for: "https://example.com/v1", now: now)["fixture-model"], verified)
    check("capabilities do not carry across different API paths",
          cache.capabilities(for: "https://example.com/v2", now: now).isEmpty)
    cache.store(["fixture-model": .init(mode: .observed, effortLevels: ["low"])],
                for: "https://example.com/v1", now: now)
    checkEq("partial metadata adds levels without replacing a verified control",
            cache.capabilities(for: "https://example.com/v1", now: now)["fixture-model"],
            LLMThinkingCapability(mode: .toggle, control: .enableThinking, effortLevels: ["low"]))
    check("stale capabilities return to unverified",
          cache.capabilities(for: "https://example.com/v1", now: now.addingTimeInterval(8 * 24 * 60 * 60)).isEmpty)
}

// The model catalog is requested directly, even with the secure local channel enabled.
do {
    let provider = try StubServer { request in
        guard request.method == "GET", request.path == "/v4/models" else {
            return .json("{}", status: 404)
        }
        guard request.header("authorization") == "Bearer provider-fixture" else {
            return .json("{}", status: 401)
        }
        return .json(#"{"data":[{"id":"glm-5.3-flashx"},{"id":"glm-5.3"}]}"#)
    }
    provider.start()
    defer { provider.stop() }
    let owned = ServiceClient(managedChild: true)
    owned.secureTransport = true
    owned.proofKey = String(repeating: "cd", count: 32)
    let route = LLMRoute(baseURL: provider.baseURL.absoluteString + "/v4/", model: "", apiKey: "provider-fixture")
    checkEq("model discovery uses the provider catalog while local transport is secure",
            try owned.listModelsSync(route: route), ["glm-5.3", "glm-5.3-flashx"])
    checkEq("model discovery sends one direct GET", provider.requests.map { $0.method + " " + $0.path }, ["GET /v4/models"])
    checkEq("model discovery sends only the provider credential",
            provider.requests.first?.header("authorization"), "Bearer provider-fixture")
    checkEq("model discovery sends no local channel header",
            provider.requests.first?.header("x-typeleast-request"), "")
} catch { check("model discovery succeeds independently of the secure local channel", false, String(describing: error)) }

// MARK: 28. the service proves it is ours before anything is sent to it
checkEq("HMAC proof matches the service's (RFC 4231 case 2 key)",
        ServiceClient.proof(key: "4a656665", challenge: "what do ya want for nothing?"),
        "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
checkEq("a non-hex key gives no proof", ServiceClient.proof(key: "zz", challenge: "x"), nil)
do {
    let impostor = ServiceClient()
    impostor.baseURL = server.baseURL
    impostor.tokenPath = tokenPath
    impostor.proofKey = String(repeating: "ab", count: 32)
    state.mode = "health"
    do {
        _ = try impostor.dictateSync(wav: wav, language: "zh", appBundleId: "com.apple.TextEdit", strength: "prompt",
                                     llm: LLMRoute(baseURL: "https://api.example.com/v1", model: "m", apiKey: "sk-test-0000"))
        check("a listener without the proof is refused", false)
    } catch let e as ServiceError {
        checkEq("a listener without the proof is refused", e, .untrusted)
    }
    checkEq("and the key never reached it", state.lastRequest?.header("x-voice-llm"), "")
}
// The service exited: whatever answers on its old port next proves itself again.
do {
    let key = String(repeating: "cd", count: 32)
    let owned = ServiceClient()
    owned.baseURL = server.baseURL
    owned.tokenPath = tokenPath
    owned.proofKey = key
    state.mode = "health"
    state.proofKey = key
    check("our own service proves itself", (try? owned.healthSync()) != nil)
    owned.invalidatePort()
    checkEq("a stopped service leaves no port to talk to", owned.baseURL.port, 1)
    state.proofKey = nil
    owned.usePort(Int(server.port))
    do {
        _ = try owned.dictateSync(wav: wav, language: "zh", appBundleId: "com.apple.TextEdit", strength: "prompt",
                                  llm: LLMRoute(baseURL: "https://api.example.com/v1", model: "m", apiKey: "sk-test-0000"))
        check("after the service exits, its old port is checked again", false)
    } catch let e as ServiceError {
        checkEq("after the service exits, its old port is checked again", e, .untrusted)
    }
    checkEq("and the key never reached the new listener", state.lastRequest?.header("x-voice-llm"), "")
}

// A managed client never follows a modified runtime file, even after its child exits.
do {
    let owned = ServiceClient(managedChild: true)
    owned.tokenOverride = "fixture-token"
    let requestsBeforeStartup = state.requestCount
    do { _ = try owned.healthSync(); check("failed initial startup stays untrusted", false) }
    catch let error as ServiceError { checkEq("failed initial startup stays untrusted", error, .untrusted) }
    checkEq("failed initial startup sends no requests", state.requestCount, requestsBeforeStartup)
    let runtime = NSTemporaryDirectory() + "typeleast-test-runtime-" + UUID().uuidString
    defer { try? FileManager.default.removeItem(atPath: runtime) }
    try Data("{\"port\":12345}".utf8).write(to: URL(fileURLWithPath: runtime))
    owned.runtimePath = runtime
    checkEq("first startup cannot discover a rogue endpoint", owned.discoverBaseURL(), false)
    owned.proofKey = String(repeating: "cd", count: 32)
    owned.usePort(Int(server.port))
    checkEq("managed client refuses file discovery", owned.discoverBaseURL(), false)
    checkEq("forged file cannot replace pipe endpoint", owned.baseURL.port, Int(server.port))
    owned.invalidatePort()
    owned.proofKey = nil
    checkEq("stopped managed child cannot downgrade to file trust", owned.discoverBaseURL(), false)
    checkEq("stopped endpoint stays closed", owned.baseURL.port, 1)
    owned.proofKey = String(repeating: "cd", count: 32)
    owned.usePort(Int(server.port))
    owned.tokenOverride = "fixture-token"
    state.proofKey = String(repeating: "cd", count: 32)
    check("new child endpoint can authenticate", (try? owned.healthSync()) != nil)
    state.proofKey = nil
    do { _ = try owned.healthSync(); check("identity is checked on every request", false) }
    catch let error as ServiceError { checkEq("identity is checked on every request", error, .untrusted) }
}

do {
    KeychainStore.stub = ["fixture": "fake-value", "history-encryption-key": "fake-history"]
    let before = KeychainStore.stub
    checkEq("older updater is acknowledged without replacing items", KeychainHandoff.receive(data: Data("[\"fixture\",\"history-encryption-key\"]".utf8)), 0)
    checkEq("successful handoff preserves every original", KeychainStore.stub, before)
    checkEq("missing credentials do not block an update", KeychainHandoff.receive(data: Data("[\"missing\"]".utf8)), 0)
    checkEq("compatibility acknowledgement preserves every original", KeychainStore.stub, before)
    checkEq("legacy value-bearing handoff remains compatible", KeychainHandoff.receive(data: Data("{\"fixture\":\"replacement\"}".utf8)), 0)
    checkEq("legacy handoff cannot replace existing credentials", KeychainStore.stub, before)
    checkEq("malformed handoff is rejected", KeychainHandoff.receive(data: Data("{\"fixture\":42}".utf8)), 2)
    checkEq("invalid payload leaves credentials unchanged", KeychainStore.stub, before)
    checkEq("legacy sender's removed key is recovered", KeychainHandoff.receive(data: Data("{\"legacy-missing\":\"fake-recovered-value\"}".utf8)), 0)
    checkEq("recovered legacy value is preserved", KeychainStore.stub?["legacy-missing"], "fake-recovered-value")
    KeychainStore.stubRefuses = ["legacy-refused"]
    checkEq("legacy recovery failure is reported", KeychainHandoff.receive(data: Data("{\"legacy-refused\":\"fake-value\"}".utf8)), 1)
    checkEq("legacy recovery failure preserves existing key", KeychainStore.stub?["fixture"], "fake-value")
    KeychainStore.stubRefuses = []
    KeychainStore.stub = before
    KeychainStore.stubRefuses = ["fixture"]
    check("refused key save reports failure", !KeychainStore.write("replacement", account: "fixture"))
    check("refused key deletion reports failure", !KeychainStore.write("", account: "fixture"))
    checkEq("failed key edits preserve originals", KeychainStore.stub, before)
    KeychainStore.stubRefuses = []
    check("authorized key update succeeds", KeychainStore.write("replacement", account: "fixture"))
    checkEq("authorized key update preserves other accounts", KeychainStore.stub?["history-encryption-key"], "fake-history")
    check("authorized key deletion succeeds", KeychainStore.write("", account: "fixture"))
    checkEq("authorized key deletion removes the item", KeychainStore.stub?["fixture"], nil)
    KeychainStore.stub = before
    KeychainStore.stubAccountError = true
    checkEq("enumeration error is not an empty Keychain", KeychainStore.accounts(), nil)
    KeychainStore.stubAccountError = false

}

// MARK: 29. Keychain: read once, never on a redraw, and handed over across an update
do {
    KeychainStore.stub = ["deepseek": "sk-test-0000", "history-encryption-key": "aGVsbG8="]
    checkEq("existence is known without reading", KeychainStore.exists(account: "deepseek"), true)
    checkEq("the accounts are listed", KeychainStore.accounts(), ["deepseek", "history-encryption-key"])

    // Versions up to 1.17.2 handed the items over in a file: it is restored once, then wiped.
    let file = URL(fileURLWithPath: NSTemporaryDirectory() + "typeleast-handoff-" + UUID().uuidString + ".json")
    let historyKey = Data(repeating: 7, count: 32).base64EncodedString()
    KeychainStore.stub = [:]
    try? JSONEncoder().encode(["deepseek": "sk-test-0000", "history-encryption-key": historyKey]).write(to: file)
    KeychainHandoff.restoreIfPresent(file: file)
    checkEq("the next copy recreates them", KeychainStore.stub?["deepseek"], "sk-test-0000")
    checkEq("including the history key", KeychainStore.stub?["history-encryption-key"], historyKey)
    checkEq("and the file is gone", FileManager.default.fileExists(atPath: file.path), false)
    KeychainStore.stub = ["deepseek": "kept"]
    try? JSONEncoder().encode(["deepseek": "stale"]).write(to: file)
    KeychainHandoff.restoreIfPresent(file: file)
    checkEq("an item still present is not overwritten", KeychainStore.stub?["deepseek"], "kept")

    // A key that cannot be recreated is not lost with the file, and no new history key replaces it.
    KeychainStore.stub = [:]
    KeychainStore.stubRefuses = ["history-encryption-key"]
    try? JSONEncoder().encode(["deepseek": "sk-test-0000", "history-encryption-key": historyKey]).write(to: file)
    KeychainHandoff.restoreIfPresent(file: file)
    checkEq("a key that could not be recreated keeps its file", FileManager.default.fileExists(atPath: file.path), true)
    KeychainHandoff.fileOverride = file
    HistorySeal.reset()
    check("no new history key is made meanwhile", HistorySeal.key(create: true) == nil)
    checkEq("so nothing replaces the old one", KeychainStore.stub?["history-encryption-key"], nil)
    KeychainStore.stubRefuses = []
    let recovered = HistorySeal.key(create: true)?.withUnsafeBytes { Data($0) }.base64EncodedString()
    checkEq("the next try takes the handed-over key", recovered, historyKey)
    checkEq("and only then is the file wiped", FileManager.default.fileExists(atPath: file.path), false)
    KeychainHandoff.fileOverride = nil
    HistorySeal.reset()
    KeychainStore.stub = [:]
}

// MARK: 30. "never keep history" keeps nothing on disk
do {
    KeychainStore.stub = [:]
    HistorySeal.reset()
    let suite = "typeleast.tests.never"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)
    let store = HistoryStore(defaults: defaults, databaseURL: testHistoryDB(suite))
    store.keepsNothing = { true }
    store.add(LocalHistoryEntry(id: "n", ts: Date(), app: "x", language: "zh", strength: "prompt", raw: "r", text: "t",
                                fallback: false, fallbackReason: nil, model: nil, msTotal: nil, audioPath: nil, inserted: true, seconds: 1))
    checkEq("the last entry is kept in memory for paste-last", store.last?.text, "t")
    checkEq("nothing is written", HistoryDatabase(url: testHistoryDB(suite))?.count, 0)
    defaults.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)
    KeychainStore.stub = [:]
}
// Switching to "never" with exactly one stored entry clears the disk at once, its recording too.
do {
    KeychainStore.stub = [:]
    HistorySeal.reset()
    let suite = "typeleast.tests.never-switch"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)
    var never = false
    let store = HistoryStore(defaults: defaults, databaseURL: testHistoryDB(suite))
    store.keepsNothing = { never }
    let audio = NSTemporaryDirectory() + "typeleast-test-" + UUID().uuidString + ".wav.sealed"
    FileManager.default.createFile(atPath: audio, contents: Data([1, 2, 3]))
    store.add(LocalHistoryEntry(id: "one", ts: Date(), app: "x", language: "zh", strength: "prompt", raw: "r", text: "t",
                                fallback: false, fallbackReason: nil, model: nil, msTotal: nil, audioPath: audio, inserted: true, seconds: 1))
    checkEq("one entry is stored", HistoryDatabase(url: testHistoryDB(suite))?.count, 1)
    never = true
    store.applyRetention(.never)
    checkEq("switching to never clears the stored entry at once", HistoryDatabase(url: testHistoryDB(suite))?.count, 0)
    checkEq("and its recording", FileManager.default.fileExists(atPath: audio), false)
    checkEq("the entry stays in memory for paste-last", store.last?.text, "t")
    defaults.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)
    KeychainStore.stub = [:]
}

// Beta controller keeps the initial destination and route across follow-up rounds.
do {
    var shown = 0, hidden = 0, cancelled: [String] = []
    let controller = BetaController(host: .init(show: { _, _, _ in shown += 1 },
        hide: { hidden += 1 }, busy: { _ in }, cancel: { cancelled.append($0.sessionId) }))
    let info = try JSONDecoder().decode(BetaInfo.self, from: Data(#"{"sessionId":"round1","questions":[]}"#.utf8))
    controller.accept(info: info, sessionId: "round1", llm: nil, language: "zh", variants: nil,
                      appBundleId: "example.original", field: nil)
    controller.show(hotkey: "Fn")
    controller.accept(info: info, sessionId: "round2", llm: nil, language: "en", variants: "changed",
                      appBundleId: "example.followup", field: nil)
    checkEq("Beta retains original destination", controller.pending?.appBundleId, "example.original")
    checkEq("Beta retains original language", controller.pending?.language, "zh")
    checkEq("Beta preserves an originally absent variant", controller.pending?.variants, nil)
    checkEq("Beta advances session id", controller.pending?.sessionId, "round2")
    controller.cancel(); controller.cancel()
    checkEq("Beta cancels the current conversation once", cancelled, ["round2"])
    check("Beta clears before presenting a new conversation", controller.pending == nil)
    controller.show(hotkey: "Fn")
    checkEq("Beta cannot show a cancelled conversation", shown, 1)
    checkEq("Beta hides on cancellation", hidden, 1)
    controller.accept(info: info, sessionId: "new", llm: nil, language: "en", variants: nil,
                      appBundleId: "example.new", field: nil)
    checkEq("Beta new conversation has a new destination", controller.pending?.appBundleId, "example.new")
    controller.clear()
    checkEq("Beta completion does not send cancellation", cancelled.count, 1)
}

// Keys: Fn dictates and Fn + Space opens 提示词模式.
do {
    struct Keys { let hotkeyMain, hotkeyAlt, hotkeyAssistant: HotKeyBinding }
    func fresh(_ setup: (UserDefaults) -> Void) -> Keys {
        let suite = "typeleast.tests.keys." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); removeTestHistoryDB(suite) }
        setup(defaults)
        let s = Settings(defaults: defaults)
        return Keys(hotkeyMain: s.hotkeyMain, hotkeyAlt: s.hotkeyAlt, hotkeyAssistant: s.hotkeyAssistant)
    }
    let space = HotKeyBinding.optionSpaceDefault
    let new = fresh { _ in }
    check("a new install dictates with fn", new.hotkeyMain.isFn)
    check("…has no second dictation key", !new.hotkeyAlt.enabled)
    checkEq("…and opens 提示词模式 with Fn + Space", new.hotkeyAssistant, .assistantDefault)
    let upgraded = fresh { d in
        let legacy = try! JSONEncoder().encode(space)
        d.set(legacy, forKey: "hk.alt.v2")
        var recordedLegacy = space
        recordedLegacy.name = "⌥Space"
        d.set(try! JSONEncoder().encode(recordedLegacy), forKey: "hk.assistant")
    }
    check("an upgrade takes ⌥Space off dictation", !upgraded.hotkeyAlt.enabled)
    checkEq("…and moves the old assistant default to Fn + Space", upgraded.hotkeyAssistant, .assistantDefault)
    let custom = HotKeyBinding(keyCode: 35, modifiers: 2048, enabled: true, name: "Option+P")
    let kept = fresh { d in d.set(try! JSONEncoder().encode(custom), forKey: "hk.assistant") }
    checkEq("a 提示词模式 key the user chose is kept", kept.hotkeyAssistant, custom)
    let main = fresh { d in d.set(try! JSONEncoder().encode(space), forKey: "hk.main.v2") }
    checkEq("⌥Space remains available as a dictation key", main.hotkeyMain, space)
    checkEq("the assistant uses the separate Fn + Space chord", main.hotkeyAssistant, .assistantDefault)
}

// A selection is copied only in browsers, which copy nothing when nothing is selected.
check("Chrome's selection is read by copying", Inserter.readsSelectionByCopy("com.google.Chrome") && Inserter.readsSelectionByCopy("com.google.Chrome.canary"))
check("an editor's is not (⌘C there copies the whole line)", !Inserter.readsSelectionByCopy("com.microsoft.VSCode") && !Inserter.readsSelectionByCopy("com.google.Chromeish"))

// The questions panel: chosen answers go out as one reply and are dropped when the questions change.
do {
    let panel = BetaPanel()
    var info = BetaInfo()
    info.sessionId = "s"
    info.questions = ["要读哪些文件？", "给谁用？"]
    panel.model.info = info
    panel.model.chosen = ["要读哪些文件？": "全部文件，仅本地"]
    checkEq("chosen answers form one reply", panel.model.chosenAnswer, "要读哪些文件？ 全部文件，仅本地")
    panel.show(info: info, hotkey: "⌥Space")
    checkEq("an update of the same round keeps the choice", panel.model.chosen.count, 1)
    var next = info
    next.questions = ["交付什么格式？"]
    panel.show(info: next, hotkey: "⌥Space")
    check("a new round starts without choices", panel.model.chosen.isEmpty && panel.model.chosenAnswer == nil)
    panel.hide()
}

// Shared, versioned behavior for a future client written in another language.
do {
    struct ModeCase: Decodable { let stored: String?; let expected: String; let labelZh: String }
    struct RequestCase: Decodable {
        let id: String
        let language: String
        let strength: String
        let translateTo: String?
        let variants: String?
    }
    struct ResponseCase: Decodable {
        let id: String
        let response: DictateResponse
        let insertable: String
        let betaWaiting: Bool
        let translated: String?
        let corrections: Int?
        let intention: String?
    }
    struct ClientContract: Decodable { let version: Int; let modeCases: [ModeCase]; let requestCases: [RequestCase]; let responseCases: [ResponseCase] }
    guard let path = ProcessInfo.processInfo.environment["TYPELEAST_CLIENT_CONTRACT"] else { fatalError("Missing client contract") }
    let contract = try JSONDecoder().decode(ClientContract.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    checkEq("client contract version", contract.version, 2)
    let oldLanguage = L10n.language
    L10n.language = "zh-Hans"
    for sample in contract.modeCases {
        let mode = VoiceStrength.stored(sample.stored)
        checkEq("shared stored mode: " + (sample.stored ?? "null"), mode.rawValue, sample.expected)
        checkEq("shared mode title: " + (sample.stored ?? "null"), mode.label, sample.labelZh)
    }
    L10n.language = oldLanguage
    state.mode = "health"
    for sample in contract.requestCases {
        _ = try client.dictateSync(wav: wav, language: sample.language, appBundleId: "example.editor",
                                   strength: sample.strength, translateTo: sample.translateTo,
                                   variants: sample.variants)
        let sent = state.lastRequest
        checkEq("shared request path: " + sample.id, sent?.path, "/api/voice-polish/dictate")
        checkEq("shared request language: " + sample.id, sent?.header("x-voice-language"), sample.language)
        checkEq("shared request mode: " + sample.id, sent?.header("x-voice-strength"), sample.strength)
        checkEq("shared request translation: " + sample.id, sent?.header("x-voice-translate"), sample.translateTo ?? "")
        checkEq("shared request variants: " + sample.id, sent?.header("x-voice-variants"), sample.variants ?? "")
        let length = Int(sent?.header("x-voice-meta-bytes") ?? "") ?? -1
        let body = sent?.body ?? Data()
        check("shared meta length: " + sample.id, length >= 0 && length <= body.count)
        if length >= 0 && length <= body.count {
            checkEq("shared WAV tail: " + sample.id, Data(body.suffix(from: length)), wav)
        }
    }
    for sample in contract.responseCases {
        checkEq("shared insertable response: " + sample.id, sample.response.insertableText, sample.insertable)
        checkEq("shared beta waiting: " + sample.id, sample.response.betaWaiting, sample.betaWaiting)
        checkEq("shared translation result: " + sample.id, sample.response.translated, sample.translated)
        checkEq("shared corrections: " + sample.id, sample.response.corrections?.count, sample.corrections)
        checkEq("shared intention: " + sample.id, sample.response.intention, sample.intention)
    }
}

do {
    struct NotesCase: Decodable { let id: String; let language: String; let markdown: String; let expected: String }
    let notes = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TYPELEAST_RELEASE_NOTES"]!)
    let cases = try JSONDecoder().decode([NotesCase].self, from: Data(contentsOf: notes))
    for sample in cases { checkEq("release summary: " + sample.id, ReleaseSummary.text(sample.markdown, language: sample.language), sample.expected) }
    checkEq("release summary line is bounded", ReleaseSummary.text("- " + String(repeating: "x", count: 1000)).count, 142)
    let data = Data(#"{"tag_name":"v1.18.0","body":"- Clearer modes","draft":false}"#.utf8)
    checkEq("release parser keeps version", Updater.release(from: data)?.version, "1.18.0")
    checkEq("release parser keeps bounded notes", Updater.release(from: data)?.summary, "• Clearer modes")
    check("draft is never offered", Updater.release(from: Data(#"{"tag_name":"v1.18.0","draft":true}"#.utf8)) == nil)
    checkEq("missing notes keep update usable", Updater.release(from: Data(#"{"tag_name":"v1.18.0"}"#.utf8))?.summary, "")
    let saved = UserDefaults.standard.string(forKey: "voice.strength")
    defer { if let saved { UserDefaults.standard.set(saved, forKey: "voice.strength") } else { UserDefaults.standard.removeObject(forKey: "voice.strength") } }
    let settings = Settings()
    settings.strength = "concise"
    checkEq("the concise tier persists", Settings().strength, "concise")
}

// MARK: retry recordings are deleted after five minutes
do {
    KeychainStore.stub = [:]
    HistorySeal.reset()
    let suite = "typeleast.tests.audio-lifetime"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite); removeTestHistoryDB(suite)
    defer { defaults.removePersistentDomain(forName: suite); removeTestHistoryDB(suite) }
    checkEq("retry audio lives five minutes", HistoryStore.audioLifetime, 300)
    let store = HistoryStore(defaults: defaults, databaseURL: testHistoryDB(suite))
    store.keepsNothing = { false }
    func entry(_ id: String, age: TimeInterval) -> (LocalHistoryEntry, String) {
        let path = NSTemporaryDirectory() + "dsh-voice-test-" + UUID().uuidString + ".wav.sealed"
        FileManager.default.createFile(atPath: path, contents: Data([1, 2, 3]))
        return (LocalHistoryEntry(id: id, ts: Date().addingTimeInterval(-age), app: "x", language: "zh", strength: "prompt",
                                  raw: "r", text: "t", fallback: false, fallbackReason: nil, model: nil, msTotal: nil,
                                  audioPath: path, inserted: true, seconds: 1), path)
    }
    let (old, oldPath) = entry("old", age: 6 * 60)
    let (fresh, freshPath) = entry("fresh", age: 60)
    store.add(old)
    store.add(fresh)
    store.pruneAudio()
    check("a six-minute-old recording is deleted", !FileManager.default.fileExists(atPath: oldPath))
    checkEq("…and its entry no longer offers a retry", store.entries.first { $0.id == "old" }?.audioPath, nil)
    check("a one-minute-old recording stays", FileManager.default.fileExists(atPath: freshPath))
    try? FileManager.default.removeItem(atPath: freshPath)
}

// MARK: new-user guide: every entry names a place; a failed model download offers a mirror
do {
    let entries = SettingsGuide.entries
    checkEq("the guide lists four places", entries.count, 4)
    check("every guide entry says where it is", entries.allSatisfy { !$0.place.isEmpty })
    let apiKeyEntry = entries.first { $0.title == L10n.text("API Key") }
    checkEq("the API key lives under Settings › Models", apiKeyEntry?.category, .models)
    checkEq("the speech model lives under Settings › Models", entries.first { $0.title == L10n.text("语音模型") }?.category, .models)
    let model = AppModel()
    model.navigate(to: .history)
    if let apiKeyEntry { SettingsGuide.open(apiKeyEntry, in: model) }
    check("opening an entry presents the Settings window on its tab",
          model.settingsPresented && model.settingsCategory == .models)
    checkEq("the guide keeps the background page in place", model.page, .history)
    check("Skills & MCP is a Settings category without a guide entry",
          SettingsCategory.tools.title == L10n.harnessTitle && !entries.contains { $0.title == L10n.harnessTitle })
    func speech(_ json: String) -> SpeechStatus { try! JSONDecoder().decode(SpeechStatus.self, from: Data(json.utf8)) }
    check("an unreachable host is a network failure", speech(#"{"phase":"error","error":"could not reach huggingface.co: fetch failed"}"#).networkFailure)
    check("a failed catalog download is a network failure", speech(#"{"phase":"ready","operation":{"modelId":"x","phase":"error","received":0,"total":0,"error":"download-failed"}}"#).networkFailure)
    check("a checksum failure is not", !speech(#"{"phase":"ready","operation":{"modelId":"x","phase":"error","received":0,"total":0,"error":"checksum-mismatch"}}"#).networkFailure)
    check("a load failure is not", !speech(#"{"phase":"error","error":"model load failed"}"#).networkFailure)
    checkEq("the suggested mirror", ModelMirror.suggested, "https://hf-mirror.com")
}

// The menu bar menu builds every item it later updates (a missing one stops the app at launch).
do {
    let menu = MenuController()
    var state = MenuState()
    menu.apply(state)
    state.hint = "fixture"; state.serviceUp = true; state.accessibilityTrusted = true; state.phase = .recording
    menu.apply(state)
    check("the menu applies every state without a missing item", menu.menu.items.count > 5)
    NSStatusBar.system.removeStatusItem(menu.statusItem)
}

// AI cleanup migration uses a dedicated preference domain.
do {
    let suite = "typeleast.tests.ai-cleanup." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite); removeTestHistoryDB(suite) }
    defaults.set("promptbeta", forKey: "voice.strength")
    let migrated = Settings(defaults: defaults)
    checkEq("existing users migrate to unified dictation once", migrated.strength, "prompt")
    migrated.strength = "prompt"
    checkEq("later startups preserve chosen mode", Settings(defaults: defaults).strength, "prompt")
}

do {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let suite = "typeleast.tests.prompt-documents." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suite)
    }
    let settings = Settings(defaults: defaults, promptDirectory: directory)
    let config = directory.appendingPathComponent("config.json")
    let initialReview = try settings.readDeepSeekReview()
    checkEq("DeepSeek independent review starts on", initialReview, true)
    try settings.saveDeepSeekReview(true)
    let savedReview = try settings.readDeepSeekReview()
    checkEq("DeepSeek review is saved to the service config", savedReview, true)
    try Data(#"{"timeoutMs":25000,"deepSeekIntentReview":true}"#.utf8).write(to: config)
    try settings.saveDeepSeekReview(false)
    let updated = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any]
    checkEq("changing review preserves other service settings", updated?["timeoutMs"] as? Int, 25000)
    checkEq("turning review off persists false", updated?["deepSeekIntentReview"] as? Bool, false)
    try Data("broken".utf8).write(to: config)
    do {
        try settings.saveDeepSeekReview(true)
        check("cannot overwrite an unreadable service config", false)
    } catch {
        let original = try String(contentsOf: config, encoding: .utf8)
        checkEq("an unreadable service config is preserved", original, "broken")
    }

    let legacy = "  Translate to {{to}}.\n\nPreserve the paragraphs.  "
    defaults.set(legacy, forKey: "voice.translatePrompt")
    checkEq("existing translation preferences apply before opening the document",
            settings.customTranslatePrompt, legacy.trimmingCharacters(in: .whitespacesAndNewlines))

    let translation = try settings.preparePrompt(.translation)
    let exported = try String(contentsOf: translation, encoding: .utf8)
    checkEq("opening the translation document copies the previous prompt verbatim", exported, legacy)
    check("the previous translation preference is retired after the file is written",
          defaults.object(forKey: "voice.translatePrompt") == nil)

    try "  Use short sentences in {{to}}.\n\nKeep headings.  ".write(to: translation, atomically: true, encoding: .utf8)
    checkEq("the next translation reads an editor save without reopening settings",
            settings.customTranslatePrompt, "Use short sentences in {{to}}.\n\nKeep headings.")
    let reopened = try settings.preparePrompt(.translation)
    checkEq("the translation document keeps the same path when reopened", reopened, translation)
    checkEq("reopening a customized translation document leaves the edit in effect",
            settings.customTranslatePrompt, "Use short sentences in {{to}}.\n\nKeep headings.")

    let asr = PromptDocument(url: directory.appendingPathComponent(PromptKind.asrEngineering.filename))
    try asr.prepare { "Original ASR instructions\n" }
    try asr.write("保留原来的段落。\n\n保留术语。")
    let brief = PromptDocument(url: directory.appendingPathComponent("brief-cleanup.md"))
    let minimal = PromptDocument(url: directory.appendingPathComponent("minimal-cleanup.md"))
    try brief.write("短段落保留语气。")
    try minimal.write("保留短句。")
    let asrOpened = try settings.preparePrompt(.asrEngineering)
    checkEq("opening ASR preserves the path already used by the local service", asrOpened, asr.url)
    let asrText = try asr.read()
    checkEq("opening ASR keeps the existing multiline edit", asrText, "保留原来的段落。\n\n保留术语。")

    try settings.restorePrompt(.translation)
    check("the restored translation document uses the built-in prompt", settings.customTranslatePrompt == nil)
    let restored = try String(contentsOf: translation, encoding: .utf8)
    checkEq("restoring translation also updates the file already open in the editor", restored, Settings.defaultTranslatePrompt)
    let asrAfterRestore = try asr.read()
    checkEq("restoring translation leaves the ASR document independent", asrAfterRestore, asrText)
    let briefAfterRestore = try brief.read()
    checkEq("the existing brief cleanup document keeps the user's edit", briefAfterRestore, "短段落保留语气。")
    let minimalAfterRestore = try minimal.read()
    checkEq("the existing minimal cleanup document keeps the user's edit", minimalAfterRestore, "保留短句。")
} catch { check("external prompt documents", false, String(describing: error)) }

do {
    state.mode = "ok"
    _ = try client.dictateSync(wav:Wav.wrap(pcm:Data(repeating:0,count:3200)),language:"zh",appBundleId:"fictional.editor",strength:"promptbeta")
    checkEq("assistant request has explicit task header",state.lastRequest?.header("x-voice-task"),"assistant")
    check("progress request id is bounded",(state.lastRequest?.header("x-request-id").count ?? 0) == 36)
    checkEq("thirty-minute WAV is within the client ceiling",Wav.maxBytes,128*1024*1024)
    check("30-minute canonical WAV fits under Wav.maxBytes", 44 + 1800 * Recorder.bytesPerSecond <= Wav.maxBytes)
    checkEq("generation timeout covers recognition and cleanup",client.dictateTimeout,600)
    let progress=try JSONDecoder().decode(TaskProgress.self,from:Data(#"{"stage":"generating","completed":2,"total":5}"#.utf8))
    checkEq("progress uses actual chunk counts",progress.label,"thinking 2/5")
    let response=try JSONDecoder().decode(DictateResponse.self,from:Data(#"{"task":"assistant","text":"result"}"#.utf8))
    checkEq("task survives response decoding",response.task,"assistant")
} catch { check("unified task contract",false,String(describing:error)) }

do {
    state.mode = "slow-generation"
    let began = Date()
    DispatchQueue.global().asyncAfter(deadline:.now()+0.15) { client.cancelGeneration() }
    do {
        _ = try client.dictateSync(wav:Wav.wrap(pcm:Data(repeating:0,count:3200)),language:"zh",appBundleId:"fictional.editor",strength:"prompt")
        check("cancelled generation cannot return an insertable response",false)
    } catch { check("generation cancellation returns before the late provider",Date().timeIntervalSince(began)<0.9) }
    state.mode = "ok"
}

// An older model's stored hint must not silently turn into a new Fun-ASR declaration.
do {
    let suite = "typeleast.tests.fun-language." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("zh", forKey: "voice.language")
    let settings = Settings(defaults: defaults)
    checkEq("Fun defaults to auto instead of inheriting a hidden older hint", settings.recognitionLanguage(for: "mlx-fun-asr-nano-bf16"), "auto")
    checkEq("unknown speech model never inherits a hidden language hint", settings.recognitionLanguage(for: nil), "auto")
    checkEq("another model keeps the older language setting", settings.recognitionLanguage(for: "mlx-qwen3-asr-0.6b-bf16"), "zh")
    settings.funRecognitionLanguage = "zh"
    checkEq("an explicit Fun Chinese choice is applied", settings.recognitionLanguage(for: "mlx-fun-asr-nano-bf16"), "zh")
    checkEq("the explicit Fun choice persists", Settings(defaults: defaults).funRecognitionLanguage, "zh")
    settings.funRecognitionLanguage = "ko"
    checkEq("unsupported Fun choices fall back to auto", settings.funRecognitionLanguage, "auto")
    checkEq("changing the Fun choice does not replace the older setting", settings.language, "zh")
}

contextPreferencesTests()
meetingTests()
doubaoFileMeetingTests()
performanceRegressionTests()
dashboardMotionTests()

// Show the actual panel after the tests that observe application activation.
do {
    _ = NSApplication.shared
    dashboardWindowTests()
    doubaoHotwordsEditorTests()
    let bar = RecordingBar()
    bar.showThinking(detail: "Opening microphone", startingMicrophone: true)
    check("microphone startup shows the panel before capture starts", bar.isVisible)
    bar.showRecording(destination: "fixture", badge: "Dictation")
    checkEq("the visible startup panel enters recording", bar.phase, .recording)
    check("the recording panel remains visible after resizing", bar.isVisible)
    bar.hide()
    RunLoop.current.run(until: Date().addingTimeInterval(VoiceBarGeometry.opacityDuration + 0.1))
    check("the recording panel dismisses after the transition", !bar.isVisible)

    let earlier = bar.begin(handsFree: false)
    earlier.recording(destination: "fixture", badge: "")
    RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    checkEq("a held shortcut reaches 70 points wide", bar.capsuleSize?.width.rounded(), 70)
    checkEq("the listening capsule is 38 points high", bar.capsuleSize?.height.rounded(), 38)
    earlier.processing()
    let latest = bar.begin(handsFree: true)
    earlier.done()
    latest.recording(destination: "fixture", badge: "")
    earlier.cancel()
    earlier.level(1, elapsed: 10)
    checkEq("late callbacks cannot change the next capture", bar.phase, .recording)
    latest.level(0.8, elapsed: 1)
    RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    checkEq("hands-free listening reaches 116 points wide", bar.capsuleSize?.width.rounded(), 116)
    let recordingPanel = NSApplication.shared.windows.first {
        $0.isVisible && $0.contentView is RecordingOverlayHost
    }
    let buttons = (recordingPanel?.contentView as? RecordingOverlayHost)?.pill.subviews.compactMap { $0 as? NSButton } ?? []
    check("hands-free recording keeps its two controls", buttons.count == 2 && buttons.allSatisfy { !$0.isHidden })
    latest.done()
    checkEq("a completion callback cannot interrupt active recording", bar.phase, .recording)
    latest.processing()
    check("Thinking keeps cancel visible and hides the finish button", buttons.count == 2 && !buttons[0].isHidden && buttons[1].isHidden)
    check("Thinking passes mouse clicks through to the app below", recordingPanel?.ignoresMouseEvents == true)
    latest.recording(destination: "fixture", badge: "")
    checkEq("a late microphone callback cannot restart processing", bar.phase, .thinking)
    latest.done()
    check("success goes straight from Thinking to dismissal", bar.phase == .thinking || bar.phase == .hidden)
    RunLoop.current.run(until: Date().addingTimeInterval(VoiceBarGeometry.opacityDuration + 0.1))
    checkEq("Thinking closes at the end of its fade", bar.phase, .hidden)
    check("the success callback leaves no visible result capsule", !bar.isVisible)

    let cancelled = bar.begin(handsFree: true)
    cancelled.recording(destination: "fixture", badge: "")
    RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    cancelled.cancel()
    RunLoop.current.run(until: Date().addingTimeInterval(RecordingBar.cancelFadeDuration + 0.1))
    check("cancelling clears the capsule well before the ordinary fade", !bar.isVisible && bar.phase == .hidden)
    let afterCancel = bar.begin(handsFree: true)
    afterCancel.recording(destination: "fixture", badge: "")
    RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    checkEq("the capsule animates again after a cancelled recording", bar.capsuleSize?.width.rounded(), 116)
    afterCancel.cancel()
    let reopened = bar.begin(handsFree: true)
    RunLoop.current.run(until: Date().addingTimeInterval(RecordingBar.cancelFadeDuration + 0.1))
    check("a recording started during the cancel fade stays on screen", bar.isVisible && bar.phase == .thinking)

    reopened.recording(destination: "fixture", badge: "")
    reopened.processing()
    bar.beginCertification()
    if bar.canAnimatePaste {
        bar.finishWithPasteFinale()
        check("the finale runs on its own after the text is sent", bar.isPlayingPasteFinale && bar.isVisible)
        let next = bar.begin(handsFree: true)
        next.recording(destination: "fixture", badge: "")
        RunLoop.current.run(until: Date().addingTimeInterval(1.3))
        check("a new recording takes over the finale and is not dismissed by it",
              bar.isVisible && bar.phase == .recording && !bar.isPlayingPasteFinale)
        next.processing()
        bar.beginCertification()
        bar.finishWithPasteFinale()
        RunLoop.current.run(until: Date().addingTimeInterval(1.9))
        check("the finale ends by dismissing the capsule", !bar.isVisible && !bar.isPlayingPasteFinale)
    }

    let failed = bar.begin(handsFree: false)
    failed.recording(destination: "fixture", badge: "")
    failed.processing()
    failed.failed("Dictation failed")
    check("failure replaces Thinking with a visible capsule warning", bar.phase == .result && bar.isVisible)

    bar.flashSelectionCount(for: "你好，one two!")
    let countPanel = NSApplication.shared.windows.first {
        $0.isVisible && $0.contentView is RecordingOverlayHost
    }
    let countView = (countPanel?.contentView as? RecordingOverlayHost)?.pill
    check("selection count appears immediately at full opacity",
          bar.phase == .selectionCount && bar.isVisible && countPanel?.alphaValue == 1)
    check("selection count never takes focus or hits",
          countPanel?.canBecomeKey == false && countPanel?.ignoresMouseEvents == true)
    checkEq("the capsule makes its text count accessible", countView?.accessibilityValue() as? String, "4 words")
    let flash = RecordingBar.selectionCountHold + RecordingBar.selectionCountFade
    func waitForCapsuleDismissal() -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while bar.isVisible && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        return !bar.isVisible
    }
    check("selection count dismisses on its own", waitForCapsuleDismissal())
    bar.flashSelectionCount(for: "two words")
    let afterCount = bar.begin(handsFree: false)
    afterCount.recording(destination: "fixture", badge: "")
    RunLoop.current.run(until: Date().addingTimeInterval(flash + 0.12))
    checkEq("an earlier count cannot dismiss a new recording", bar.phase, .recording)
    afterCount.cancel()
    let capsuleDismissed = waitForCapsuleDismissal()
    check("capsule dismisses after cancel", capsuleDismissed)

    let speculative = bar.begin(handsFree: true)
    check("speculative Fn start opens the capsule immediately", bar.isVisible)
    speculative.cancelImmediate()
    check("speculative Fn chord handoff dismisses the capsule immediately without fading",
          !bar.isVisible && bar.phase == .hidden)

    let hintSuite = "typeleast.recording-hints." + UUID().uuidString
    let hintDefaults = UserDefaults(suiteName: hintSuite)!
    defer { hintDefaults.removePersistentDomain(forName: hintSuite) }
    let hintSettings = Settings(defaults: hintDefaults)
    var permissionsReady = false
    let tips = RecordingHints(settings: hintSettings, permissionsReady: { permissionsReady }, isIdle: { true })
    hintSettings.onboardingDone = true
    tips.permissionsChanged()
    check("welcome waits for permissions", !tips.isVisible && !hintSettings.recordingReadyHintShown)
    permissionsReady = true
    tips.permissionsChanged()
    check("welcome can stay visible without the recording capsule", tips.isVisible && capsuleDismissed)
    check("welcome writes the durable marker at presentation", hintDefaults.bool(forKey: "app-onboarding.onboardingCompletedFloatingBarStart"))
    tips.stop()
    tips.permissionsChanged()
    check("welcome does not reappear after the panel is recreated", !tips.isVisible)

    // Harness EQ floating SkillInvocationPanel & SkillInvocationState regression tests.
    var nav = SkillInvocationState()
    checkEq("empty skill list has zero pages", nav.pageCount(for: 0), 0)
    checkEq("empty skill list has empty page range", nav.pageIndices(for: 0), 0..<0)
    nav.step(1, total: 0)
    checkEq("stepping empty skill list keeps index at 0", nav.selectedIndex, 0)

    nav = SkillInvocationState()
    checkEq("single skill has one page", nav.pageCount(for: 1), 1)
    checkEq("single skill page range is 0..<1", nav.pageIndices(for: 1), 0..<1)
    nav.step(1, total: 1)
    checkEq("stepping forward on single skill stays at 0", nav.selectedIndex, 0)
    nav.step(-1, total: 1)
    checkEq("stepping backward on single skill stays at 0", nav.selectedIndex, 0)

    nav = SkillInvocationState()
    checkEq("six skills fit on one exact page", nav.pageCount(for: 6), 1)
    checkEq("six skills page range is 0..<6", nav.pageIndices(for: 6), 0..<6)
    nav.step(-1, total: 6)
    checkEq("stepping backward from first of six wraps to last", nav.selectedIndex, 5)
    nav.step(1, total: 6)
    checkEq("stepping forward from last of six wraps to first", nav.selectedIndex, 0)

    nav = SkillInvocationState()
    checkEq("seven skills span two pages", nav.pageCount(for: 7), 2)
    checkEq("seven skills page 1 has six unique items", nav.pageIndices(for: 7), 0..<6)
    nav.selectedIndex = 5
    nav.step(1, total: 7)
    checkEq("stepping past slot 6 advances to item 7", nav.selectedIndex, 6)
    checkEq("seven skills page 2 has only the 7th item without duplicates", nav.pageIndices(for: 7), 6..<7)
    check("slot 1 on page 2 is invalid when only 1 item exists on page 2", !nav.selectSlot(1, total: 7))
    check("slot 0 on page 2 selects item 7", nav.selectSlot(0, total: 7) && nav.selectedIndex == 6)
    nav.step(1, total: 7)
    checkEq("stepping forward from 7th item wraps to 1st", nav.selectedIndex, 0)
    nav.step(-1, total: 7)
    checkEq("stepping backward from 1st item wraps to 7th", nav.selectedIndex, 6)
    nav.selectedIndex = 2
    nav.stepPage(1, total: 7)
    checkEq("page forward from page 1 clamps to last item on partial page 2", nav.selectedIndex, 6)
    nav.stepPage(1, total: 7)
    checkEq("page forward from page 2 wraps to page 1", nav.selectedIndex, 0)
    nav.stepPage(-1, total: 7)
    checkEq("page backward from page 1 wraps to page 2", nav.selectedIndex, 6)

    let skillPanel = SkillInvocationPanel()
    skillPanel.show(targetName: "TextEdit", targetIcon: nil, onSettings: {}, onInvoke: { _ in })
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    let floating = skillPanel.panelWindow
    check("SkillInvocationPanel opens visibly", skillPanel.isOpen && floating != nil)
    check("SkillInvocationPanel stays nonactivating while accepting key events",
          floating?.styleMask.contains(.nonactivatingPanel) == true && floating?.canBecomeKey == true && floating?.canBecomeMain == false)
    checkEq("SkillInvocationPanel enforces its layout size", floating?.frame.size, SkillInvocationPanel.panelSize)
    func wheelBackdrop(in view: NSView) -> NSVisualEffectView? {
        if let glass = view as? NSVisualEffectView, glass.blendingMode == .behindWindow,
           glass.identifier?.rawValue == "harness.center-glass" { return glass }
        return view.subviews.lazy.compactMap(wheelBackdrop).first
    }
    let ringMaskData = floating?.contentView.flatMap(wheelBackdrop(in:))?.maskImage?.tiffRepresentation
    let ringMask = ringMaskData.flatMap(NSBitmapImageRep.init(data:))
    let centerAlphas = ringMask.map { bitmap in
        [1, 2, 3].compactMap {
            bitmap.colorAt(x: bitmap.pixelsWide * $0 / 4, y: bitmap.pixelsHigh / 2)?.alphaComponent
        }
    }
    check("the application hub uses one continuous behind-window material across both halves",
          centerAlphas.map { $0.count == 3 && $0.allSatisfy { $0 >= 0.99 } } == true)
    let veil = floating?.contentView.flatMap(wheelBackdrop(in:))?.subviews
        .first { $0.identifier?.rawValue == "harness.frosted-veil" }
    let veilBitmap = veil.flatMap { $0.bitmapImageRepForCachingDisplay(in: $0.bounds) }
    if let veil, let veilBitmap { veil.cacheDisplay(in: veil.bounds, to: veilBitmap) }
    check("the hub veil is nearly opaque inside the circle and leaves its corners clear",
          veilBitmap.map { bitmap in
              let center = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.alphaComponent ?? 0
              let corner = bitmap.colorAt(x: 1, y: 1)?.alphaComponent ?? 1
              return center >= 0.97 && corner <= 0.05
          } == true)
    skillPanel.close()
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    check("SkillInvocationPanel closes cleanly", !skillPanel.isOpen && skillPanel.panelWindow == nil)

    checkEq("a single Skill occupies a full ring", SkillRadialGeometry.sectorSweep(count: 1), 360.0)
    check("sector hit-testing wraps around the angle seam",
          SkillRadialGeometry.containsAngle(-178, center: 179, sweep: 12))
    check("the blank angular gap cannot select a neighboring sector",
          !SkillRadialGeometry.containsAngle(-60, center: -90, sweep: SkillRadialGeometry.sectorSweep(count: 6)))
    let wheelSide = SkillRadialGeometry.wheelSize
    let wheelBounds = CGRect(x: 0, y: 0, width: wheelSide, height: wheelSide)
    let ringRadii = [(SkillRadialGeometry.innerMinRadius, SkillRadialGeometry.innerMaxRadius),
                     (SkillRadialGeometry.outerMinRadius, SkillRadialGeometry.outerMaxRadius)]
    let labelsFit = ringRadii.allSatisfy { innerRadius, outerRadius in
        (1...SkillInvocationState.pageSize).allSatisfy { count in
            (0..<count).allSatisfy { slot in
                [0.0, 15, 30, 45].allSatisfy { offset in
                    let sector = RoundedAnnularSector(centerAngle: SkillRadialGeometry.sectorAngle(slot: slot, count: count) + offset,
                                                      sweep: SkillRadialGeometry.sectorSweep(count: count),
                                                      innerRadius: innerRadius, outerRadius: outerRadius)
                    let label = sector.labelLayout(in: wheelBounds)
                    let padded = label.rect.insetBy(dx: -2, dy: -2)
                    let outline = sector.path(in: wheelBounds)
                    return label.rect.width >= 20 && (1...2).contains(label.lines) && (0...4).allSatisfy { row in
                        (0...4).allSatisfy { column in
                            let point = CGPoint(x: padded.minX + padded.width * CGFloat(column) / 4,
                                                y: padded.minY + padded.height * CGFloat(row) / 4)
                            return outline.contains(label.pointInSector(point))
                        }
                    }
                }
            }
        }
    }
    check("Skill labels stay inside the rounded sectors with room on all sides", labelsFit)
    let sector = RoundedAnnularSector(centerAngle: -90, sweep: SkillRadialGeometry.sectorSweep(count: 6),
                                      innerRadius: 60, outerRadius: 122)
    let nearVisibleEdge = CGPoint(x: wheelSide / 2, y: wheelSide / 2 - 121)
    check("the visible sector rim is included in the hit zone",
          sector.path(in: wheelBounds).contains(nearVisibleEdge)
          && sector.interactionShape.path(in: wheelBounds).contains(nearVisibleEdge))
    let child = RoundedAnnularSector(centerAngle: -90, sweep: sector.sweep, innerRadius: 128, outerRadius: 168)
    let sibling = RoundedAnnularSector(centerAngle: -30, sweep: sector.sweep, innerRadius: 128, outerRadius: 168)
    let roots = [sector.interactionShape]
    let children = [child.interactionShape, sibling.interactionShape]
    func wheelPoint(radius: CGFloat, angle: Double) -> CGPoint {
        let radians = angle * .pi / 180
        return CGPoint(x: wheelSide / 2 + radius * cos(radians), y: wheelSide / 2 + radius * sin(radians))
    }
    let outsideRim = wheelPoint(radius: 171, angle: -90)
    check("hover and click reach beyond the outer painted rim",
          !child.path(in: wheelBounds).contains(outsideRim)
          && children[0].path(in: wheelBounds).contains(outsideRim)
          && SkillRadialGeometry.hit(at: outsideRim, roots: roots, children: children) == .child(0))
    let overlap = wheelPoint(radius: 118, angle: -90)
    checkEq("an open Skill branch wins the shared band", SkillRadialGeometry.hit(at: overlap, roots: roots, children: children), .child(0))
    checkEq("that band belongs to the folder before opening the branch",
            SkillRadialGeometry.hit(at: overlap, roots: roots, children: []), .root(0))
    checkEq("the folder remains reachable closer to the hub",
            SkillRadialGeometry.hit(at: wheelPoint(radius: 100, angle: -90), roots: roots, children: children), .root(0))
    checkEq("the expanded Skill sectors keep a narrow boundary between neighbors",
            SkillRadialGeometry.hit(at: wheelPoint(radius: 151, angle: -60), roots: roots, children: children), nil)
    checkEq("the center remains outside the sector hit zones",
            SkillRadialGeometry.hit(at: wheelPoint(radius: 40, angle: -90), roots: roots, children: children), nil)
    let branchAnchor = CGPoint(x: 174, y: 57)
    check("the outward branch corridor protects diagonal travel but excludes inward travel",
          SkillRadialGeometry.branchCorridorContains(CGPoint(x: 185, y: 43), from: branchAnchor, angle: -90)
          && !SkillRadialGeometry.branchCorridorContains(CGPoint(x: 174, y: 70), from: branchAnchor, angle: -90))
    check("the preview corridor connects the hovered point to either side of the preview",
          SkillPointerCorridor.contains(CGPoint(x: 20, y: 3), apex: .zero,
                                        edgeStart: CGPoint(x: 30, y: -10), edgeEnd: CGPoint(x: 30, y: 10))
          && SkillPointerCorridor.contains(CGPoint(x: -20, y: 3), apex: .zero,
                                           edgeStart: CGPoint(x: -30, y: -10), edgeEnd: CGPoint(x: -30, y: 10))
          && !SkillPointerCorridor.contains(CGPoint(x: 20, y: 20), apex: .zero,
                                            edgeStart: CGPoint(x: 30, y: -10), edgeEnd: CGPoint(x: 30, y: 10)))

    let fans = (0..<4).map { slot in
        RoundedAnnularSector(centerAngle: Double(slot) * 90, sweep: 86.5, innerRadius: 128, outerRadius: 168).fullFan(count: 4)
    }
    for (angle, slot) in [(0.0, 0), (90, 1), (180, 2), (-90, 3)] {
        for radius: CGFloat in [49, 90, 125, 168] {
            let point = wheelPoint(radius: radius, angle: angle)
            checkEq("locked MCP hover covers both rings and their gap", SkillRadialGeometry.hit(at: point, roots: roots, children: fans), .child(slot))
            check("click uses the same MCP fan", fans[slot].path(in: wheelBounds).contains(point))
        }
    }
    var locked = SkillWheelHoverState()
    locked.move(to: .root("folder:mcp"))
    locked.move(to: .child("github"))
    locked.move(to: .root("coding"))
    check("sweeping across inner folders stays locked to MCP", locked.lockedToMCP && locked.pending == nil && locked.active == "folder:mcp")
    locked.move(to: .outside)
    check("moving outside the MCP wheel schedules collapse", locked.pending == .collapse)
    locked.settle(.collapse)
    check("settling collapse unlocks and closes the MCP folder", !locked.lockedToMCP && locked.active == nil)
    var wheel = SkillWheelHoverState()
    check("the wheel starts with no highlighted folder", wheel.active == nil)
    wheel.move(to: .root("folder-a"))
    checkEq("first hover opens its folder immediately", wheel.active, "folder-a")
    wheel.move(to: .root("folder-b"))
    checkEq("crossing another folder defers its selection", wheel.pending, .switchRoot("folder-b"))
    wheel.move(to: .transit)
    wheel.settle(.switchRoot("folder-b"))
    check("crossing the safe corridor preserves the visible branch without arming a Skill",
          wheel.active == "folder-a" && wheel.pending == nil && wheel.hit == .transit)
    wheel.move(to: .child("skill-a"))
    wheel.settle(.switchRoot("folder-b"))
    checkEq("reaching a child cancels the pending branch switch", wheel.active, "folder-a")
    checkEq("the outer Skill is the active hover target", wheel.hit, .child("skill-a"))
    wheel.move(to: .outside)
    checkEq("crossing the gap immediately disarms invocation", wheel.hit, .outside)
    wheel.settle(.collapse)
    check("leaving the wheel collapses the outer ring", wheel.active == nil)
}

// MARK: FormulaFormat setting and HTTP wire forwarding
do {
    let suiteName = "typeleast.test.formulaFormat.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    let settings = Settings(defaults: defaults)
    checkEq("formulaFormat defaults to unicode", settings.formulaFormat, FormulaFormat.unicode.rawValue)
    settings.formulaFormat = FormulaFormat.latex.rawValue
    checkEq("formulaFormat persists latex", settings.formulaFormat, FormulaFormat.latex.rawValue)
    defaults.set("invalid", forKey: "voice.formulaFormat")
    checkEq("invalid formulaFormat falls back to unicode", settings.formulaFormat, FormulaFormat.unicode.rawValue)
    defaults.removePersistentDomain(forName: suiteName)

    state.mode = "health"
    _ = try? client.dictateSync(wav: wav, language: "zh", appBundleId: "com.apple.TextEdit", strength: "prompt",
                                formulaFormat: FormulaFormat.latex.rawValue)
    checkEq("dictate sends x-voice-formula-format header", state.lastRequest?.header("x-voice-formula-format"), "latex")
    _ = try? client.polishSync(text: "德尔塔 t", language: "zh", strength: "prompt", llm: nil,
                               translateTo: nil, variants: nil, formulaFormat: FormulaFormat.unicode.rawValue)
    let polishBody = (try? JSONSerialization.jsonObject(with: state.lastRequest?.body ?? Data())) as? [String: Any] ?? [:]
    checkEq("polish sends formulaFormat in JSON body", polishBody["formulaFormat"] as? String, "unicode")
    _ = try? client.betaSync(sessionId: "s", skip: true, appBundleId: "com.apple.TextEdit", llm: nil,
                             formulaFormat: FormulaFormat.latex.rawValue)
    checkEq("beta sends x-voice-formula-format header", state.lastRequest?.header("x-voice-formula-format"), "latex")
}

// MARK: 30-minute recording migration & prolonged silence auto-stop
do {
    // 1. Settings migration upgrades legacy 600 s cap to 1800 s (30 min) while preserving higher caps.
    let suiteLegacy = "typeleast.test.maxSeconds.legacy.\(UUID().uuidString)"
    let defaultsLegacy = UserDefaults(suiteName: suiteLegacy)!
    defaultsLegacy.removePersistentDomain(forName: suiteLegacy)
    defaultsLegacy.set(true, forKey: "voice.unifiedDictation.v1")
    defaultsLegacy.set(600, forKey: "voice.maxSeconds")
    let legacySettings = Settings(defaults: defaultsLegacy)
    checkEq("legacy 10-minute maxSeconds migrates to 30 minutes", legacySettings.maxSeconds, 1800)
    defaultsLegacy.removePersistentDomain(forName: suiteLegacy)

    let suiteCustom = "typeleast.test.maxSeconds.custom.\(UUID().uuidString)"
    let defaultsCustom = UserDefaults(suiteName: suiteCustom)!
    defaultsCustom.removePersistentDomain(forName: suiteCustom)
    defaultsCustom.set(true, forKey: "voice.unifiedDictation.v1")
    defaultsCustom.set(3600, forKey: "voice.maxSeconds")
    let customSettings = Settings(defaults: defaultsCustom)
    checkEq("custom 60-minute maxSeconds is preserved", customSettings.maxSeconds, 3600)
    defaultsCustom.removePersistentDomain(forName: suiteCustom)

    // 2. SilenceAutoStopPolicy ignores transient clicks, resets on real speech, fires once at timeout.
    var policy = SilenceAutoStopPolicy(timeoutSeconds: 120, voiceThreshold: 0.08, minVoiceBurst: 0.20)
    policy.reset(at: 100.0)
    check("silence at 50 s does not trigger", !policy.update(voiceLevel: 0.0, at: 150.0))
    // Single 50 ms keyboard click must NOT reset the silence timer.
    check("brief transient spike does not trigger", !policy.update(voiceLevel: 0.45, at: 180.00))
    check("return to silence after brief spike does not trigger yet", !policy.update(voiceLevel: 0.0, at: 180.05))
    check("silence at 119.9 s does not trigger yet", !policy.update(voiceLevel: 0.0, at: 219.9))
    check("continuous silence reaches 120 s despite brief transient click", policy.update(voiceLevel: 0.0, at: 220.0))
    check("policy fires only once per recording", !policy.update(voiceLevel: 0.0, at: 225.0))

    // Sustained speech (>= 0.20 s) resets the silence timer.
    policy.reset(at: 1000.0)
    _ = policy.update(voiceLevel: 0.0, at: 1090.0)
    for step in 0...5 {
        _ = policy.update(voiceLevel: 0.35, at: 1095.0 + Double(step) * 0.05) // 0.25 s burst ending at 1095.25
    }
    check("silence 100 s after speech does not trigger", !policy.update(voiceLevel: 0.0, at: 1195.25))
    check("silence 119.9 s after speech does not trigger", !policy.update(voiceLevel: 0.0, at: 1215.15))
    check("silence 120 s after speech triggers", policy.update(voiceLevel: 0.0, at: 1215.25))

    // 3. Silence auto-stop finishRequest saves raw-only in History, does not paste, does not touch clipboard.
    let silenceSuite = "typeleast.test.silenceFinish.\(UUID().uuidString)"
    let silenceDefaults = UserDefaults(suiteName: silenceSuite)!
    silenceDefaults.removePersistentDomain(forName: silenceSuite)
    let silenceSettings = Settings(defaults: silenceDefaults)
    let silenceHistory = HistoryStore(defaults: silenceDefaults, databaseURL: testHistoryDB(silenceSuite))
    var clipboardCopied = false
    var lastHint: String? = nil
    let silenceModel = AppModel(loadCacheImmediately: false)
    let silenceBar = RecordingBar()
    defer {
        silenceBar.hide()
        let deadline = Date().addingTimeInterval(2)
        while silenceBar.isVisible, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }
    let silenceBeta = BetaController(host: .init(show: { _, _, _ in }, hide: {}, busy: { _ in }, cancel: { _ in }))
    let silenceController = DictationController(host: DictationController.Host(
        settings: silenceSettings, client: client, model: silenceModel, beta: silenceBeta,
        recorder: Recorder(), recordingBar: silenceBar, idleBar: IdleBar(),
        applyState: {}, updateIdleBar: {},
        setHint: { text, _ in lastHint = text }, hint: { lastHint },
        registerEscape: {}, unregisterEscape: {}, showSettings: {}, scheduleHealthRetry: {},
        copyRetryResult: { _ in clipboardCopied = true }
    ), history: silenceHistory)

    var rawResp = DictateResponse(text: "刚刚说了一段话后来忘了关录音", raw: "刚刚说了一段话后来忘了关录音", fallback: true)
    rawResp.fallbackReason = "silence-timeout"
    rawResp.task = "dictation"
    rawResp.model = "豆包 ASR 2.0"
    silenceController.finishRequest(.success(rawResp), appBundleId: "com.apple.TextEdit", language: "zh",
                                    strength: "prompt", audioPath: nil, seconds: 145, field: nil, insert: false,
                                    keepRawOnlyInHistory: true)
    check("silence auto-stop does not overwrite clipboard", !clipboardCopied)
    checkEq("silence auto-stop saves one history entry", silenceHistory.entries.count, 1)
    if let saved = silenceHistory.entries.first {
        checkEq("saved raw transcript matches", saved.raw, "刚刚说了一段话后来忘了关录音")
        checkEq("saved display text is raw transcript", saved.displayText, "刚刚说了一段话后来忘了关录音")
        check("saved entry is marked not inserted", !saved.inserted)
        check("saved entry is marked fallback raw-only", saved.fallback && saved.fallbackReason == "silence-timeout")
        check("saved silence-timeout entry can be polished from raw", saved.canRetryCleanup && saved.canRepolishFromRaw)
    }

    // Empty / noise-only silence auto-stop does not add an empty history row.
    let emptyResp = DictateResponse(text: "", raw: "", fallback: false)
    silenceController.finishRequest(.success(emptyResp), appBundleId: "com.apple.TextEdit", language: "zh",
                                    strength: "prompt", audioPath: nil, seconds: 120, field: nil, insert: false,
                                    keepRawOnlyInHistory: true)
    checkEq("empty silence auto-stop does not add a blank history entry", silenceHistory.entries.count, 1)
    check("empty silence auto-stop still leaves clipboard untouched", !clipboardCopied)

    // 4. Retrying a saved silence-timeout entry while offline preserves the visible raw text.
    if let savedID = silenceHistory.entries.first?.id {
        var offlineCleanup = DictateResponse(text: "", raw: "刚刚说了一段话后来忘了关录音", fallback: true)
        offlineCleanup.fallbackReason = "model-error:ENOTFOUND"
        offlineCleanup.task = "dictation"
        silenceController.finishRequest(.success(offlineCleanup), appBundleId: "com.apple.TextEdit", language: "zh",
                                        strength: "prompt", audioPath: nil, seconds: 145, field: nil, insert: false,
                                        retryEntryID: savedID, recoveringFailure: true)
        if let after = silenceHistory.entries.first(where: { $0.id == savedID }) {
            checkEq("failed offline repolish keeps silence-timeout displayText intact", after.displayText, "刚刚说了一段话后来忘了关录音")
            checkEq("failed offline repolish keeps silence-timeout reason intact", after.fallbackReason, "silence-timeout")
        } else {
            check("failed offline repolish kept the history entry", false)
        }
    }

    // 5. Offline recognition failure gives clear offline message (with and without retained audio).
    silenceController.finishRequest(.failure(URLError(.notConnectedToInternet)), appBundleId: "com.apple.TextEdit",
                                    language: "zh", strength: "prompt", audioPath: nil, seconds: 15, field: nil,
                                    insert: true, usesOnlineASR: true, failedRecognition: .doubao)
    checkEq("offline ASR failure shows clear offline hint", lastHint, "网络未连接，已停止（offline）")
    check("offline ASR failure leaves clipboard untouched", !clipboardCopied)

    // 6. UX notices: warning capsule shows full text (never crushed to 70px '错误'), 30-min cap uses minutes, offline LLM errors are human-readable.
    var warnModel = RecordingBarModel()
    warnModel.showResult("静音已结束，原文已存历史", warning: true)
    check("warning pill expands to show silence notice", PillView.width(for: warnModel, limit: 1800) > 120)
    warnModel.showResult("网络未连接，已停止（offline）", warning: true)
    check("warning pill expands to show offline notice", PillView.width(for: warnModel, limit: 1800) > 120)
    warnModel.showResult(String(repeating: "误", count: 99), warning: true)
    check("very long warning pill never exceeds 340px", PillView.width(for: warnModel, limit: 1800) <= 340)
    checkEq("30-min cap notice formats cleanly in minutes", DictationController.limitReachedNotice(seconds: 1800), "已到 30 分钟上限，正在整理…")
    checkEq("short cap notice formats in seconds", DictationController.limitReachedNotice(seconds: 45), "已到 45 秒上限，正在整理…")
    checkEq("offline ENOTFOUND maps to offline cleanup notice", DictationController.cleanupFailureNotice(code: "model-error:ENOTFOUND", offline: true), "网络未连接，整理未完成")
    checkEq("reachable ENOTFOUND maps to unreachable cleanup notice", DictationController.cleanupFailureNotice(code: "model-error:ENOTFOUND", offline: false), "无法连接整理模型，整理未完成")
    checkEq("timeout maps to readable cleanup notice", DictationController.cleanupFailureNotice(code: "model-timeout", offline: false), "整理超时，请重试")
    checkEq("401 maps to auth cleanup notice", DictationController.cleanupFailureNotice(code: "model-error:HTTP_401", offline: false), "整理模型授权失败，请检查 Key")
    checkEq("429 maps to rate limit cleanup notice", DictationController.cleanupFailureNotice(code: "model-error:HTTP_429", offline: false), "整理模型请求过于频繁，请稍后重试")

    // 7. 30-minute SilenceAutoStopPolicy stress test (36,000 ticks at 50 ms) with NaN / Inf / negative / clicks / 30s pauses.
    var stressPolicy = SilenceAutoStopPolicy(timeoutSeconds: 120, voiceThreshold: 0.08, minVoiceBurst: 0.20)
    stressPolicy.reset(at: 0)
    var stressTriggeredCount = 0
    var simTime: TimeInterval = 0
    for tick in 0..<36_000 { // 30 minutes
        simTime = Double(tick) * 0.05
        let level: Float
        if tick % 1200 == 10 { level = .nan }
        else if tick % 1200 == 20 { level = .infinity }
        else if tick % 1200 == 30 { level = -1.0 }
        else if tick % 400 == 50 { level = 0.9 } // isolated 50 ms click every 20 s
        else if (tick % 800) < 20 { level = 0.35 } // 1 s speech every 40 s (pauses = 39 s)
        else { level = 0.01 }
        if stressPolicy.update(voiceLevel: level, at: simTime) { stressTriggeredCount += 1 }
    }
    checkEq("30-min active dictation with 39s pauses, clicks, and NaN/Inf never falsely auto-stops", stressTriggeredCount, 0)

    // 8. 30-minute WAV / splitDoubaoPCM slice safety & exact byte conservation.
    let pcm30 = Data(count: 1800 * Recorder.bytesPerSecond)
    let wav30 = Wav.wrap(pcm: pcm30)
    check("30-min WAV is canonical and fits within Wav.maxBytes", Wav.isCanonical(wav30) && wav30.count <= Wav.maxBytes)
    let segs30 = OnlineASR.splitDoubaoPCM(wav30.dropFirst(44))
    let conserved = segs30.reduce(0) { $0 + $1.pcm.count }
    check("30-min Doubao splitDoubaoPCM preserves every byte without crashing", segs30.count >= 10 && conserved == pcm30.count)

    // 9. DictationSpelling clip allows timestamps > 10 minutes (e.g. 25 min in a 30-min recording).
    let longReview = DictationSpelling.Review(original: "TypeList", spelling: "TypeLeast", startMilliseconds: 1_500_000, endMilliseconds: 1_500_600)
    let clip = DictationSpelling.clip(longReview, from: wav30)
    check("DictationSpelling clips timestamps past 10 min in a 30-min recording", clip != nil && Wav.isCanonical(clip!))

    silenceDefaults.removePersistentDomain(forName: silenceSuite)
}

server.stop()
print("")
print("TESTS: " + String(passed) + " passed, " + String(failed) + " failed")
exit(failed == 0 ? 0 : 1)
