import AppKit
import SwiftUI
import Combine
import IOKit.pwr_mgt

// AIO Top Bar: AIO's own menu bar, drawn exactly over Apple's (same height, so nothing moves and windows still
// stop below it). Its background is the wallpaper's own top strip, so it reads as a clear bar on the desktop.
//
// Left:  ◉ (the real Apple menu) · the front app's icon (its app menu) · its menus — an icon where one exists,
//        the word otherwise. Every menu is read live from the app through Accessibility and opens as a real
//        macOS menu; picking an item presses the app's own item, so nothing is lost.
// Right: modules you choose and order in Settings → Top Bar. System ones (Wi-Fi, Battery, Bluetooth, Control
//        Center, Clock…) open Apple's real menus; AIO ones open Liquid Glass panels.

// MARK: - Modules

enum TopBarModule: String, CaseIterable, Identifiable {
    case music, search, sound, mic, display, cc, wifi, bluetooth, battery, health, focus, vpn, stats, net, meeting, timer, weather, clipboard, notes, awake, extras, clock
    var id: String { rawValue }

    var title: String {
        switch self {
        case .music: "Now playing"
        case .search: "Search (⌘K)"
        case .sound: "Sound"
        case .mic: "Microphone mute"
        case .health: "Battery health"
        case .vpn: "VPN & network"
        case .notes: "Scratchpad"
        case .display: "Display"
        case .cc: "Control Center"
        case .wifi: "Wi-Fi"
        case .bluetooth: "Bluetooth"
        case .battery: "Battery"
        case .focus: "Focus"
        case .stats: "CPU & memory"
        case .net: "Network speed"
        case .meeting: "Next meeting"
        case .timer: "Focus timer"
        case .weather: "Weather"
        case .clipboard: "Clipboard"
        case .awake: "Keep awake"
        case .extras: "Other apps' icons"
        case .clock: "Clock"
        }
    }

    var symbol: String {
        switch self {
        case .music: "music.note"
        case .search: "magnifyingglass"
        case .sound: "speaker.wave.2"
        case .mic: "mic"
        case .health: "heart.text.square"
        case .vpn: "lock.shield"
        case .notes: "note.text"
        case .display: "sun.max"
        case .cc: "switch.2"
        case .wifi: "wifi"
        case .bluetooth: "dot.radiowaves.left.and.right"
        case .battery: "battery.75percent"
        case .focus: "moon"
        case .stats: "cpu"
        case .net: "arrow.up.arrow.down"
        case .meeting: "calendar"
        case .timer: "timer"
        case .weather: "cloud.sun"
        case .clipboard: "doc.on.clipboard"
        case .awake: "cup.and.saucer"
        case .extras: "ellipsis"
        case .clock: "clock"
        }
    }

    /// The identifier of Apple's own menu extra this module opens (Control Center process), if any.
    var systemExtra: String? {
        switch self {
        case .wifi: "wifi"
        case .bluetooth: "bluetooth"
        case .battery: "battery"
        case .cc: "controlcenter"
        case .focus: "focus"
        default: nil
        }
    }

    static let standard: [TopBarModule] = [.music, .search, .sound, .cc, .wifi, .battery, .extras, .clock]
}

// MARK: - Model

@MainActor
final class TopBarModel: ObservableObject {
    @Published var appName = ""
    @Published var bundleID = ""
    @Published var appIcon: NSImage?
    /// The front app's menu titles after its app menu (File, Edit, …).
    @Published var titles: [String] = []
    @Published var netDown: Double = 0
    @Published var netUp: Double = 0
    @Published var awakeUntil: Date?
    @Published var awakeOn = false
    fileprivate(set) var pid: pid_t = 0
    /// AXMenuBarItems of the front app: [0] Apple menu, [1] app menu, then one per title.
    fileprivate var items: [AXUIElement] = []
    private var assertion: IOPMAssertionID = 0
    private var lastBytes: (down: UInt64, up: UInt64, at: Date)?

    func sampleNetwork() {
        var down: UInt64 = 0, up: UInt64 = 0
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let i = p {
            let name = String(cString: i.pointee.ifa_name)
            if let data = i.pointee.ifa_data, i.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), !name.hasPrefix("lo") {
                let d = data.assumingMemoryBound(to: if_data.self).pointee
                down += UInt64(d.ifi_ibytes); up += UInt64(d.ifi_obytes)
            }
            p = i.pointee.ifa_next
        }
        let now = Date()
        if let last = lastBytes, now.timeIntervalSince(last.at) > 0.2 {
            let dt = now.timeIntervalSince(last.at)
            netDown = Double(down &- last.down) / dt
            netUp = Double(up &- last.up) / dt
        }
        lastBytes = (down, up, now)
    }

    /// Keep the Mac awake (display on) for `minutes`, or indefinitely with nil. Again turns it off.
    func keepAwake(_ minutes: Int?) {
        if assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
        awakeOn = false; awakeUntil = nil
        guard let minutes else { return }
        guard IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                          "AIO keep awake" as CFString, &assertion) == kIOReturnSuccess else { return }
        awakeOn = true
        if minutes > 0 {
            let until = Date().addingTimeInterval(Double(minutes) * 60)
            awakeUntil = until
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(minutes) * 60) { [weak self] in
                guard let self, self.awakeUntil == until else { return }
                self.keepAwake(nil)
            }
        }
    }
}

// MARK: - Accessibility menus

enum AXMenus {
    static func children(_ el: AXUIElement) -> [AXUIElement] {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &v) == .success else { return [] }
        return (v as? [AXUIElement]) ?? []
    }
    static func string(_ el: AXUIElement, _ attr: String) -> String? { WindowService.stringAttr(el, attr) }
    static func int(_ el: AXUIElement, _ attr: String) -> Int? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return (v as? NSNumber)?.intValue
    }

    /// The front app's menu bar items, read off the main thread (AX waits for the app to answer).
    static func menuBarItems(pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &bar) == .success, let bar,
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        return children(bar as! AXUIElement)
    }

    /// Other apps' menu bar icons (VPN, Dropbox…): every running app's extras menu bar, minus Apple's and ours.
    static func thirdPartyExtras() -> [(name: String, pid: pid_t, element: AXUIElement)] {
        var out: [(String, pid_t, AXUIElement)] = []
        let skip: Set<String> = ["com.apple.controlcenter", "com.apple.systemuiserver", "com.apple.Spotlight", "com.apple.TextInputMenuAgent", Bundle.main.bundleIdentifier ?? ""]
        for app in NSWorkspace.shared.runningApplications where !skip.contains(app.bundleIdentifier ?? "") {
            let el = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(el, 0.15)
            var bar: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, "AXExtrasMenuBar" as CFString, &bar) == .success, let bar,
                  CFGetTypeID(bar) == AXUIElementGetTypeID() else { continue }
            for item in children(bar as! AXUIElement) {
                let name = string(item, kAXDescriptionAttribute as String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? string(item, kAXTitleAttribute as String).flatMap { $0.isEmpty ? nil : $0 } ?? app.localizedName ?? "App"
                out.append((name, app.processIdentifier, item))
            }
        }
        return out
    }

    /// Presses one of Apple's own menu bar extras (Wi-Fi, Battery, Clock…) so its real menu opens.
    @discardableResult
    static func pressSystemExtra(_ key: String) -> Bool {
        for bundle in ["com.apple.controlcenter", "com.apple.systemuiserver"] {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { continue }
            let el = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(el, 0.3)
            var bar: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, "AXExtrasMenuBar" as CFString, &bar) == .success, let bar,
                  CFGetTypeID(bar) == AXUIElementGetTypeID() else { continue }
            for item in children(bar as! AXUIElement) {
                let ident = (string(item, kAXIdentifierAttribute as String) ?? "").lowercased()
                let desc = (string(item, kAXDescriptionAttribute as String) ?? "").lowercased()
                let k = key.lowercased()
                if ident.contains(k) || desc.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "\u{2011}", with: "").contains(k)
                    || (k == "controlcenter" && desc.contains("control centre")) {
                    return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
                }
            }
        }
        return false
    }
}

/// Builds a real NSMenu from an app's AX menu, lazily (submenus are read when they open), and presses the
/// app's own item when one is picked.
final class AXMenuBuilder: NSObject, NSMenuDelegate {
    private var sources: [ObjectIdentifier: AXUIElement] = [:]

    func menu(for barItem: AXUIElement, title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        if let axMenu = AXMenus.children(barItem).first { fill(menu, from: axMenu) }
        return menu
    }

    private func fill(_ menu: NSMenu, from axMenu: AXUIElement) {
        menu.removeAllItems()
        for el in AXMenus.children(axMenu) {
            let title = AXMenus.string(el, kAXTitleAttribute as String) ?? ""
            if title.isEmpty { if !(menu.items.last?.isSeparatorItem ?? true) { menu.addItem(.separator()) }; continue }
            let item = NSMenuItem(title: title, action: #selector(pick(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = el
            item.isEnabled = WindowService.boolAttr(el, kAXEnabledAttribute as String) ?? true
            if let mark = AXMenus.string(el, "AXMenuItemMarkChar"), !mark.isEmpty { item.state = .on }
            if let ch = AXMenus.string(el, "AXMenuItemCmdChar"), !ch.isEmpty, ch.count == 1 {
                let mods = AXMenus.int(el, "AXMenuItemCmdModifiers") ?? 0
                var mask: NSEvent.ModifierFlags = []
                if mods & 8 == 0 { mask.insert(.command) }
                if mods & 1 != 0 { mask.insert(.shift) }
                if mods & 2 != 0 { mask.insert(.option) }
                if mods & 4 != 0 { mask.insert(.control) }
                item.keyEquivalent = ch.lowercased()
                item.keyEquivalentModifierMask = mask
            }
            if let sub = AXMenus.children(el).first, (AXMenus.string(sub, kAXRoleAttribute as String) ?? "") == (kAXMenuRole as String) {
                let submenu = NSMenu(title: title)
                submenu.autoenablesItems = false
                submenu.delegate = self
                sources[ObjectIdentifier(submenu)] = sub
                submenu.addItem(NSMenuItem(title: "…", action: nil, keyEquivalent: ""))
                item.submenu = submenu
                item.action = nil
            }
            menu.addItem(item)
        }
        if menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let src = sources[ObjectIdentifier(menu)] else { return }
        fill(menu, from: src)
    }

    @objc private func pick(_ sender: NSMenuItem) {
        guard let el = sender.representedObject else { return }
        let element = el as! AXUIElement
        // After our menu has closed, so the app is ready for it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { AXUIElementPerformAction(element, kAXPressAction as CFString) }
    }
}

// MARK: - Controller

@MainActor
final class TopBarController {
    static let shared = TopBarController()
    let model = TopBarModel()
    private(set) weak var bridge: MediaRemoteBridge?
    private(set) weak var power: PowerMonitor?
    private var windows: [TopBarWindow] = []
    private var cancellables = Set<AnyCancellable>()
    private let builder = AXMenuBuilder()
    private var timer: Timer?
    private let axQueue = DispatchQueue(label: "aio.topbar", qos: .userInitiated)

    func start(bridge: MediaRemoteBridge, power: PowerMonitor) {
        self.bridge = bridge
        self.power = power
        Prefs.shared.$topBar.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.rebuild() } }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuild() }.store(in: &cancellables)
        let ws = NSWorkspace.shared.notificationCenter
        ws.publisher(for: NSWorkspace.didActivateApplicationNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshMenus(); DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self?.refreshMenus() } }
            .store(in: &cancellables)
        ws.publisher(for: NSWorkspace.activeSpaceDidChangeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.windows.forEach { $0.refreshBackdrop() } }.store(in: &cancellables)
    }

    var isOn: Bool { Prefs.shared.topBar && !windows.isEmpty }

    private func rebuild() {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        timer?.invalidate(); timer = nil
        guard Prefs.shared.topBar, WindowManager.isTrusted else {
            if Prefs.shared.topBar { Log.warn("top bar: needs Accessibility") }
            return
        }
        for screen in NSScreen.screens { windows.append(TopBarWindow(screen: screen, controller: self)) }
        refreshMenus()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated {
                let c = TopBarController.shared
                if Prefs.shared.topBarModules.contains(TopBarModule.net.rawValue) { c.model.sampleNetwork() }
                c.windows.forEach { $0.refreshBackdropIfStale() }
            }
        }
        Log.info("top bar: on, \(windows.count) screen(s)")
    }

    func refreshMenus() {
        guard !windows.isEmpty, let app = NSWorkspace.shared.frontmostApplication else { return }
        let pid = app.processIdentifier
        let me = ProcessInfo.processInfo.processIdentifier
        guard pid != me else { return }        // AIO's own panels don't take over the bar
        model.appName = app.localizedName ?? ""
        model.bundleID = app.bundleIdentifier ?? ""
        model.appIcon = app.icon
        axQueue.async { [weak self] in
            let items = AXMenus.menuBarItems(pid: pid)
            let titles = items.dropFirst(2).map { AXMenus.string($0, kAXTitleAttribute as String) ?? "" }
            DispatchQueue.main.async {
                guard let self, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                self.model.pid = pid
                self.model.items = items
                if self.model.titles != titles { self.model.titles = Array(titles) }
            }
        }
    }

    // MARK: actions from the bar

    /// Menu index: 0 = Apple menu, 1 = app menu, 2… = titles.
    func openMenu(index: Int, anchor: NSRect) {
        guard model.items.indices.contains(index) else { refreshMenus(); return }
        let el = model.items[index]
        let title = index == 0 ? "Apple" : index == 1 ? model.appName : (model.titles[safe: index - 2] ?? "")
        let menu = builder.menu(for: el, title: title)
        guard !menu.items.isEmpty else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: anchor.minX, y: anchor.minY - 2), in: nil)
    }

    /// Titles that don't fit beside the notch go into one » menu.
    func openOverflow(from start: Int, anchor: NSRect) {
        let menu = NSMenu()
        for i in start..<model.titles.count where model.items.indices.contains(i + 2) {
            let item = NSMenuItem(title: model.titles[i], action: nil, keyEquivalent: "")
            item.submenu = builder.menu(for: model.items[i + 2], title: model.titles[i])
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: anchor.minX, y: anchor.minY - 2), in: nil)
    }

    func tap(_ module: TopBarModule, anchor: NSRect) {
        if let key = module.systemExtra, AXMenus.pressSystemExtra(key) { return }
        switch module {
        case .search: (NSApp.delegate as? AppDelegate)?.openPaletteFromBar()
        case .clipboard: (NSApp.delegate as? AppDelegate)?.openPaletteFromBar(query: "clip ")
        case .mic: AudioMixer.shared.toggleMic()
        case .wifi: openURL("x-apple.systempreferences:com.apple.wifi-settings-extension")
        case .bluetooth: openURL("x-apple.systempreferences:com.apple.BluetoothSettings")
        case .battery: openURL("x-apple.systempreferences:com.apple.Battery-Settings.extension")
        case .focus: openURL("x-apple.systempreferences:com.apple.Focus-Settings.extension")
        case .cc: openURL("x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")
        default: TopBarPanel.shared.toggle(module, anchor: anchor)
        }
    }

    /// Presses a pinned app's own menu bar icon so its menu opens.
    func pressExtra(of pid: pid_t) {
        let el = AXUIElementCreateApplication(pid)
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, "AXExtrasMenuBar" as CFString, &bar) == .success, let bar, CFGetTypeID(bar) == AXUIElementGetTypeID(),
              let item = AXMenus.children(bar as! AXUIElement).first else { return }
        AXUIElementPerformAction(item, kAXPressAction as CFString)
    }

    private func openURL(_ s: String) { if let u = URL(string: s) { NSWorkspace.shared.open(u) } }
}

extension Collection {
    subscript(safe i: Index) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: - Window

final class TopBarWindow: NSPanel {
    private let screenRef: NSScreen
    private let backdrop = TopBarBackdrop()
    private var backdropAt = Date.distantPast
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    @MainActor
    init(screen: NSScreen, controller: TopBarController) {
        screenRef = screen
        let h = MenuBarStyler.menuBarHeight(screen)
        let frame = NSRect(x: screen.frame.minX, y: screen.frame.maxY - h, width: screen.frame.width, height: h)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)   // over Apple's bar, under the Island
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        // Not .fullScreenAuxiliary: in full screen Apple's bar slides down as usual and this stays away.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let notch = screen.safeAreaInsets.top > 0
            ? max(0, screen.frame.width - (screen.auxiliaryTopLeftArea?.width ?? 0) - (screen.auxiliaryTopRightArea?.width ?? 0))
            : 300
        let host = NSHostingView(rootView: TopBarView(model: controller.model, backdrop: backdrop, height: h, notchWidth: notch,
                                                      toScreen: { [weak self] r in self?.screenRect(r) ?? .zero }))
        host.sizingOptions = []
        contentView = host
        setFrame(frame, display: true)
        orderFrontRegardless()
        refreshBackdrop()
    }

    /// SwiftUI global (top-left, window) → screen coordinates (bottom-left).
    private func screenRect(_ r: CGRect) -> NSRect {
        NSRect(x: frame.minX + r.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height)
    }

    func refreshBackdropIfStale() { if Date().timeIntervalSince(backdropAt) > 60 { refreshBackdrop() } }

    /// The wallpaper's top strip (as macOS draws it: fill), and whether it's light (black text) or dark.
    func refreshBackdrop() {
        backdropAt = Date()
        let screen = screenRef
        let size = frame.size
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return }
        let backdrop = self.backdrop
        DispatchQueue.global(qos: .utility).async {
            guard let image = NSImage(contentsOf: url), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
            let scale = max(screen.frame.width / iw, screen.frame.height / ih)       // aspect fill
            let visibleH = screen.frame.height / scale, offsetY = (ih - visibleH) / 2
            let visibleW = screen.frame.width / scale, offsetX = (iw - visibleW) / 2
            let crop = CGRect(x: offsetX, y: offsetY, width: visibleW, height: size.height / scale).integral
            guard let strip = cg.cropping(to: crop) else { return }
            let light = Self.isLight(strip)
            let ns = NSImage(cgImage: strip, size: size)
            DispatchQueue.main.async { backdrop.image = ns; backdrop.light = light }
        }
    }

    private static func isLight(_ img: CGImage) -> Bool {
        let w = 32, h = 4
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0.0
        for i in stride(from: 0, to: px.count, by: 4) { sum += 0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2]) }
        return sum / Double(w * h) / 255 > 0.6
    }
}

final class TopBarBackdrop: ObservableObject {
    @Published var image: NSImage?
    @Published var light = false
}

// MARK: - The bar

struct TopBarView: View {
    @ObservedObject var model: TopBarModel
    @ObservedObject var backdrop: TopBarBackdrop
    @ObservedObject private var prefs = Prefs.shared
    let height: CGFloat
    let notchWidth: CGFloat
    let toScreen: (CGRect) -> NSRect

    private var fg: Color { backdrop.light ? Color.black.opacity(0.85) : Color.white.opacity(0.95) }
    private static let menuIcons: [String: String] = [
        "File": "doc", "Edit": "pencil", "View": "eye", "Go": "arrow.right", "Window": "macwindow", "Help": "questionmark.circle",
        "History": "clock.arrow.circlepath", "Bookmarks": "bookmark", "Format": "textformat", "Insert": "plus.square",
        "Tools": "wrench.and.screwdriver", "Tab": "square.on.square", "Tabs": "square.on.square", "Shell": "terminal",
        "Controls": "playpause", "Song": "music.note", "Account": "person.crop.circle", "Selection": "selection.pin.in.out",
        "Run": "play", "Debug": "ant", "Terminal": "terminal", "Image": "photo", "Mailbox": "tray", "Message": "envelope",
        "Conversation": "bubble.left", "Video": "video", "Layer": "square.3.layers.3d", "Object": "cube", "Table": "tablecells",
        "Arrange": "square.grid.2x2", "Profiles": "person.2", "Develop": "hammer", "Navigate": "location", "Find": "magnifyingglass",
    ]

    var body: some View {
        GeometryReader { geo in
            let side = (geo.size.width - notchWidth) / 2 - 12
            HStack(spacing: 0) {
                left(maxWidth: side)
                    .frame(width: side, alignment: .leading)
                Spacer(minLength: notchWidth)
                right
                    .frame(width: side, alignment: .trailing)
            }
            .padding(.horizontal, 8)
            .frame(width: geo.size.width, height: height)
        }
        .foregroundStyle(fg)
        .shadow(color: backdrop.light ? .white.opacity(0.35) : .black.opacity(0.35), radius: 1.5, y: 0.5)
        .background {
            if let img = backdrop.image { Image(nsImage: img).resizable().interpolation(.high) }
            else { Color.black }
        }
        .environment(\.colorScheme, backdrop.light ? .light : .dark)
    }

    // Left: ◉, app icon, menus (icon or word), » for whatever doesn't fit beside the notch.
    private func left(maxWidth: CGFloat) -> some View {
        let font = NSFont.systemFont(ofSize: 13, weight: .regular)
        var used: CGFloat = 26 + 30
        var fit = 0
        for t in model.titles {
            let w = Self.menuIcons[t] != nil ? 28 : (t as NSString).size(withAttributes: [.font: font]).width + 16
            if used + w > maxWidth - 30 { break }
            used += w; fit += 1
        }
        return HStack(spacing: 0) {
            BarButton(label: "Apple menu", toScreen: toScreen, action: { TopBarController.shared.openMenu(index: 0, anchor: $0) }) {
                Image(systemName: "circle.circle").font(.system(size: 13, weight: .medium))
            }
            BarButton(label: model.appName, toScreen: toScreen, action: { TopBarController.shared.openMenu(index: 1, anchor: $0) }) {
                if let icon = model.appIcon { Image(nsImage: icon).resizable().interpolation(.high).frame(width: 16, height: 16) }
                else { Text(model.appName).font(.system(size: 13, weight: .semibold)) }
            }
            ForEach(Array(model.titles.prefix(fit).enumerated()), id: \.offset) { i, t in
                BarButton(label: t, toScreen: toScreen, action: { TopBarController.shared.openMenu(index: i + 2, anchor: $0) }) {
                    if let s = Self.menuIcons[t] { Image(systemName: s).font(.system(size: 12.5, weight: .regular)) }
                    else { Text(t).font(.system(size: 13)) }
                }
            }
            if fit < model.titles.count {
                BarButton(label: "More menus", toScreen: toScreen, action: { TopBarController.shared.openOverflow(from: fit, anchor: $0) }) {
                    Image(systemName: "chevron.right.2").font(.system(size: 11, weight: .semibold))
                }
            }
        }
    }

    private var right: some View {
        let modules = prefs.topBarProfiles[model.bundleID] ?? prefs.topBarModules
        return HStack(spacing: 0) {
            if AudioMixer.shared.micMuted && !modules.contains(TopBarModule.mic.rawValue) {
                Image(systemName: "mic.slash.fill").font(.system(size: 11.5)).padding(.horizontal, 6).help("Microphone muted")
            }
            ForEach(prefs.topBarPinned, id: \.self) { bundle in
                if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first {
                    BarButton(label: app.localizedName ?? bundle, toScreen: toScreen, action: { _ in TopBarController.shared.pressExtra(of: app.processIdentifier) }) {
                        Image(nsImage: app.icon ?? NSImage()).resizable().frame(width: 15, height: 15).saturation(0).opacity(0.9)
                    }
                }
            }
            ForEach(modules.compactMap(TopBarModule.init(rawValue:))) { m in
                BarButton(label: m.title, toScreen: toScreen, action: { TopBarController.shared.tap(m, anchor: $0) }) { ModuleLabel(module: m, model: model) }
            }
        }
    }
}

/// One clickable item: a soft rounded highlight on hover, its own spoken label and tooltip.
struct BarButton<Label: View>: View {
    let label: String
    let toScreen: (CGRect) -> NSRect
    let action: (NSRect) -> Void
    @ViewBuilder var content: () -> Label
    @State private var hovering = false
    @State private var frame: CGRect = .zero

    var body: some View {
        content()
            .padding(.horizontal, 7)
            .frame(minWidth: 26)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(hovering ? 0.12 : 0)))
            .contentShape(Rectangle())
            .background(GeometryReader { g in Color.clear.onAppear { frame = g.frame(in: .global) }.onChange(of: g.frame(in: .global)) { _, f in frame = f } })
            .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hovering = h } }
            .onTapGesture { action(toScreen(frame)) }
            .help(label)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action(toScreen(frame)) }
    }
}

struct ModuleLabel: View {
    let module: TopBarModule
    @ObservedObject var model: TopBarModel
    @ObservedObject private var timer = FocusTimer.shared

    var body: some View {
        switch module {
        case .clock:
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(ctx.date.formatted(Prefs.shared.topBarSeconds ? .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute().second()
                                                                    : .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                    .font(.system(size: 13)).monospacedDigit()
            }
        case .battery:
            BatteryGlyph()
        case .net:
            VStack(alignment: .trailing, spacing: -1) {
                Text("↑ " + Self.rate(model.netUp)); Text("↓ " + Self.rate(model.netDown))
            }
            .font(.system(size: 8.5, weight: .medium)).monospacedDigit()
        case .timer where timer.isActive:
            TimelineView(.periodic(from: .now, by: 1)) { ctx in Text(clock(timer.remaining(at: ctx.date))).font(.system(size: 12)).monospacedDigit() }
        case .awake:
            Image(systemName: model.awakeOn ? "cup.and.saucer.fill" : "cup.and.saucer").font(.system(size: 12.5))
        case .mic:
            MicGlyph()
        default:
            Image(systemName: module.symbol).font(.system(size: 12.5))
        }
    }

    static func rate(_ bps: Double) -> String {
        bps > 1_000_000 ? String(format: "%.1f MB/s", bps / 1_000_000) : bps > 1000 ? String(format: "%.0f KB/s", bps / 1000) : "0 KB/s"
    }
}

struct MicGlyph: View {
    @ObservedObject private var mixer = AudioMixer.shared
    var body: some View { Image(systemName: mixer.micMuted ? "mic.slash.fill" : "mic").font(.system(size: 12.5)) }
}

struct BatteryGlyph: View {
    @ObservedObject private var power = TopBarController.shared.power ?? PowerMonitor()
    var body: some View {
        let p = power.percent ?? 100
        let name = power.charging ? "battery.100percent.bolt" : p > 87 ? "battery.100percent" : p > 62 ? "battery.75percent" : p > 37 ? "battery.50percent" : p > 12 ? "battery.25percent" : "battery.0percent"
        Image(systemName: name).font(.system(size: 13)).help("\(p)%\(power.charging ? ", charging" : "")")
    }
}

// MARK: - Liquid Glass panels for AIO's modules

@MainActor
final class TopBarPanel {
    static let shared = TopBarPanel()
    private var panel: NSPanel?
    private var current: TopBarModule?
    private var monitor: Any?

    func toggle(_ module: TopBarModule, anchor: NSRect) {
        if panel?.isVisible == true, current == module { hide(); return }
        current = module
        let p = panel ?? build()
        let content = TopBarPanelContent(module: module, model: TopBarController.shared.model, onClose: { [weak self] in self?.hide() })
        let host = NSHostingView(rootView: AnyView(content))
        host.sizingOptions = []
        p.contentView = host
        let size = host.fittingSize
        var x = anchor.midX - size.width / 2
        if let s = NSScreen.screens.first(where: { $0.frame.contains(anchor.origin) }) { x = min(max(x, s.frame.minX + 8), s.frame.maxX - size.width - 8) }
        p.setFrame(NSRect(x: x, y: anchor.minY - size.height - 6, width: size.width, height: size.height), display: true)
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.14; p.animator().alphaValue = 1 }
        if monitor == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in MainActor.assumeIsolated { self?.hide() } }
        }
    }

    func hide() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in ctx.duration = 0.1; panel.animator().alphaValue = 0 }, completionHandler: { panel.orderOut(nil) })
        current = nil
    }

    private func build() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.animationBehavior = .none
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel = p
        return p
    }
}

struct TopBarPanelContent: View {
    let module: TopBarModule
    @ObservedObject var model: TopBarModel
    let onClose: () -> Void
    @State private var extras: [(name: String, pid: pid_t, element: AXUIElement)] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(module.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 4)
            content
        }
        .padding(10)
        .frame(width: module == .sound || module == .clock ? 320 : 280, alignment: .leading)
        .cortexGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous), darken: 0.12)
        .glassRim(cornerRadius: 18)
        .padding(1)
    }

    @ViewBuilder private var content: some View {
        switch module {
        case .sound: SoundPanel()
        case .display: DisplayPanel()
        case .vpn: VPNPanel()
        case .health: BatteryHealthPanel()
        case .notes: NotePanel()
        case .clock: CalendarPeek(onClose: onClose)
        case .music:
            if let b = TopBarController.shared.bridge { TopBarNowPlaying(bridge: b) } else { Text("Nothing playing").font(.system(size: 12)) }
        case .stats:
            TopBarStats()
        case .net:
            row("↓ " + ModuleLabel.rate(model.netDown) + "    ↑ " + ModuleLabel.rate(model.netUp), "arrow.up.arrow.down") {}
            row("Copy local IP", "doc.on.doc") { copy(Self.localIP() ?? "") }
        case .meeting:
            if let m = CalendarService.shared.next {
                row(m.title, "calendar") {}
                Text(m.start.formatted(date: .omitted, time: .shortened) + " · " + m.start.formatted(.relative(presentation: .named))).font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 8)
            } else { row("Nothing coming up", "calendar") {} }
        case .timer:
            row(FocusTimer.shared.isActive ? "Stop timer" : "Focus for 25 min", "timer") { if FocusTimer.shared.isActive { FocusTimer.shared.reset() } else { FocusTimer.shared.start(minutes: 25) }; onClose() }
            row("Break for 5 min", "cup.and.saucer") { FocusTimer.shared.start(minutes: 5, label: "Break"); onClose() }
        case .weather:
            if let w = WeatherService.shared.weather {
                row("\(Int(w.temperature.rounded()))° \(w.summary)", w.symbol) {}
                Text("\(w.place) · H \(Int(w.high.rounded()))° L \(Int(w.low.rounded()))°").font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 8)
            } else { row("Weather loading…", "cloud") {} }
        case .awake:
            ForEach([(30, "30 minutes"), (60, "1 hour"), (180, "3 hours"), (0, "Until turned off")], id: \.0) { m, label in
                row(label, "cup.and.saucer") { model.keepAwake(m); onClose() }
            }
            if model.awakeOn { row("Turn off", "moon.zzz") { model.keepAwake(nil); onClose() } }
        case .extras:
            if extras.isEmpty { Text("No other menu bar icons").font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 8) }
            ForEach(Array(extras.enumerated()), id: \.offset) { _, e in
                Button { onClose(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { AXUIElementPerformAction(e.element, kAXPressAction as CFString) } } label: {
                    HStack(spacing: 9) {
                        if let icon = NSRunningApplication(processIdentifier: e.pid)?.icon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
                        Text(e.name).font(.system(size: 12.5)).lineLimit(1)
                        Spacer()
                        let bundle = NSRunningApplication(processIdentifier: e.pid)?.bundleIdentifier ?? ""
                        let pinned = Prefs.shared.topBarPinned.contains(bundle)
                        Image(systemName: pinned ? "pin.fill" : "pin").font(.system(size: 10.5)).foregroundStyle(.secondary)
                            .onTapGesture {
                                if pinned { Prefs.shared.topBarPinned.removeAll { $0 == bundle } } else if !bundle.isEmpty { Prefs.shared.topBarPinned.append(bundle) }
                                onClose()
                            }
                            .help(pinned ? "Unpin from the bar" : "Pin to the bar")
                    }
                    .padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
                }
                .buttonStyle(GlassRowStyle())
            }
        default:
            EmptyView()
        }
        Color.clear.frame(height: 0).onAppear { if module == .extras { extras = AXMenus.thirdPartyExtras() } }
    }

    private func slider(_ symbol: String, _ value: Binding<Double>, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 12)).frame(width: 18)
            Slider(value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = $0; set($0) }), in: 0...1)
                .controlSize(.small)
        }
        .padding(.horizontal, 8).frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
    }

    private func row(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 12)).frame(width: 18).foregroundStyle(.secondary)
                Text(title).font(.system(size: 12.5)).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
        }
        .buttonStyle(GlassRowStyle())
    }

    private func open(_ s: String) { if let u = URL(string: s) { NSWorkspace.shared.open(u) }; onClose() }
    private func copy(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string); Toast.show("doc.on.doc", "Copied \(s)"); onClose() }

    static func localIP() -> String? {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return nil }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let i = p {
            if let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), String(cString: i.pointee.ifa_name).hasPrefix("en") {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(a, socklen_t(a.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 { return String(cString: host) }
            }
            p = i.pointee.ifa_next
        }
        return nil
    }
}

struct GlassRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        GlassRow(configuration: configuration)
    }
    private struct GlassRow: View {
        let configuration: Configuration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(configuration.isPressed ? 0.16 : hovering ? 0.09 : 0)))
                .onHover { hovering = $0 }
        }
    }
}

struct TopBarNowPlaying: View {
    @ObservedObject var bridge: MediaRemoteBridge
    var body: some View {
        HStack(spacing: 10) {
            if let art = bridge.info?.artwork { Image(nsImage: art).resizable().aspectRatio(contentMode: .fill).frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous)) }
            VStack(alignment: .leading, spacing: 1) {
                Text(bridge.info?.title ?? "Nothing playing").font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                Text(bridge.info?.artist ?? "").font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button { bridge.send(.previous) } label: { Image(systemName: "backward.fill") }.buttonStyle(.plain)
            Button { bridge.send(.toggle) } label: { Image(systemName: bridge.info?.playing == true ? "pause.fill" : "play.fill") }.buttonStyle(.plain)
            Button { bridge.send(.next) } label: { Image(systemName: "forward.fill") }.buttonStyle(.plain)
        }
        .font(.system(size: 13))
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

struct TopBarStats: View {
    @ObservedObject private var stats = SystemStats.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            bar("CPU", stats.cpu)
            bar("Memory", stats.memoryTotal > 0 ? stats.memoryUsed / stats.memoryTotal : 0)
            bar("Disk used", stats.diskTotal > 0 ? 1 - stats.diskFree / stats.diskTotal : 0)
        }
        .padding(.horizontal, 6)
        .onAppear { stats.watch() }
        .onDisappear { stats.unwatch() }
    }
    private func bar(_ label: String, _ v: Double) -> some View {
        HStack {
            Text(label).font(.system(size: 12)).frame(width: 70, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(Color.primary.opacity(0.75)).frame(width: max(4, g.size.width * min(1, max(0, v))))
                }
            }
            .frame(height: 6)
            Text("\(Int(v * 100))%").font(.system(size: 11.5)).monospacedDigit().frame(width: 36, alignment: .trailing)
        }
    }
}
