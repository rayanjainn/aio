import AppKit
import SwiftUI
import IOKit
import CoreAudio

// The Top Bar's richer panels and the services behind them: per-app sound mixer, external display brightness
// (DDC), VPN, battery health, a scratchpad note and the calendar peek.

// MARK: - Sound mixer panel

struct SoundPanel: View {
    @ObservedObject private var mixer = AudioMixer.shared
    @State private var master = HUDService.shared.volume() ?? 0.5

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelSlider(symbol: "speaker.wave.2", value: $master) { HUDService.shared.setVolume($0) }
            if AudioMixer.supported {
                if mixer.apps.isEmpty {
                    Text("Apps playing sound show up here, each with its own volume.").font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 6)
                }
                ForEach(mixer.apps) { app in AppVolumeRow(app: app) }
                if let e = mixer.lastError { Text(e).font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 6).fixedSize(horizontal: false, vertical: true) }
            } else {
                Text("Per-app volume needs macOS 14.2 or later.").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Divider().opacity(0.4)
            Text("Output").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 6)
            let current = AudioMixer.defaultOutputUID()
            ForEach(mixer.outputs) { d in
                PanelRow(title: d.name, symbol: d.name.lowercased().contains("airpods") ? "airpodspro" : d.name.lowercased().contains("display") ? "display" : "hifispeaker",
                         trailing: d.uid == current ? "checkmark" : nil) { DefaultOutput.setDefault(d.id); mixer.refresh() }
            }
            Divider().opacity(0.4)
            PanelToggle(title: "Mute microphone everywhere", symbol: mixer.micMuted ? "mic.slash" : "mic", isOn: Binding(get: { mixer.micMuted }, set: { _ in mixer.toggleMic() }))
            PanelToggle(title: "Lower music while the mic is on", symbol: "music.note", isOn: $mixer.autoDuck)
            PanelRow(title: "Sound Settings…", symbol: "gear") { if let u = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") { NSWorkspace.shared.open(u) } }
        }
        .onAppear { mixer.start() }
    }
}

struct AppVolumeRow: View {
    let app: AudioApp
    @ObservedObject private var mixer = AudioMixer.shared

    var body: some View {
        let s = mixer.setting(for: app)
        HStack(spacing: 8) {
            Group {
                if let icon = NSRunningApplication(processIdentifier: app.pid)?.icon ?? NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == app.name })?.icon {
                    Image(nsImage: icon).resizable()
                } else { Image(systemName: "app") }
            }
            .frame(width: 16, height: 16)
            .onTapGesture { mixer.update(app) { $0.muted.toggle() } }
            .help(s.muted ? "Unmute \(app.name)" : "Mute \(app.name)")
            .opacity(s.muted ? 0.4 : 1)
            Slider(value: Binding(get: { s.volume }, set: { v in mixer.update(app) { $0.volume = abs(v - 1) < 0.04 ? 1 : v } }), in: 0...2)
                .controlSize(.mini)
                .accessibilityLabel("\(app.name) volume")
            Text("\(Int((s.muted ? 0 : s.volume) * 100))%").font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
            Menu {
                Section("Play on") {
                    Button((s.deviceUID == nil ? "✓ " : "") + "System output") { mixer.update(app) { $0.deviceUID = nil } }
                    ForEach(mixer.outputs) { d in Button((s.deviceUID == d.uid ? "✓ " : "") + d.name) { mixer.update(app) { $0.deviceUID = d.uid } } }
                }
                Section("Sound") {
                    ForEach(EQPreset.allCases) { p in Button((s.eq == p.rawValue ? "✓ " : "") + p.title) { mixer.update(app) { $0.eq = p.rawValue } } }
                }
                Button("Reset \(app.name)") { mixer.update(app) { $0 = AppAudioSettings() } }
            } label: { Image(systemName: "ellipsis.circle").font(.system(size: 11)) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Output device and EQ for \(app.name)")
        }
        .padding(.horizontal, 6).frame(height: 26)
        .help(app.name)
    }
}

enum DefaultOutput {
    static func setDefault(_ id: AudioObjectID) {
        var dev = id
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &dev)
    }
}

// MARK: - Shared panel controls

struct PanelSlider: View {
    let symbol: String
    @Binding var value: Double
    let set: (Double) -> Void
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 12)).frame(width: 18)
            Slider(value: Binding(get: { value }, set: { value = $0; set($0) }), in: 0...1).controlSize(.small)
        }
        .padding(.horizontal, 8).frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

struct PanelRow: View {
    let title: String
    let symbol: String
    var trailing: String? = nil
    var detail: String? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 12)).frame(width: 18).foregroundStyle(.secondary)
                Text(title).font(.system(size: 12.5)).lineLimit(1)
                Spacer()
                if let detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).monospacedDigit() }
                if let trailing { Image(systemName: trailing).font(.system(size: 11, weight: .semibold)) }
            }
            .padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
        }
        .buttonStyle(GlassRowStyle())
    }
}

struct PanelToggle: View {
    let title: String
    let symbol: String
    @Binding var isOn: Bool
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 12)).frame(width: 18).foregroundStyle(.secondary)
            Toggle(title, isOn: $isOn).toggleStyle(.switch).controlSize(.mini).font(.system(size: 12.5))
        }
        .padding(.horizontal, 8).frame(height: 28)
    }
}

// MARK: - External displays (DDC/CI over the Apple Silicon display service)

/// Brightness for external monitors. Apple Silicon only (it talks to the display over DDC through a private
/// IOKit service, the way MonitorControl does); built-in screens use the normal brightness slider.
enum ExternalDisplays {
    private typealias CreateFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias WriteFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    private static let lib = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
    private static let create: CreateFn? = dlsym(lib, "IOAVServiceCreateWithService").map { unsafeBitCast($0, to: CreateFn.self) }
    private static let write: WriteFn? = dlsym(lib, "IOAVServiceWriteI2C").map { unsafeBitCast($0, to: WriteFn.self) }

    struct Display: Identifiable { let id: Int; let name: String; let service: CFTypeRef }

    static func list() -> [Display] {
        guard let create else { return [] }
        var out: [Display] = []
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iter) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iter) }
        var n = 0
        while case let s = IOIteratorNext(iter), s != 0 {
            defer { IOObjectRelease(s) }
            let loc = IORegistryEntryCreateCFProperty(s, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            guard loc == "External", let svc = create(kCFAllocatorDefault, s)?.takeRetainedValue() else { continue }
            n += 1
            let name = NSScreen.screens.filter { $0 != NSScreen.screens.first }.dropFirst(n - 1).first?.localizedName ?? "Display \(n)"
            out.append(Display(id: n, name: name, service: svc))
        }
        return out
    }

    /// VCP 0x10 (brightness), 0…100.
    static func setBrightness(_ d: Display, _ value: Int) {
        guard let write else { return }
        let v = UInt16(max(0, min(100, value)))
        var data: [UInt8] = [0x84, 0x03, 0x10, UInt8(v >> 8), UInt8(v & 0xFF), 0]
        data[5] = 0x6E ^ 0x51 ^ data[0] ^ data[1] ^ data[2] ^ data[3] ^ data[4]
        let packet = data
        DispatchQueue.global(qos: .userInitiated).async {
            var buf = packet
            for _ in 0..<2 { _ = buf.withUnsafeMutableBytes { write(d.service, 0x37, 0x51, $0.baseAddress!, 6) }; usleep(10_000) }
        }
        UserDefaults.standard.set(Int(v), forKey: "aio.ddc.\(d.id)")
    }

    static func lastBrightness(_ d: Display) -> Int { UserDefaults.standard.object(forKey: "aio.ddc.\(d.id)") as? Int ?? 70 }
}

struct DisplayPanel: View {
    @State private var builtIn = HUDService.shared.brightness() ?? 0.5
    @State private var externals: [ExternalDisplays.Display] = []
    @State private var values: [Int: Double] = [:]
    @State private var nightShift = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if HUDService.shared.brightness() != nil {
                Text("Built-in").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 6)
                PanelSlider(symbol: "sun.max", value: $builtIn) { HUDService.shared.setBrightness($0) }
            }
            ForEach(externals) { d in
                Text(d.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 6)
                PanelSlider(symbol: "display", value: Binding(get: { values[d.id] ?? Double(ExternalDisplays.lastBrightness(d)) / 100 }, set: { values[d.id] = $0 })) {
                    ExternalDisplays.setBrightness(d, Int($0 * 100))
                }
            }
            PanelRow(title: DesktopIcons.hidden ? "Show desktop icons" : "Hide desktop icons", symbol: "menubar.dock.rectangle") { DesktopIcons.toggle() }
            PanelRow(title: "Displays Settings…", symbol: "gear") { if let u = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") { NSWorkspace.shared.open(u) } }
        }
        .onAppear { externals = ExternalDisplays.list() }
    }
}

enum DesktopIcons {
    static var hidden: Bool { UserDefaults(suiteName: "com.apple.finder")?.object(forKey: "CreateDesktop") as? Bool == false }
    static func toggle() {
        let show = hidden
        DispatchQueue.global().async {
            _ = SystemCommands.shell("/usr/bin/defaults", ["write", "com.apple.finder", "CreateDesktop", "-bool", show ? "true" : "false"])
            _ = SystemCommands.shell("/usr/bin/killall", ["Finder"])
        }
    }
}

// MARK: - VPN

struct VPNService: Identifiable, Equatable { let name: String; let connected: Bool; var id: String { name } }

enum VPN {
    /// macOS VPN configurations (System Settings → VPN), via scutil.
    static func list() -> [VPNService] {
        let out = SystemCommands.shell("/usr/sbin/scutil", ["--nc", "list"])
        return out.split(separator: "\n").compactMap { line in
            guard let q1 = line.firstIndex(of: "\""), let q2 = line[line.index(after: q1)...].firstIndex(of: "\"") else { return nil }
            let name = String(line[line.index(after: q1)..<q2])
            return VPNService(name: name, connected: line.contains("(Connected)"))
        }
    }
    static func toggle(_ s: VPNService) {
        DispatchQueue.global().async { _ = SystemCommands.shell("/usr/sbin/scutil", ["--nc", s.connected ? "stop" : "start", s.name]) }
    }
}

struct VPNPanel: View {
    @State private var services: [VPNService] = []
    @State private var publicIP = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if services.isEmpty { Text("No VPN set up in System Settings → VPN.").font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 6) }
            ForEach(services) { s in
                PanelToggle(title: s.name, symbol: s.connected ? "lock.shield.fill" : "lock.shield", isOn: Binding(get: { s.connected }, set: { _ in
                    VPN.toggle(s)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { Task { services = await Task.detached { VPN.list() }.value } }
                }))
            }
            Divider().opacity(0.4)
            PanelRow(title: "Local IP", symbol: "network", detail: TopBarPanelContent.localIP() ?? "—") { copy(TopBarPanelContent.localIP() ?? "") }
            PanelRow(title: "Public IP", symbol: "globe", detail: publicIP.isEmpty ? "…" : publicIP) { copy(publicIP) }
        }
        .task {
            services = await Task.detached { VPN.list() }.value
            if let (d, _) = try? await URLSession.shared.data(from: URL(string: "https://api.ipify.org")!) { publicIP = String(data: d, encoding: .utf8) ?? "" }
        }
    }
    private func copy(_ s: String) { guard !s.isEmpty else { return }; NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string); Toast.show("doc.on.doc", "Copied \(s)") }
}

// MARK: - Battery health

struct BatteryHealth {
    var cycles: Int?
    var health: Double?          // 0…1 of design capacity
    var temperature: Double?     // °C
    var charging = false
    var minutesLeft: Int?

    static func read() -> BatteryHealth {
        var h = BatteryHealth()
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard svc != 0 else { return h }
        defer { IOObjectRelease(svc) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS, let d = props?.takeRetainedValue() as? [String: Any] else { return h }
        h.cycles = d["CycleCount"] as? Int
        let maxCap = (d["AppleRawMaxCapacity"] as? Int) ?? (d["NominalChargeCapacity"] as? Int)
        if let m = maxCap, let design = d["DesignCapacity"] as? Int, design > 0 { h.health = min(1, Double(m) / Double(design)) }
        if let t = d["Temperature"] as? Int { h.temperature = Double(t) / 100 }
        h.charging = d["IsCharging"] as? Bool ?? false
        if let t = d["TimeRemaining"] as? Int, t > 0, t < 6000 { h.minutesLeft = t }
        return h
    }
}

struct BatteryHealthPanel: View {
    @State private var h = BatteryHealth()
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PanelRow(title: "Health", symbol: "heart", detail: h.health.map { "\(Int($0 * 100))%" } ?? "—") {}
            PanelRow(title: "Cycle count", symbol: "arrow.triangle.2.circlepath", detail: h.cycles.map(String.init) ?? "—") {}
            PanelRow(title: "Temperature", symbol: "thermometer.medium", detail: h.temperature.map { String(format: "%.1f °C", $0) } ?? "—") {}
            PanelRow(title: h.charging ? "Until full" : "Time left", symbol: "clock", detail: h.minutesLeft.map { "\($0 / 60)h \($0 % 60)m" } ?? "—") {}
            if (h.health ?? 1) < 0.8 { Text("Below 80% of its original capacity: Apple considers that worn.").font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 6) }
            PanelRow(title: "Battery Settings…", symbol: "gear") { if let u = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") { NSWorkspace.shared.open(u) } }
        }
        .onAppear { h = BatteryHealth.read() }
    }
}

// MARK: - Scratchpad note

struct NotePanel: View {
    private static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cortex/native/scratchpad.txt")
    @State private var text = (try? String(contentsOf: NotePanel.url, encoding: .utf8)) ?? ""
    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: 12.5))
            .scrollContentBackground(.hidden)
            .frame(height: 180)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
            .overlay(alignment: .topLeading) {
                if text.isEmpty { Text("Jot something down…").font(.system(size: 12.5)).foregroundStyle(.tertiary).padding(11).allowsHitTesting(false) }
            }
            .onChange(of: text) { _, v in
                try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? v.write(to: Self.url, atomically: true, encoding: .utf8)
            }
    }
}

// MARK: - Calendar peek (the clock)

struct CalendarPeek: View {
    @ObservedObject private var cal = CalendarService.shared
    let onClose: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Date().formatted(.dateTime.weekday(.wide).day().month(.wide))).font(.system(size: 13, weight: .semibold)).padding(.horizontal, 6)
            MonthGrid().padding(.horizontal, 4)
            Divider().opacity(0.4)
            let today = cal.events.filter { Calendar.current.isDateInToday($0.start) }
            if today.isEmpty { Text("Nothing else today").font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 6) }
            ForEach(today.prefix(6)) { e in
                HStack(spacing: 8) {
                    Text(e.allDay ? "All day" : e.start.formatted(date: .omitted, time: .shortened)).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
                    Text(e.title).font(.system(size: 12.5)).lineLimit(1)
                    Spacer()
                    if let j = e.joinURL { Button("Join") { NSWorkspace.shared.open(j); onClose() }.controlSize(.mini) }
                }
                .padding(.horizontal, 6).frame(height: 24)
            }
            PanelRow(title: "Notification Center", symbol: "bell") { onClose(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { AXMenus.pressSystemExtra("clock") } }
        }
    }
}

struct MonthGrid: View {
    var body: some View {
        let cal = Calendar.current, now = Date()
        let start = cal.date(from: cal.dateComponents([.year, .month], from: now))!
        let days = cal.range(of: .day, in: .month, for: now)!.count
        let lead = (cal.component(.weekday, from: start) - cal.firstWeekday + 7) % 7
        let today = cal.component(.day, from: now)
        let symbols = cal.veryShortWeekdaySymbols
        let ordered = Array(symbols[(cal.firstWeekday - 1)...] + symbols[..<(cal.firstWeekday - 1)])
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 3) {
            ForEach(Array(ordered.enumerated()), id: \.offset) { _, s in Text(s).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary) }
            ForEach(0..<(lead + days), id: \.self) { i in
                if i < lead { Color.clear.frame(height: 22) } else {
                    let d = i - lead + 1
                    Text("\(d)").font(.system(size: 11.5, weight: d == today ? .bold : .regular)).monospacedDigit()
                        .frame(width: 24, height: 22)
                        .background(Circle().fill(Color.primary.opacity(d == today ? 0.18 : 0)))
                }
            }
        }
    }
}
