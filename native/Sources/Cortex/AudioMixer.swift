import AppKit
import CoreAudio
import AudioToolbox
import Combine

/// Per-app audio: volume (0–200 %, so quiet apps can be boosted), mute, output device and an EQ preset for
/// each app that's playing, plus a global microphone mute and auto-ducking while the mic is in use.
///
/// How: macOS 14.2+ process taps. For an app you change, AIO taps its audio (which silences the original),
/// applies gain/EQ, and plays it to the chosen device through a private aggregate device. Apps left at 100 %
/// on the default device aren't touched at all. Needs the "System Audio Recording" permission, asked once.
struct AudioApp: Identifiable, Equatable {
    let objectID: AudioObjectID
    let pid: pid_t
    let bundleID: String
    let name: String
    var id: String { bundleID.isEmpty ? "\(pid)" : bundleID }
}

struct AudioDevice: Identifiable, Equatable, Hashable {
    let id: AudioObjectID
    let uid: String
    let name: String
}

enum EQPreset: String, CaseIterable, Identifiable {
    case flat, voice, bass, treble
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct AppAudioSettings: Codable, Equatable {
    var volume: Double = 1          // 0…2
    var muted = false
    var deviceUID: String?          // nil = system default output
    var eq = "flat"
    var isDefault: Bool { abs(volume - 1) < 0.005 && !muted && deviceUID == nil && eq == "flat" }
}

@MainActor
final class AudioMixer: ObservableObject {
    static let shared = AudioMixer()

    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var outputs: [AudioDevice] = []
    @Published private(set) var settings: [String: AppAudioSettings] = [:]
    @Published private(set) var micMuted = false
    @Published private(set) var lastError: String?
    @Published var autoDuck = true { didSet { UserDefaults.standard.set(autoDuck, forKey: "aio.autoDuck") } }

    private var taps: [String: AnyObject] = [:]   // ProcessTap, kept as AnyObject so the type can be 14.2-only
    private var ducking = false
    private var cancellables = Set<AnyCancellable>()
    private var timer: Timer?

    static var supported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    private init() {
        autoDuck = UserDefaults.standard.object(forKey: "aio.autoDuck") as? Bool ?? true
        if let d = UserDefaults.standard.data(forKey: "aio.appAudio"), let s = try? JSONDecoder().decode([String: AppAudioSettings].self, from: d) { settings = s }
        micMuted = Self.inputMuted()
    }

    /// Starts watching which apps play audio (only while a panel is open, or while taps are active).
    func start() {
        refresh()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in MainActor.assumeIsolated { AudioMixer.shared.refresh() } }
        PrivacyIndicators.shared.$micInUse.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] on in self?.duck(on) }.store(in: &cancellables)
    }

    func refresh() {
        outputs = Self.outputDevices()
        apps = Self.audioApps()
        // Re-apply saved settings to apps that (re)started playing.
        for app in apps { if let s = settings[app.id], !s.isDefault, taps[app.id] == nil { apply(app) } }
        // Drop taps for apps that quit.
        for key in taps.keys where !apps.contains(where: { $0.id == key }) { stopTap(key) }
    }

    func setting(for app: AudioApp) -> AppAudioSettings { settings[app.id] ?? AppAudioSettings() }

    func update(_ app: AudioApp, _ change: (inout AppAudioSettings) -> Void) {
        var s = setting(for: app)
        change(&s)
        settings[app.id] = s.isDefault ? nil : s
        save()
        apply(app)
    }

    private func apply(_ app: AudioApp) {
        guard #available(macOS 14.2, *) else { lastError = "Per-app audio needs macOS 14.2 or later"; return }
        let s = setting(for: app)
        let gain = s.muted ? 0 : (ducking && isDuckTarget(app) ? s.volume * 0.25 : s.volume)
        if s.isDefault && !(ducking && isDuckTarget(app)) { stopTap(app.id); return }
        if let tap = taps[app.id] as? ProcessTap, tap.deviceUID == (s.deviceUID ?? Self.defaultOutputUID()) {
            tap.gain = Float(gain); tap.eq = EQPreset(rawValue: s.eq) ?? .flat
            return
        }
        stopTap(app.id)
        do {
            let tap = try ProcessTap(process: app.objectID, deviceUID: s.deviceUID ?? Self.defaultOutputUID(), name: app.name)
            tap.gain = Float(gain); tap.eq = EQPreset(rawValue: s.eq) ?? .flat
            try tap.start()
            taps[app.id] = tap
            lastError = nil
        } catch {
            lastError = "\(app.name): \(error.localizedDescription). Allow AIO under System Settings → Privacy & Security → Screen & System Audio Recording (System Audio Recording Only)."
            Log.warn("audio tap \(app.name): \(error.localizedDescription)")
        }
    }

    private func stopTap(_ key: String) {
        if #available(macOS 14.2, *), let tap = taps[key] as? ProcessTap { tap.stop() }
        taps[key] = nil
    }

    func stopAll() { for k in taps.keys { stopTap(k) } }

    private func save() {
        if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: "aio.appAudio") }
    }

    // MARK: auto-duck

    /// While the mic is in use (a call, a voice note), whatever is playing music drops to a quarter.
    private func duck(_ micOn: Bool) {
        guard autoDuck, Self.supported else { return }
        ducking = micOn
        for app in apps where isDuckTarget(app) { apply(app) }
    }

    private func isDuckTarget(_ app: AudioApp) -> Bool {
        let callApps = ["us.zoom.xos", "com.microsoft.teams2", "com.apple.FaceTime", "net.whatsapp.WhatsApp", "com.hnc.Discord", "com.tinyspeck.slackmacgap"]
        if callApps.contains(app.bundleID) { return false }
        return ["com.apple.Music", "com.spotify.client", "com.apple.TV", "org.videolan.vlc"].contains(app.bundleID)
            || app.bundleID.contains("Browser") || app.bundleID.contains("Chrome") || app.bundleID.contains("Safari") || app.bundleID.contains("firefox") || app.bundleID.contains("brave")
    }

    // MARK: microphone

    func toggleMic() {
        let dev = Self.defaultDevice(input: true)
        guard dev != 0 else { return }
        var mute: UInt32 = micMuted ? 0 : 1
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var ok = AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &mute) == noErr
        if !ok {
            // Some mics have no mute switch: use input volume 0 instead.
            var vol: Float32 = micMuted ? 1 : 0
            addr.mSelector = kAudioDevicePropertyVolumeScalar
            ok = AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &vol) == noErr
        }
        if ok { micMuted.toggle() }
        Toast.show(micMuted ? "mic.slash.fill" : "mic.fill", micMuted ? "Microphone muted in every app" : "Microphone on")
    }

    nonisolated static func inputMuted() -> Bool {
        let dev = defaultDevice(input: true)
        var mute: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &mute) == noErr && mute == 1
    }

    // MARK: Core Audio queries

    nonisolated static func defaultDevice(input: Bool) -> AudioObjectID {
        var id = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    nonisolated static func string(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    nonisolated static func defaultOutputUID() -> String { string(defaultDevice(input: false), kAudioDevicePropertyDeviceUID) ?? "" }

    nonisolated static func objects(_ selector: AudioObjectPropertySelector, of obj: AudioObjectID = AudioObjectID(kAudioObjectSystemObject)) -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    nonisolated static func outputDevices() -> [AudioDevice] {
        objects(kAudioHardwarePropertyDevices).compactMap { id in
            var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.hasPrefix("aio-"),
                  let name = string(id, kAudioObjectPropertyName) else { return nil }
            return AudioDevice(id: id, uid: uid, name: name)
        }
    }

    /// Apps with audio output running right now (macOS 14.2+ process objects).
    nonisolated static func audioApps() -> [AudioApp] {
        guard #available(macOS 14.2, *) else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        var seen = Set<String>()
        return objects(kAudioHardwarePropertyProcessObjectList).compactMap { obj in
            var pid: pid_t = -1, size = UInt32(MemoryLayout<pid_t>.size)
            var addr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &pid) == noErr, pid > 0, pid != me else { return nil }
            var running: UInt32 = 0
            size = UInt32(MemoryLayout<UInt32>.size)
            addr.mSelector = kAudioProcessPropertyIsRunningOutput
            guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &running) == noErr, running != 0 else { return nil }
            let bundle = string(obj, kAudioProcessPropertyBundleID) ?? ""
            // Helper processes (Brave Helper, WebKit) report their parent app's name through the running app.
            let app = NSRunningApplication(processIdentifier: pid)
            let owner = bundle.components(separatedBy: ".helper").first ?? bundle
            let name = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == owner })?.localizedName ?? app?.localizedName ?? bundle
            let key = bundle.isEmpty ? "\(pid)" : bundle
            guard seen.insert(key).inserted else { return nil }
            return AudioApp(objectID: obj, pid: pid, bundleID: bundle, name: name)
        }
    }
}

/// One app's tapped audio, played back with gain and EQ to a chosen device.
@available(macOS 14.2, *)
final class ProcessTap: @unchecked Sendable {
    let deviceUID: String
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "aio.audio.tap", qos: .userInteractive)
    private let lock = NSLock()
    private var _gain: Float = 1
    private var _eq: EQPreset = .flat
    private var filters: [[Biquad]] = []          // per channel
    private var sampleRate: Double = 48000

    var gain: Float {
        get { lock.lock(); defer { lock.unlock() }; return _gain }
        set { lock.lock(); _gain = newValue; lock.unlock() }
    }
    var eq: EQPreset {
        get { lock.lock(); defer { lock.unlock() }; return _eq }
        set { lock.lock(); _eq = newValue; filters = []; lock.unlock() }
    }

    init(process: AudioObjectID, deviceUID: String, name: String) throws {
        self.deviceUID = deviceUID
        let desc = CATapDescription(stereoMixdownOfProcesses: [NSNumber(value: process)])
        desc.uuid = UUID()
        desc.muteBehavior = .mutedWhenTapped
        desc.isPrivate = true
        desc.name = "AIO \(name)"
        var tap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(desc, &tap)
        guard err == noErr else { throw Self.error(err, "couldn't tap the app") }
        tapID = tap
        let agg: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AIO \(name)",
            kAudioAggregateDeviceUIDKey: "aio-\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: deviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: deviceUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        var aggID = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(agg as CFDictionary, &aggID)
        guard err == noErr else { AudioHardwareDestroyProcessTap(tap); tapID = AudioObjectID(kAudioObjectUnknown); throw Self.error(err, "couldn't route the audio") }
        aggregateID = aggID
        var rate: Float64 = 48000, size = UInt32(MemoryLayout<Float64>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(aggID, &addr, 0, nil, &size, &rate) == noErr { sampleRate = rate }
    }

    func start() throws {
        var proc: AudioDeviceIOProcID?
        let err = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, queue) { [weak self] _, input, _, output, _ in
            self?.render(input, output)
        }
        guard err == noErr, let proc else { throw Self.error(err, "couldn't start playback") }
        procID = proc
        let s = AudioDeviceStart(aggregateID, proc)
        guard s == noErr else { throw Self.error(s, "couldn't start playback") }
    }

    func stop() {
        if let procID { AudioDeviceStop(aggregateID, procID); AudioDeviceDestroyIOProcID(aggregateID, procID) }
        procID = nil
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown); tapID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }

    /// Copies the tapped audio to the output with gain, EQ and a soft limiter (so 200 % doesn't crackle).
    private func render(_ input: UnsafePointer<AudioBufferList>, _ output: UnsafeMutablePointer<AudioBufferList>) {
        lock.lock()
        let g = _gain, preset = _eq
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outList = UnsafeMutableAudioBufferListPointer(output)
        if filters.count != outList.count { filters = (0..<outList.count).map { _ in Biquad.chain(preset, rate: sampleRate) } }
        for (i, outBuf) in outList.enumerated() {
            guard let outData = outBuf.mData else { continue }
            let n = Int(outBuf.mDataByteSize) / MemoryLayout<Float>.size
            let out = outData.assumingMemoryBound(to: Float.self)
            guard i < inList.count, let inData = inList[i].mData else { memset(outData, 0, Int(outBuf.mDataByteSize)); continue }
            let inp = inData.assumingMemoryBound(to: Float.self)
            let m = min(n, Int(inList[i].mDataByteSize) / MemoryLayout<Float>.size)
            for k in 0..<m {
                var x = inp[k]
                for f in 0..<filters[i].count { x = filters[i][f].process(x) }
                x *= g
                out[k] = x > 1 || x < -1 ? tanh(x) : x
            }
            if m < n { for k in m..<n { out[k] = 0 } }
        }
        lock.unlock()
    }

    private static func error(_ status: OSStatus, _ what: String) -> NSError {
        NSError(domain: "AIO.Audio", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "\(what) (\(status))"])
    }
}

/// A standard RBJ biquad (peaking / shelf), enough for the EQ presets.
struct Biquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    var z1: Float = 0, z2: Float = 0

    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    static func chain(_ p: EQPreset, rate: Double) -> [Biquad] {
        switch p {
        case .flat: return []
        case .voice: return [shelf(low: true, f: 150, db: -6, rate: rate), peak(f: 2500, q: 1.0, db: 5, rate: rate)]
        case .bass: return [shelf(low: true, f: 120, db: 7, rate: rate)]
        case .treble: return [shelf(low: false, f: 6000, db: 6, rate: rate)]
        }
    }

    static func peak(f: Double, q: Double, db: Double, rate: Double) -> Biquad {
        let A = pow(10, db / 40), w = 2 * Double.pi * f / rate, alpha = sin(w) / (2 * q)
        let a0 = 1 + alpha / A
        return Biquad(b0: Float((1 + alpha * A) / a0), b1: Float(-2 * cos(w) / a0), b2: Float((1 - alpha * A) / a0),
                      a1: Float(-2 * cos(w) / a0), a2: Float((1 - alpha / A) / a0))
    }

    static func shelf(low: Bool, f: Double, db: Double, rate: Double) -> Biquad {
        let A = pow(10, db / 40), w = 2 * Double.pi * f / rate, cw = cos(w), alpha = sin(w) / 2 * sqrt(2)
        let s = 2 * sqrt(A) * alpha
        if low {
            let a0 = (A + 1) + (A - 1) * cw + s
            return Biquad(b0: Float(A * ((A + 1) - (A - 1) * cw + s) / a0), b1: Float(2 * A * ((A - 1) - (A + 1) * cw) / a0),
                          b2: Float(A * ((A + 1) - (A - 1) * cw - s) / a0), a1: Float(-2 * ((A - 1) + (A + 1) * cw) / a0),
                          a2: Float(((A + 1) + (A - 1) * cw - s) / a0))
        }
        let a0 = (A + 1) - (A - 1) * cw + s
        return Biquad(b0: Float(A * ((A + 1) + (A - 1) * cw + s) / a0), b1: Float(-2 * A * ((A - 1) + (A + 1) * cw) / a0),
                      b2: Float(A * ((A + 1) + (A - 1) * cw - s) / a0), a1: Float(2 * ((A - 1) - (A + 1) * cw) / a0),
                      a2: Float(((A + 1) - (A - 1) * cw - s) / a0))
    }
}
