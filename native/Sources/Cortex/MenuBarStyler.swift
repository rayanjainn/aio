import AppKit
import SwiftUI
import Combine

/// Restyles the menu bar without replacing it: a click-through window just below the menu bar's own level, so
/// macOS still draws every menu, icon and extra on top and they all work as before. (The menu bar is translucent,
/// so whatever sits right under it shows through.) Settings → Appearance → Menu bar.
@MainActor
final class MenuBarStyler {
    static let shared = MenuBarStyler()
    private var windows: [NSWindow] = []
    private var cancellables = Set<AnyCancellable>()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        Prefs.shared.$menuBarStyle.removeDuplicates().map { _ in () }
            .merge(with: Prefs.shared.$topBar.removeDuplicates().map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.rebuild() } }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuild() }
            .store(in: &cancellables)
        DistributedNotificationCenter.default().publisher(for: Notification.Name("AppleInterfaceMenuBarHidingChangedNotification"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuild() }
            .store(in: &cancellables)
    }

    /// The menu bar height on a screen: the notch area on notched Macs, else the gap above the visible frame.
    static func menuBarHeight(_ screen: NSScreen) -> CGFloat {
        let fromVisible = screen.frame.maxY - screen.visibleFrame.maxY
        let h = max(screen.safeAreaInsets.top, fromVisible > 0 && fromVisible < 60 ? fromVisible : NSStatusBar.system.thickness)
        return h > 0 ? h : 24
    }

    private static var menuBarAutoHides: Bool {
        UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["_HIHideMenuBar"] as? Bool ?? false
    }

    private func rebuild() {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        let style = Prefs.shared.menuBarStyle
        guard style != "off", !Self.menuBarAutoHides, !Prefs.shared.topBar else { return }
        for screen in NSScreen.screens {
            let h = Self.menuBarHeight(screen)
            let frame = NSRect(x: screen.frame.minX, y: screen.frame.maxY - h, width: screen.frame.width, height: h)
            let w = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) - 1)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.isReleasedWhenClosed = false
            // Not .fullScreenAuxiliary: a full-screen app hides the menu bar, and this must go with it.
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            w.animationBehavior = .none
            let host = NSHostingView(rootView: MenuBarBackdrop(style: style))
            host.sizingOptions = []
            w.contentView = host
            w.setFrame(frame, display: false)
            w.orderFrontRegardless()
            windows.append(w)
        }
        Log.info("menu bar style: \(style) on \(windows.count) screen(s)")
    }
}

private struct MenuBarBackdrop: View {
    let style: String

    var body: some View {
        switch style {
        case "black":
            Color.black
        case "smoke":
            LinearGradient(colors: [.black.opacity(0.62), .black.opacity(0.42)], startPoint: .top, endPoint: .bottom)
                .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.5) }
        case "fade":
            LinearGradient(colors: [.black.opacity(0.75), .black.opacity(0.0)], startPoint: .top, endPoint: .bottom)
        default:
            Color.clear
        }
    }
}
