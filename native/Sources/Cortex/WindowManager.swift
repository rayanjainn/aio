import AppKit
import ApplicationServices
import QuartzCore

/// Moves and resizes the frontmost app's focused window through the Accessibility API.
enum WindowManager {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt that sends the user to Privacy & Security → Accessibility.
    static func requestAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    private static var restoreFrames: [String: CGRect] = [:]
    /// The last half a window was sent to, so pressing the same shortcut again cycles ½ → ⅔ → ⅓.
    private static var lastSnap: [String: (action: String, step: Int, frame: CGRect)] = [:]
    /// AX calls block until the target app answers, so they run off the main thread.
    private static let axQueue = DispatchQueue(label: "aio.windows", qos: .userInteractive)
    private static var animationToken = 0
    /// Where AIO last put each window; if it's still there, Restore keeps the frame from before AIO touched it.
    private static var placed: [String: CGRect] = [:]

    /// Space the Cortex Dock occupies, so snapping and maximising leave it clear.
    static var reserved: (screen: CGRect, edge: String, thickness: CGFloat)?

    static func perform(_ action: String) {
        guard isTrusted else { requestAccess(); Log.warn("window: Accessibility permission missing"); return }
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        guard let window = targetWindow(pid: app.processIdentifier) else { Log.info("window: no movable window in \(app.localizedName ?? "?")"); return }
        apply(action, to: window, pid: app.processIdentifier)
    }

    /// The window a shortcut should move: the focused window if it is a real document window, otherwise the main
    /// window, otherwise the largest standard one. (On macOS 27 some apps report a tiny helper window as focused,
    /// e.g. TextEdit's 53×48 one, which snapping used to move instead of the document.)
    static func targetWindow(pid: pid_t) -> AXUIElement? {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)
        func element(_ attr: String) -> AXUIElement? {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, attr as CFString, &v) == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
            return (v as! AXUIElement)
        }
        func movable(_ w: AXUIElement) -> Bool {
            var sub: CFTypeRef?
            AXUIElementCopyAttributeValue(w, kAXSubroleAttribute as CFString, &sub)
            let subrole = sub as? String ?? ""
            guard subrole.isEmpty || subrole == kAXStandardWindowSubrole as String || subrole == "AXDialog" else { return false }
            guard let f = frame(of: w) else { return false }
            return f.width >= 120 && f.height >= 80
        }
        if let w = element(kAXFocusedWindowAttribute as String), movable(w) { return w }
        if let w = element(kAXMainWindowAttribute as String), movable(w) { return w }
        var list: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &list) == .success, let windows = list as? [AXUIElement] else { return nil }
        return windows.filter(movable).max { (frame(of: $0)?.width ?? 0) * (frame(of: $0)?.height ?? 0) < (frame(of: $1)?.width ?? 0) * (frame(of: $1)?.height ?? 0) }
    }

    /// Moves/resizes one specific window (the front one, or one picked from a Dock preview).
    /// `screenPoint` picks the screen (the pointer, for drag snapping); otherwise the screen the window is on.
    static func apply(_ action: String, to window: AXUIElement, pid: pid_t, screenPoint: CGPoint? = nil) {
        guard isTrusted, let frame = frame(of: window) else { return }
        let key = "\(pid)-\(windowID(window))"
        let screens = screensInAXSpace()
        let probe = screenPoint ?? CGPoint(x: frame.midX, y: frame.midY)
        guard let index = screens.firstIndex(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(probe) }) ?? (screens.isEmpty ? nil : 0) else { return }
        let visible = usableArea(screenIndex: index, screens: screens)

        var target: CGRect?
        var step = 0
        switch action {
        case "restore": target = restoreFrames[key]
        case "fullscreen": toggleFullscreen(window); return
        case "nextDisplay":
            let nextIndex = (index + 1) % screens.count
            let next = usableArea(screenIndex: nextIndex, screens: screens)
            target = CGRect(x: next.minX + (frame.minX - visible.minX) * next.width / visible.width,
                            y: next.minY + (frame.minY - visible.minY) * next.height / visible.height,
                            width: min(frame.width, next.width), height: min(frame.height, next.height))
        default:
            // Same half again → next size in the cycle (only if the window is still where we put it).
            if cycles.contains(action), let last = lastSnap[key], last.action == action, close(last.frame, frame) { step = last.step + 1 }
            target = rect(for: action, in: visible, current: frame, fraction: cycleFraction(step))
        }
        guard var target else { return }
        if action != "restore" && action != "nextDisplay" && action != "center" { target = gapped(target, action: action) }
        // Restore goes back to where the window was before AIO first moved it, not one step back in a cycle.
        let wasPlacedByUs = placed[key].map { close($0, frame) } ?? false
        if action != "restore", !wasPlacedByUs || restoreFrames[key] == nil { restoreFrames[key] = frame }
        lastSnap[key] = cycles.contains(action) ? (action, step, target) : nil
        placed[key] = action == "restore" ? nil : target
        move(window, from: frame, to: target)
    }

    /// The visible frame of a screen, minus the AIO Dock if it sits on that screen.
    static func usableArea(screenIndex index: Int, screens: [(frame: CGRect, visible: CGRect)]) -> CGRect {
        var visible = screens[index].visible
        if let r = reserved, NSScreen.screens.indices.contains(index), NSScreen.screens[index].frame == r.screen {
            switch r.edge {
            case "left": visible = CGRect(x: visible.minX + r.thickness, y: visible.minY, width: visible.width - r.thickness, height: visible.height)
            case "right": visible = CGRect(x: visible.minX, y: visible.minY, width: visible.width - r.thickness, height: visible.height)
            default: visible = CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: visible.height - r.thickness)
            }
        }
        return visible
    }

    private static let cycles: Set<String> = ["left", "right", "top", "bottom"]
    static func cycleFraction(_ step: Int) -> CGFloat { [0.5, 2.0 / 3.0, 1.0 / 3.0][step % 3] }
    private static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 6 && abs(a.minY - b.minY) < 6 && abs(a.width - b.width) < 6 && abs(a.height - b.height) < 6
    }

    /// Settings → Gap between windows: an even gutter between snapped windows and the screen edges.
    static func gapped(_ r: CGRect, action: String) -> CGRect {
        let g = CGFloat(Prefs.shared.windowGap)
        guard g > 0 else { return r }
        return r.insetBy(dx: g / 2, dy: g / 2)
    }

    /// Stable for the life of the window (AXUIElements for the same window hash and compare equal).
    private static func windowID(_ window: AXUIElement) -> UInt { UInt(bitPattern: Int(CFHash(window))) }

    /// Moves a window to `target`. Animated (≈170 ms, ease-out) when the app answers quickly; apps that are slow
    /// to resize (Electron, big documents) jump straight there so it never feels laggy.
    static func move(_ window: AXUIElement, from: CGRect, to target: CGRect) {
        animationToken += 1
        let token = animationToken
        let animate = Prefs.shared.windowAnimate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        axQueue.async {
            guard animate, from.width > 0, hypot(from.midX - target.midX, from.midY - target.midY) + abs(from.width - target.width) > 24 else {
                set(frame: target, on: window); return
            }
            let duration = 0.17, start = CACurrentMediaTime()
            var t = 0.0
            while t < 1 {
                let frameStart = CACurrentMediaTime()
                t = min(1, (frameStart - start) / duration)
                let e = 1 - pow(1 - t, 3)   // ease-out cubic
                let r = CGRect(x: from.minX + (target.minX - from.minX) * e, y: from.minY + (target.minY - from.minY) * e,
                               width: from.width + (target.width - from.width) * e, height: from.height + (target.height - from.height) * e)
                setQuick(frame: r, on: window)
                let cost = CACurrentMediaTime() - frameStart
                if cost > 0.03 { break }            // the app is slow: stop animating, jump to the end
                var current = 0
                DispatchQueue.main.sync { current = animationToken }
                if current != token { return }       // a newer move took over
                if cost < 1.0 / 90 { Thread.sleep(forTimeInterval: 1.0 / 90 - cost) }
            }
            set(frame: target, on: window)
        }
    }

    /// One position + size write, for animation frames (the full size → position → size dance runs once at the end).
    private static func setQuick(frame: CGRect, on window: AXUIElement) {
        var origin = frame.origin, size = frame.size
        if let p = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p) }
        if let s = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s) }
    }

    /// Pure geometry (unit-testable): where `action` puts a window inside `area` (top-left origin).
    /// `fraction` is the share of the screen a half takes (½, then ⅔, ⅓ when the shortcut is pressed again).
    static func rect(for action: String, in a: CGRect, current: CGRect, fraction f: CGFloat = 0.5) -> CGRect? {
        let w = a.width, h = a.height
        switch action {
        case "left": return CGRect(x: a.minX, y: a.minY, width: w * f, height: h)
        case "right": return CGRect(x: a.maxX - w * f, y: a.minY, width: w * f, height: h)
        case "top": return CGRect(x: a.minX, y: a.minY, width: w, height: h * f)
        case "bottom": return CGRect(x: a.minX, y: a.maxY - h * f, width: w, height: h * f)
        case "topLeft": return CGRect(x: a.minX, y: a.minY, width: w / 2, height: h / 2)
        case "topRight": return CGRect(x: a.minX + w / 2, y: a.minY, width: w / 2, height: h / 2)
        case "bottomLeft": return CGRect(x: a.minX, y: a.minY + h / 2, width: w / 2, height: h / 2)
        case "bottomRight": return CGRect(x: a.minX + w / 2, y: a.minY + h / 2, width: w / 2, height: h / 2)
        case "leftThird": return CGRect(x: a.minX, y: a.minY, width: w / 3, height: h)
        case "centerThird": return CGRect(x: a.minX + w / 3, y: a.minY, width: w / 3, height: h)
        case "rightThird": return CGRect(x: a.minX + 2 * w / 3, y: a.minY, width: w / 3, height: h)
        case "leftTwoThirds": return CGRect(x: a.minX, y: a.minY, width: 2 * w / 3, height: h)
        case "rightTwoThirds": return CGRect(x: a.minX + w / 3, y: a.minY, width: 2 * w / 3, height: h)
        case "max": return a
        case "almostMax": return a.insetBy(dx: w * 0.05, dy: h * 0.05)
        case "center":
            let cw = min(current.width, w), ch = min(current.height, h)
            return CGRect(x: a.midX - cw / 2, y: a.midY - ch / 2, width: cw, height: ch)
        default: return nil
        }
    }

    // MARK: Accessibility plumbing

    static func frame(of window: AXUIElement) -> CGRect? {
        var pos = CGPoint.zero, size = CGSize.zero
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &value) == .success, let p = value,
              AXValueGetValue(p as! AXValue, .cgPoint, &pos) else { return nil }
        value = nil
        guard AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &value) == .success, let s = value,
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: pos, size: size)
    }

    static func set(frame: CGRect, on window: AXUIElement) {
        var origin = frame.origin, size = frame.size
        // size → position → size: apps clamp the size to the screen they are currently on.
        if let s = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s) }
        if let p = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p) }
        if let s = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s) }
    }

    private static func toggleFullscreen(_ window: AXUIElement) {
        var value: CFTypeRef?
        let attr = "AXFullScreen" as CFString
        let current = AXUIElementCopyAttributeValue(window, attr, &value) == .success && (value as? Bool) == true
        AXUIElementSetAttributeValue(window, attr, (!current) as CFBoolean)
    }

    /// Screens in Accessibility coordinates (origin top-left of the primary display).
    static func screensInAXSpace() -> [(frame: CGRect, visible: CGRect)] {
        guard let primary = NSScreen.screens.first else { return [] }
        let H = primary.frame.height
        func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height) }
        return NSScreen.screens.map { (frame: flip($0.frame), visible: flip($0.visibleFrame)) }
    }
}
