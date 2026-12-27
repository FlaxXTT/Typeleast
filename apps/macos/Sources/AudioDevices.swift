import AVFoundation
import CoreAudio
import AudioToolbox
import Combine

// AudioDevices.swift - microphone list, a live level meter for Settings and
// onboarding, and "mute other audio while dictating".

struct AudioInputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

enum AudioDevices {
    /// Posted on the main thread when a device is plugged in or removed.
    static let didChange = Notification.Name("com.dsh.voice.audio-devices-changed")
    /// Posted on the main thread when macOS switches to another default microphone.
    static let defaultInputDidChange = Notification.Name("com.dsh.voice.default-input-changed")

    /// Listen for device changes from now on; repeated calls do nothing.
    static func startWatching() { _ = watching }
    private static let watching: Bool = {
        for (selector, name) in [(kAudioHardwarePropertyDevices, didChange),
                                 (kAudioHardwarePropertyDefaultInputDevice, defaultInputDidChange)] {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in
                NotificationCenter.default.post(name: name, object: nil)
            }
        }
        return true
    }()

    /// Every device with at least one input channel.
    static func inputs() -> [AudioInputDevice] {
        deviceIDs(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices).compactMap { id in
            guard inputChannels(id) > 0, let uid = string(id, kAudioDevicePropertyDeviceUID),
                  let name = string(id, kAudioObjectPropertyName) else { return nil }
            return AudioInputDevice(id: id, uid: uid, name: name)
        }
    }

    /// Resolve a stored UID to a live device id; empty or unknown means "system default".
    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        guard !uid.isEmpty else { return nil }
        return inputs().first(where: { $0.uid == uid })?.id
    }

    /// Name from the engine's live route after it starts. Core Audio combines the
    /// default microphone and speakers into a private aggregate for automatic input.
    static func recordingInputName(for id: AudioDeviceID?,
                                   inputName: (AudioDeviceID) -> String? = namedInput,
                                   activeMembers: (AudioDeviceID) -> [AudioDeviceID] = activeSubdevices,
                                   defaultInput: () -> AudioDeviceID? = systemDefaultInput) -> String? {
        guard let id, let name = inputName(id) else { return nil }
        guard name.hasPrefix("CADefaultDeviceAggregate-") else { return name }
        let members = activeMembers(id).compactMap { member in
            inputName(member).map { (id: member, name: $0) }
        }
        let defaultID = defaultInput()
        if let matching = members.first(where: { $0.id == defaultID }) { return matching.name }
        if members.count == 1 { return members.first?.name }
        if members.isEmpty { return defaultID.flatMap(inputName) }
        return nil
    }

    private static func namedInput(_ id: AudioDeviceID) -> String? {
        guard inputChannels(id) > 0 else { return nil }
        return string(id, kAudioObjectPropertyName)
    }

    private static func activeSubdevices(_ id: AudioDeviceID) -> [AudioDeviceID] {
        deviceIDs(id, kAudioAggregateDevicePropertyActiveSubDeviceList)
    }

    static func systemDefaultInput() -> AudioDeviceID? {
        deviceIDs(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice).first
    }

    private static func deviceIDs(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let stride = MemoryLayout<AudioDeviceID>.stride
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr,
              size > 0, Int(size).isMultiple(of: stride) else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / stride)
        let status = ids.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr else { return [] }
        return ids.prefix(Int(size) / stride).filter { $0 != kAudioObjectUnknown }
    }

    private static func inputChannels(_ id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
              let result = value?.takeRetainedValue() else { return nil }
        return result as String
    }
}

/// Point an engine's input node at a specific device before it starts.
enum AudioInputSelector {
    /// Read the device the engine actually opened, after the selected input was applied.
    static func currentDeviceID(in engine: AVAudioEngine) -> AudioDeviceID? {
        guard let unit = engine.inputNode.audioUnit else { return nil }
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                   kAudioUnitScope_Global, 0, &id, &size) == noErr, id != 0 else { return nil }
        return id
    }

    @discardableResult
    static func apply(deviceID: AudioDeviceID?, to engine: AVAudioEngine) -> Bool {
        guard var id = deviceID, let unit = engine.inputNode.audioUnit else { return false }
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                          kAudioUnitScope_Global, 0, &id,
                                          UInt32(MemoryLayout<AudioDeviceID>.size))
        return status == noErr
    }
}

/// A short-lived meter for "speak to test your microphone" (its bars turn blue when it
/// hears you). Runs only after the user presses a test button, at most
/// `maxSeconds`, and stops when its page goes away.
final class MicMeter: ObservableObject {
    @Published private(set) var level: Float = 0
    @Published private(set) var running = false
    @Published private(set) var heardVoice = false

    private var engine: AVAudioEngine?
    private var autoStop: Timer?

    /// The test closes the microphone on its own after this long, so a Settings page
    /// left open (even behind other windows) can never keep listening.
    static let maxSeconds: TimeInterval = 15

    /// Opens the microphone. Call ONLY from an explicit user action (a "test" button):
    /// never from onAppear, so showing a page alone never turns the microphone on.
    func start(deviceUID: String) {
        stop()
        heardVoice = false
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        let engine = AVAudioEngine()
        AudioInputSelector.apply(deviceID: AudioDevices.deviceID(forUID: deviceUID), to: engine)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            let rms = Recorder.rms(of: buffer)
            DispatchQueue.main.async {
                guard let self = self, self.running else { return }
                self.level = Recorder.smoothLevel(previous: self.level, sample: Recorder.loudness(rms: rms))
                if rms > 0.02 { self.heardVoice = true }
            }
        }
        do {
            try engine.start()
            self.engine = engine
            running = true
            autoStop = Timer.scheduledTimer(withTimeInterval: MicMeter.maxSeconds, repeats: false) { [weak self] _ in
                self?.stop()
            }
        } catch {
            input.removeTap(onBus: 0)
        }
    }

    func stop() {
        autoStop?.invalidate()
        autoStop = nil
        if let engine = engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        running = false
        level = 0
    }
}

/// Mute the default output device for the length of a dictation, then put it back
/// exactly as it was. Never unmutes something the user had muted themselves.
/// CoreAudio HAL property calls run on a dedicated serial queue so Bluetooth
/// routing changes never stall the UI thread during capsule animations.
final class OutputMuter {
    static let shared = OutputMuter()
    private let queue = DispatchQueue(label: "com.dsh.voice.output-muter", qos: .userInitiated)
    private var mutedDevice: AudioDeviceID?
    private var generation: UInt64 = 0

    func muteIfNeeded() {
        queue.async {
            guard self.mutedDevice == nil, let device = self.defaultOutput(), let muted = self.isMuted(device), !muted else { return }
            if self.setMuted(device, true) { self.mutedDevice = device }
        }
    }

    func restore() {
        queue.async {
            self.restoreLocked()
        }
    }

    /// Synchronous restore for app termination so output is unmuted before exit.
    func restoreSync() {
        queue.sync {
            self.restoreLocked()
        }
    }

    private func restoreLocked() {
        generation &+= 1
        guard let device = mutedDevice else { return }
        _ = setMuted(device, false)
        mutedDevice = nil
    }

    private func defaultOutput() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != 0 else { return nil }
        return id
    }

    private func muteAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                   mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private func isMuted(_ device: AudioDeviceID) -> Bool? {
        var address = muteAddress()
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    private func setMuted(_ device: AudioDeviceID, _ muted: Bool) -> Bool {
        var address = muteAddress()
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }
}
