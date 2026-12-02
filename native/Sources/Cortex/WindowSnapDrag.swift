import AppKit
import SwiftUI

/// Drag a window to a screen edge to snap it: a side → that half, the top → maximise, a corner → that quarter.
/// A glass outline shows where it will land; let go to snap, drag away to cancel. Off in Settings → Appearance.
@MainActor
final class WindowSnapDrag {
    static let shared = WindowSnapDrag()

    private var monitors: [Any] = []
    private var startMouse = CGPoint.zero
    private var phase = Phase.idle
    private var window: AXUIElement?
    private var pid: pid_t = 0
    private var startFrame = CGRect.zero
    private var zone: String?
    private var preview: NSPanel?
    private let systemWide = AXUIElementCreateSystemWide()

    private enum Phase { case idle, pressed, candidate, dragging, ignored }

    func start() {
        guard monitors.isEmpty else { return }
        AXUIElementSetMessagingTimeout(systemWide, 0.15)
        let handlers: [(NSEvent.EventTypeMask, (WindowSnapDrag) -> Void)] = [
            (.leftMouseDown, { $0.mouseDown() }), (.leftMouseDragged, { $0.dragged() }), (.leftMouseUp, { $0.mouseUp() }),
        ]
        for (mask, handler) in handlers {
            if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
                MainActor.assumeIsolated { if let self { handler(self) } }
            }) { monitors.append(m) }
        }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        reset()
    }

    // MARK: events

    /// macOS 15+ tiles windows dragged to an edge by itself (System Settings → Desktop & Dock → "Drag windows to
    /// screen edges to tile"). Two previews fighting over one drag is worse than either, so AIO's drag snapping
    /// only runs when that is off. Read at most every 20 s.
    static var systemTilingOn: Bool {
        if let c = tilingCache, Date().timeIntervalSince(c.at) < 20 { return c.on }
        let on = ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0))
            && (UserDefaults(suiteName: "com.apple.WindowManager")?.object(forKey: "EnableTilingByEdgeDrag") as? Bool ?? true)
        tilingCache = (Date(), on)
        return on
    }
    private static var tilingCache: (at: Date, on: Bool)?

    private func mouseDown() {
        reset()
        guard Prefs.shared.windowDragSnap, WindowManager.isTrusted, !Self.systemTilingOn else { return }
        startMouse = Self.mouseInAX()
        phase = .pressed
    }

    private func dragged() {
        let p = Self.mouseInAX()
        switch phase {
        case .idle, .ignored: return
        case .pressed:
            guard hypot(p.x - startMouse.x, p.y - startMouse.y) > 6 else { return }
            // Only a drag that started on a window's title bar counts. Asked once per drag, not per event.
            guard let hit = windowUnder(startMouse), startMouse.y - hit.frame.minY < 56 else { phase = .ignored; return }
            window = hit.window; pid = hit.pid; startFrame = hit.frame; phase = .candidate
        case .candidate, .dragging:
            break
        }
        let z = Self.zone(for: p, screens: WindowManager.screensInAXSpace())
        if phase == .candidate, z != nil {
            // Confirm the window really is moving with the mouse (not a drag inside a toolbar).
            guard let window, let now = WindowManager.frame(of: window), now.origin != startFrame.origin else { return }
            phase = .dragging
        }
        guard phase == .dragging, z != zone else { return }
        zone = z
        if let z, let target = target(for: z, at: p) { showPreview(target) } else { hidePreview() }
    }

    private func mouseUp() {
        defer { reset() }
        guard phase == .dragging, let z = zone, let window else { return }
        let p = Self.mouseInAX(), owner = pid
        hidePreview()
        // Let the app finish its own drag first, then place the window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            WindowManager.apply(z, to: window, pid: owner, screenPoint: p)
        }
    }

    private func reset() {
        phase = .idle; window = nil; zone = nil
        hidePreview()
    }

    // MARK: geometry

    /// Which snap zone a mouse position is in (AX coordinates), if any. Pure, so it is unit-tested.
    nonisolated static func zone(for p: CGPoint, screens: [(frame: CGRect, visible: CGRect)], edge: CGFloat = 5, corner: CGFloat = 70) -> String? {
        guard let s = screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(p) }) else { return nil }
        let f = s.frame
        let atLeft = p.x <= f.minX + edge, atRight = p.x >= f.maxX - edge - 1
        let atTop = p.y <= f.minY + edge, atBottom = p.y >= f.maxY - edge - 1
        let nearTop = p.y <= s.visible.minY + corner, nearBottom = p.y >= f.maxY - corner
        let nearLeft = p.x <= f.minX + corner, nearRight = p.x >= f.maxX - corner
        if atLeft { return nearTop ? "topLeft" : nearBottom ? "bottomLeft" : "left" }
        if atRight { return nearTop ? "topRight" : nearBottom ? "bottomRight" : "right" }
        if atTop { return nearLeft ? "topLeft" : nearRight ? "topRight" : "max" }
        if atBottom { return nearLeft ? "bottomLeft" : nearRight ? "bottomRight" : nil }
        return nil
    }

    private func target(for zone: String, at p: CGPoint) -> CGRect? {
        let screens = WindowManager.screensInAXSpace()
        guard let i = screens.firstIndex(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(p) }) else { return nil }
        let area = WindowManager.usableArea(screenIndex: i, screens: screens)
        return WindowManager.rect(for: zone, in: area, current: startFrame).map { WindowManager.gapped($0, action: zone) }
    }

    private func windowUnder(_ p: CGPoint) -> (window: AXUIElement, pid: pid_t, frame: CGRect)? {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(p.x), Float(p.y), &element) == .success, let element else { return nil }
        var owner: pid_t = 0
        AXUIElementGetPid(element, &owner)
        guard owner != ProcessInfo.processInfo.processIdentifier else { return nil }
        var win: AXUIElement = element
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        if (role as? String) != kAXWindowRole as String {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &value) == .success, let value,
                  CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            win = value as! AXUIElement
        }
        guard let frame = WindowManager.frame(of: win) else { return nil }
        return (window: win, pid: owner, frame: frame)
    }

    static func mouseInAX() -> CGPoint {
        let m = NSEvent.mouseLocation
        let h = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: m.x, y: h - m.y)
    }

    // MARK: preview

    private func showPreview(_ axRect: CGRect) {
        let h = NSScreen.screens.first?.frame.height ?? 0
        let rect = NSRect(x: axRect.minX, y: h - axRect.maxY, width: axRect.width, height: axRect.height).insetBy(dx: 4, dy: 4)
        let panel = preview ?? makePreview()
        if !panel.isVisible || panel.alphaValue < 0.05 {
            // Grow out of the pointer so it reads as "the window will go here".
            let m = NSEvent.mouseLocation
            panel.setFrame(NSRect(x: m.x - 40, y: m.y - 30, width: 80, height: 60), display: false)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.16
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().setFrame(rect, display: true)
            panel.animator().alphaValue = 1
        }
    }

    private func hidePreview() {
        guard let preview, preview.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            preview.animator().alphaValue = 0
        }, completionHandler: { [weak preview] in
            MainActor.assumeIsolated { if preview?.alphaValue ?? 0 < 0.05 { preview?.orderOut(nil) } }
        })
    }

    private func makePreview() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.animationBehavior = .none
        let host = NSHostingView(rootView: SnapPreviewView())
        host.sizingOptions = []
        panel.contentView = host
        preview = panel
        return panel
    }
}

private struct SnapPreviewView: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Color.white.opacity(0.10))
            .cortexGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous), darken: 0.1)
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.45), lineWidth: 1.5))
            .environment(\.colorScheme, .dark)
    }
}
