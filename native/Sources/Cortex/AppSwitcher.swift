import AppKit
import SwiftUI

/// ⌘Tab, AIO's way: one tile per app (most recent first) with the selected app's windows as live previews
/// underneath. Hold ⌘ and press ⇥ (⇧⇥ back), ` or ↓ to step into that app's windows, ←→ to move, Q to quit
/// and H to hide the selected app, Esc to cancel. Let go of ⌘ to switch.
///
/// macOS's own switcher is taken over with an event tap (Accessibility permission), on its own thread so a
/// busy main thread can never make typing lag. Off in Settings → Shortcuts.
@MainActor
final class AppSwitcherModel: ObservableObject {
    @Published var apps: [RunningApp] = []
    @Published var selected = 0
    @Published var windows: [WindowInfo] = []
    @Published var windowIndex: Int?            // nil = the app itself is chosen; a number = that window
    @Published var loadingWindows = false
}

@MainActor
final class AppSwitcher {
    static let shared = AppSwitcher()
    let model = AppSwitcherModel()
    private var panel: NSPanel?
    private var windowTask: Task<Void, Never>?
    private var thumbCache: [pid_t: (at: Date, windows: [WindowInfo])] = [:]
    var isVisible: Bool { panel?.isVisible ?? false }

    // MARK: driven by the tap

    func handle(_ e: SwitcherKey) {
        switch e {
        case .tab(let back):
            if !isVisible { show(); if back { move(-2) } } else { move(back ? -1 : 1) }
        case .grave(let back):
            if !isVisible { show() }
            stepWindows(back ? -1 : 1)
        case .left: model.windowIndex != nil ? stepWindows(-1) : move(-1)
        case .right: model.windowIndex != nil ? stepWindows(1) : move(1)
        case .down: if model.windowIndex == nil { stepWindows(1) }
        case .up: model.windowIndex = nil
        case .quit: act { _ = $0.terminate() }
        case .hide: act { app in if app.isHidden { _ = app.unhide() } else { _ = app.hide() } }
        case .cancel: hide()
        case .commit: commit()
        }
    }

    private func show() {
        let apps = AppRecency.shared.recent()
        guard !apps.isEmpty else { return }
        model.apps = apps
        model.selected = apps.count > 1 ? 1 : 0
        model.windowIndex = nil
        let panel = self.panel ?? build()
        layout(panel)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.1; panel.animator().alphaValue = 1 }
        loadWindows()
    }

    func hide() {
        windowTask?.cancel()
        SwitcherTap.shared.active = false
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in ctx.duration = 0.08; panel.animator().alphaValue = 0 },
                                             completionHandler: { panel.orderOut(nil) })
    }

    private func move(_ d: Int) {
        guard !model.apps.isEmpty else { return }
        let n = model.apps.count
        withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
            model.selected = ((model.selected + d) % n + n) % n
            model.windowIndex = nil
        }
        loadWindows()
    }

    private func stepWindows(_ d: Int) {
        guard !model.windows.isEmpty else { return }
        let n = model.windows.count
        withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
            model.windowIndex = model.windowIndex.map { (($0 + d) % n + n) % n } ?? (d > 0 ? 0 : n - 1)
        }
    }

    private func act(_ f: (NSRunningApplication) -> Void) {
        guard model.apps.indices.contains(model.selected), let app = NSRunningApplication(processIdentifier: model.apps[model.selected].pid) else { return }
        f(app)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.isVisible else { return }
            self.model.apps = AppRecency.shared.recent()
            self.model.selected = min(self.model.selected, max(self.model.apps.count - 1, 0))
            self.layout(self.panel!)
        }
    }

    private func commit() {
        defer { hide() }
        guard model.apps.indices.contains(model.selected) else { return }
        let app = model.apps[model.selected]
        if let i = model.windowIndex, model.windows.indices.contains(i) {
            WindowService.raise(model.windows[i])
            return
        }
        guard let running = NSRunningApplication(processIdentifier: app.pid) else { return }
        if running.isHidden { running.unhide() }
        running.activate()
        // An app with no open windows (Finder, Mail after ⌘W) gets reopened the way the Dock does it.
        if (thumbCache[app.pid]?.windows.isEmpty ?? false), let url = running.bundleURL {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func loadWindows() {
        guard model.apps.indices.contains(model.selected) else { return }
        let pid = model.apps[model.selected].pid
        if let c = thumbCache[pid], Date().timeIntervalSince(c.at) < 4 { model.windows = c.windows; model.loadingWindows = false; layout(panel!); return }
        model.windows = thumbCache[pid]?.windows ?? []
        model.loadingWindows = true
        windowTask?.cancel()
        windowTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000)        // don't capture for apps you tab straight past
            if Task.isCancelled { return }
            let list = await WindowService.windows(forPID: pid, thumbnails: true, onScreenOnly: false)
            if Task.isCancelled { return }
            await MainActor.run {
                guard let self, self.model.apps.indices.contains(self.model.selected), self.model.apps[self.model.selected].pid == pid else { return }
                self.thumbCache[pid] = (Date(), list)
                withAnimation(.easeOut(duration: 0.15)) { self.model.windows = list; self.model.loadingWindows = false }
                if let p = self.panel { self.layout(p) }
            }
        }
    }

    // MARK: window

    private func layout(_ panel: NSPanel) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let f = screen.visibleFrame
        let tile = AppSwitcherView.tile, gap = AppSwitcherView.gap
        let maxPerRow = max(4, Int((f.width * 0.9 - 40) / (tile + gap)))
        let n = min(model.apps.count, maxPerRow)
        let rowW = CGFloat(n) * tile + CGFloat(max(0, n - 1)) * gap
        let hasWindows = !model.windows.isEmpty || model.loadingWindows
        let width = max(rowW, hasWindows ? min(CGFloat(max(model.windows.count, 1)) * (AppSwitcherView.thumbW + 12), f.width * 0.9 - 40) : 0) + 40
        let height: CGFloat = tile + 34 + 28 + (hasWindows ? AppSwitcherView.thumbH + 46 : 0)
        let frame = NSRect(x: f.midX - width / 2, y: f.midY - height / 2 + f.height * 0.06, width: width, height: height)
        if panel.isVisible && panel.alphaValue > 0.5 {
            NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.16; ctx.allowsImplicitAnimation = true; panel.animator().setFrame(frame, display: true) }
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    private func build() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.animationBehavior = .none
        let host = NSHostingView(rootView: AppSwitcherView(model: model, onPick: { [weak self] i in
            self?.model.selected = i; self?.model.windowIndex = nil; self?.commit()
        }, onPickWindow: { [weak self] i in
            self?.model.windowIndex = i; self?.commit()
        }))
        host.sizingOptions = []
        p.contentView = host
        panel = p
        return p
    }
}

struct AppSwitcherView: View {
    @ObservedObject var model: AppSwitcherModel
    let onPick: (Int) -> Void
    let onPickWindow: (Int) -> Void
    static let tile: CGFloat = 96
    static let gap: CGFloat = 10
    static let thumbW: CGFloat = 200
    static let thumbH: CGFloat = 126

    var body: some View {
        VStack(spacing: 14) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Self.gap) {
                        ForEach(Array(model.apps.enumerated()), id: \.element.id) { i, app in
                            appTile(app, selected: i == model.selected && model.windowIndex == nil, current: i == model.selected)
                                .id(app.id)
                                .onTapGesture { onPick(i) }
                        }
                    }
                }
                .onChange(of: model.selected) { _, i in
                    if model.apps.indices.contains(i) { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(model.apps[i].id, anchor: .center) } }
                }
            }
            .frame(height: Self.tile + 22)
            if !model.windows.isEmpty || model.loadingWindows {
                windowStrip
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .cortexGlass(in: RoundedRectangle(cornerRadius: 30, style: .continuous), darken: 0.38)
        .glassRim(cornerRadius: 30)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func appTile(_ app: RunningApp, selected: Bool, current: Bool) -> some View {
        VStack(spacing: 6) {
            Image(nsImage: IconCache.icon(forPath: app.path)).resizable().interpolation(.high)
                .frame(width: 64, height: 64)
                .opacity(app.isHidden ? 0.5 : 1)
                .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                .scaleEffect(current ? 1.06 : 1)
            Text(app.name).font(.system(size: 11.5, weight: current ? .semibold : .regular))
                .foregroundStyle(.white.opacity(current ? 0.98 : 0.6)).lineLimit(1)
                .frame(width: Self.tile - 8)
        }
        .frame(width: Self.tile, height: Self.tile + 18)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(selected ? 0.16 : current ? 0.07 : 0)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(selected ? 0.28 : 0), lineWidth: 0.8))
        .contentShape(Rectangle())
    }

    private var windowStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                if model.windows.isEmpty {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Windows…").font(.system(size: 12)).foregroundStyle(.secondary) }
                        .frame(height: Self.thumbH)
                }
                ForEach(Array(model.windows.enumerated()), id: \.element.key) { i, w in
                    VStack(alignment: .leading, spacing: 5) {
                        ZStack {
                            Color.white.opacity(0.05)
                            if let img = w.thumbnail { Image(nsImage: img).resizable().aspectRatio(contentMode: .fit) }
                            else { Image(systemName: w.minimized ? "arrow.down.right.and.arrow.up.left" : "macwindow").font(.system(size: 26)).foregroundStyle(.white.opacity(0.35)) }
                        }
                        .frame(width: Self.thumbW, height: Self.thumbH)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(model.windowIndex == i ? 0.95 : 0.1), lineWidth: model.windowIndex == i ? 2 : 0.8))
                        Text((w.minimized ? "Minimised · " : "") + (w.title.isEmpty ? w.appName : w.title))
                            .font(.system(size: 11, weight: model.windowIndex == i ? .semibold : .regular))
                            .foregroundStyle(.white.opacity(model.windowIndex == i ? 0.95 : 0.6)).lineLimit(1).frame(width: Self.thumbW, alignment: .leading)
                    }
                    .onTapGesture { onPickWindow(i) }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .frame(height: Self.thumbH + 24)
    }
}

// MARK: - The event tap

enum SwitcherKey: Sendable { case tab(back: Bool), grave(back: Bool), left, right, up, down, quit, hide, cancel, commit }

/// Watches the keyboard for ⌘⇥ on a background thread and swallows it (and the keys used while the switcher
/// is open) before macOS's own switcher sees it.
final class SwitcherTap: @unchecked Sendable {
    static let shared = SwitcherTap()
    private var tap: CFMachPort?
    private var thread: Thread?
    private let lock = NSLock()
    private var _active = false
    /// True while AIO's switcher is open (keys go to it; letting go of ⌘ commits).
    var active: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _active }
        set { lock.lock(); _active = newValue; lock.unlock() }
    }
    var isRunning: Bool { tap != nil }

    func start() {
        guard tap == nil, AXIsProcessTrusted() else { return }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
                                        callback: { _, type, event, ref in
            guard let ref else { return Unmanaged.passUnretained(event) }
            return Unmanaged<SwitcherTap>.fromOpaque(ref).takeUnretainedValue().handle(type, event)
        }, userInfo: me) else { Log.warn("⌘Tab: event tap refused (Accessibility?)"); return }
        tap = t
        let th = Thread { [weak self] in
            guard let self, let tap = self.tap else { return }
            let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
        }
        th.name = "aio.cmdtab"
        th.qualityOfService = .userInteractive
        th.start()
        thread = th
        Log.info("⌘Tab: AIO switcher on")
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        tap = nil; thread = nil; active = false
    }

    private func send(_ k: SwitcherKey) { DispatchQueue.main.async { MainActor.assumeIsolated { AppSwitcher.shared.handle(k) } } }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        let flags = event.flags
        let cmd = flags.contains(.maskCommand)
        let others = flags.contains(.maskControl) || flags.contains(.maskAlternate)
        if type == .flagsChanged {
            if active && !cmd { active = false; send(.commit) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let shift = flags.contains(.maskShift)
        if cmd && !others && code == 48 {                       // ⌘⇥ / ⌘⇧⇥
            active = true
            send(.tab(back: shift))
            return nil
        }
        guard active else { return Unmanaged.passUnretained(event) }
        switch code {
        case 50: send(.grave(back: shift))                      // `
        case 123: send(.left)
        case 124: send(.right)
        case 125: send(.down)
        case 126: send(.up)
        case 12: send(.quit)                                    // Q
        case 4: send(.hide)                                     // H
        case 53: active = false; send(.cancel)                  // Esc
        case 36, 76: active = false; send(.commit)              // Return
        default: break
        }
        return nil                                              // nothing leaks to the app underneath while it's open
    }
}
