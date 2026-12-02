import SwiftUI

struct DockRootView: View {
    @ObservedObject var model: DockModel

    var body: some View {
        let bar = barView
        Group {
            switch model.edge {
            case "left":
                HStack(spacing: 0) { bar.padding(.vertical, DockModel.sideMargin); Spacer(minLength: 0) }
            case "right":
                HStack(spacing: 0) { Spacer(minLength: 0); bar.padding(.vertical, DockModel.sideMargin) }
            default:
                VStack(spacing: 0) { Spacer(minLength: 0); bar.padding(.horizontal, DockModel.sideMargin) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var barView: some View {
        let vertical = model.isVertical
        let layout: AnyLayout = vertical
            ? AnyLayout(VStackLayout(alignment: model.edge == "left" ? .leading : .trailing, spacing: DockModel.gap))
            : AnyLayout(HStackLayout(alignment: .bottom, spacing: DockModel.gap))
        let itemIndexes = Dictionary(uniqueKeysWithValues: model.items.enumerated().map { ($1.id, $0) })
        return layout {
            ForEach(Array(model.slots.enumerated()), id: \.element.id) { index, slot in
                switch slot {
                case .item(let item):
                    DockIcon(model: model, item: item, itemIndex: itemIndexes[item.id] ?? 0, size: model.iconSize, length: model.length(of: item), scale: scale(at: index), isFront: model.frontBundle == item.value)
                case .divider:
                    DockResizeHandle(model: model, vertical: vertical)
                }
            }
        }
        .padding(DockModel.padding)
        .cortexGlass(in: RoundedRectangle(cornerRadius: model.iconSize * CGFloat(Prefs.shared.dockRoundness), style: .continuous), darken: model.darken)
        .glassRim(cornerRadius: model.iconSize * CGFloat(Prefs.shared.dockRoundness), strength: 0.8)
        .contextMenu { barMenu }
        // Widgets dragged in from the gallery.
        .dropDestination(for: String.self) { items, _ in
            var added = false
            for raw in items where raw.hasPrefix("aio.widget:") {
                let id = String(raw.dropFirst("aio.widget:".count))
                if !model.hasWidget(id) { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.addWidget(id) }; added = true }
            }
            return added
        }
    }

    @ViewBuilder private var barMenu: some View {
        Toggle("Magnify icons", isOn: Binding(get: { Prefs.shared.dockMagnify }, set: { Prefs.shared.dockMagnify = $0 }))
        Toggle("Hide automatically", isOn: Binding(get: { Prefs.shared.dockAutohide }, set: { Prefs.shared.dockAutohide = $0 }))
        Menu("Size") {
            ForEach([32, 38, 44, 52, 60, 72], id: \.self) { s in
                Button("\(s) pt") { Prefs.shared.dockIconSize = Double(s) }
            }
        }
        Toggle("Group running apps", isOn: Binding(get: { Prefs.shared.dockGroupRunning }, set: { Prefs.shared.dockGroupRunning = $0 }))
        Button("Widget Gallery…") { DockWidgetGallery.shared.show(model: model) }
        Menu("Add widget") {
            ForEach(DockWidgetKind.all) { k in
                Button(k.title) { if model.hasWidget(k.id) { model.removeWidget(k.id) } else { model.addWidget(k.id) } }
            }
        }
        Menu("Presets") {
            ForEach(DockPreset.all) { preset in
                Button("\(preset.name) — \(preset.detail)") { preset.apply(to: model) }
            }
        }
        Menu("Widget style") {
            ForEach(DockWidgetTheme.all) { t in
                Button((Prefs.shared.dockWidgetTheme == t.id ? "✓ " : "") + t.name) { Prefs.shared.dockWidgetTheme = t.id }
            }
        }
        Menu("Position") {
            ForEach(["bottom", "left", "right"], id: \.self) { e in
                Button(e.capitalized) { Prefs.shared.dockEdge = e }
            }
        }
        Divider()
        Button("Dock Settings…") { (NSApp.delegate as? AppDelegate)?.openSettings() }
    }

    /// Smooth bell curve around the pointer, measured against each slot's resting centre.
    private func scale(at index: Int) -> CGFloat {
        guard model.magnify, model.draggingID == nil, let p = model.pointer else { return 1 }
        let size = model.iconSize
        let d = (p - model.centre(ofSlot: index)) / (size * 1.15)
        return 1 + (DockModel.maxScale - 1) * CGFloat(exp(-Double(d * d)))
    }
}

struct DockIcon: View {
    let model: DockModel
    let item: DockItem
    let itemIndex: Int
    /// Passed in (not read from `model`) so a size change re-renders every icon: `model` is a plain reference here,
    /// and SwiftUI skips re-rendering a view whose inputs look unchanged. Reading it from the model is why
    /// dragging the size handle grew the bar but left the icons as they were (and clipped them when shrinking).
    let size: CGFloat
    let length: CGFloat
    let scale: CGFloat
    var isFront = false
    @State private var drag: CGSize = .zero
    @State private var dropTargeted = false

    private var anchor: UnitPoint {
        switch model.edge {
        case "left": .leading
        case "right": .trailing
        default: .bottom
        }
    }

    var body: some View {
        let launching = model.launching.contains(item.id)
        stack(size: size, launching: launching)
            .offset(drag)
            .zIndex(drag == .zero ? 0 : 10)
            .opacity(dropTargeted ? 0.7 : 1)
            .contentShape(Rectangle())
            .onTapGesture {
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
                model.activate(item)
            }
            .gesture(dragGesture, including: item.kind == .trash ? .subviews : .all)
            .contextMenu { menu }
            .dropDestination(for: URL.self) { urls, _ in
                guard item.kind == .app else { return false }
                model.open(urls, with: item)
                return true
            } isTargeted: { dropTargeted = $0 }
    }

    @ViewBuilder private func stack(size: CGFloat, launching: Bool) -> some View {
        let front = item.kind == .app && isFront
        let show = item.running && Prefs.shared.dockIndicators
        let dot = Capsule()
            .fill(Color.white.opacity(show ? (front ? 1 : 0.7) : 0))
            .frame(width: front ? 12 : 4, height: 4)
            .shadow(color: .white.opacity(front && show ? 0.8 : 0), radius: 3)
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: front)
        // The indicator lives in the bar's padding, so every icon (Trash included) sits dead centre.
        let inset = DockModel.padding / 2 + 1.5
        switch model.edge {
        case "left": icon(size, launching).overlay(alignment: .leading) { dot.rotationEffect(.degrees(90)).offset(x: -inset - 2) }
        case "right": icon(size, launching).overlay(alignment: .trailing) { dot.rotationEffect(.degrees(90)).offset(x: inset + 2) }
        default: icon(size, launching).overlay(alignment: .bottom) { dot.offset(y: inset + 2) }
        }
    }

    @ViewBuilder private func icon(_ size: CGFloat, _ launching: Bool) -> some View {
        if item.kind == .widget {
            let len = length
            DockWidgetTile(kind: item.value, size: size, compact: len <= size * 1.3 || model.isVertical, model: model)
                .frame(width: len, height: size)
                .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
                .scaleEffect(scale, anchor: anchor)
                .animation(.spring(response: 0.22, dampingFraction: 0.78), value: scale)
        } else {
            appIcon(size, launching)
        }
    }

    private func appIcon(_ size: CGFloat, _ launching: Bool) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !launching)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let bounce = launching && Prefs.shared.dockBounce ? -abs(sin(t * 5.5)) * size * 0.32 : 0
            Image(nsImage: model.icon(for: item))
                .resizable().interpolation(.high)
                .frame(width: size, height: size)
                .shadow(color: .black.opacity(0.38), radius: 6, y: 3)
                .scaleEffect(scale, anchor: anchor)
                .animation(.spring(response: 0.22, dampingFraction: 0.78), value: scale)
                .offset(x: model.edge == "bottom" ? 0 : (model.edge == "left" ? -bounce : bounce),
                        y: model.edge == "bottom" ? bounce : 0)
                .overlay(alignment: .topTrailing) { badge }
        }
    }

    @ViewBuilder private var badge: some View {
        if let raw = item.badge, let text = DockBadge.display(raw) {
            Group {
                if text.isEmpty {
                    Circle().fill(Color.white).frame(width: 10, height: 10)      // long labels become a dot
                } else {
                    Text(text).font(.system(size: 10.5, weight: .bold).monospacedDigit()).foregroundStyle(.black)
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                        .background(Capsule().fill(Color.white))
                }
            }
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            .offset(x: 6, y: -6)
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { v in
                drag = v.translation
                model.draggingID = item.id
                model.hoveredID = nil
            }
            .onEnded { v in
                let vertical = model.isVertical
                let along = vertical ? v.translation.height : v.translation.width
                let across = vertical ? v.translation.width : v.translation.height
                let interior = model.edge == "left" ? across : -across
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { drag = .zero }
                model.draggingID = nil
                if interior > 90 {
                    model.unpin(item)
                } else {
                    let steps = Int((along / (model.iconSize + DockModel.gap)).rounded())
                    if steps != 0 { model.move(item.id, toItemIndex: itemIndex + steps) }
                }
            }
    }

    @ViewBuilder private var menu: some View {
        switch item.kind {
        case .app:
            Button(item.running ? "Show" : "Open") { model.activate(item) }
            if item.running {
                Button("Show All Windows") { model.exposé(item) }
                Button("Hide") { model.hide(item) }
                Button("Quit") { model.quit(item) }
                Button("Force Quit") { model.forceQuit(item) }
            }
            Button("Show in Finder") { model.reveal(item) }
            Button("Change Icon…") { model.chooseIcon(for: item) }
            if model.hasCustomIcon(item) { Button("Reset Icon") { model.resetIcon(for: item) } }
            Divider()
            if item.pinned { Button("Remove from Dock") { model.unpin(item) } }
            else { Button("Keep in Dock") { model.pin(item) } }
        case .folder:
            Button("Open in Finder") { model.activate(item) }
            Button("Change Icon…") { model.chooseIcon(for: item) }
            if model.hasCustomIcon(item) { Button("Reset Icon") { model.resetIcon(for: item) } }
            Button("Remove from Dock") { model.unpin(item) }
        case .widget:
            if item.value == "running" {
                Button("Show Running Apps Separately") { Prefs.shared.dockGroupRunning = false }
            } else {
                Button("Remove Widget") { model.removeWidget(item.value) }
            }
        case .trash:
            Button("Open Trash") { model.activate(item) }
        }
    }
}


enum DockBadge {
    /// What to draw for an app's badge: numbers (capped at 99+), short labels as-is, anything longer as a dot ("").
    /// nil means no badge.
    static func display(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if let n = Int(t) { return n <= 0 ? nil : (n > 99 ? "99+" : String(n)) }
        return t.count <= 3 ? t : ""
    }
}


/// The divider doubles as a size handle, like the macOS Dock's: drag it toward the screen centre to grow the icons,
/// toward the edge to shrink them. Double-click resets to 44 pt.
struct DockResizeHandle: View {
    @ObservedObject var model: DockModel
    let vertical: Bool
    @State private var hovering = false
    @State private var startSize: CGFloat?
    @State private var startMouse: CGPoint = .zero

    var body: some View {
        let active = hovering || startSize != nil
        Capsule().fill(Color.white.opacity(active ? 0.55 : 0.22))
            .frame(width: vertical ? model.iconSize * 0.6 : (active ? 2.5 : 1.5), height: vertical ? (active ? 2.5 : 1.5) : model.iconSize * 0.6)
            .frame(width: vertical ? nil : DockModel.dividerLength, height: vertical ? DockModel.dividerLength : model.iconSize)
            .contentShape(Rectangle().inset(by: -4))
            .onHover { h in
                withAnimation(.easeOut(duration: 0.12)) { hovering = h }
                if h { (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else if startSize == nil { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { _ in
                    // Screen coordinates: the Dock window itself resizes under the pointer while you drag.
                    let m = NSEvent.mouseLocation
                    if startSize == nil { startSize = model.iconSize; startMouse = m }
                    guard let base = startSize else { return }
                    let delta: CGFloat
                    switch model.edge {
                    case "left": delta = m.x - startMouse.x
                    case "right": delta = startMouse.x - m.x
                    default: delta = m.y - startMouse.y
                    }
                    let size = Self.size(from: base, drag: delta)
                    if abs(size - CGFloat(Prefs.shared.dockIconSize)) >= 1 { Prefs.shared.dockIconSize = Double(size) }
                }
                .onEnded { _ in
                    startSize = nil
                    if !hovering { NSCursor.pop() }
                })
            .onTapGesture(count: 2) { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { Prefs.shared.dockIconSize = 44 } }
            .help("Drag to resize the Dock · double-click for the default size")
    }

    /// Pure mapping (tested): half a point of icon per point dragged, clamped to 28…96, whole points.
    static func size(from base: CGFloat, drag: CGFloat) -> CGFloat {
        (min(96, max(28, base + drag * 0.5))).rounded()
    }
}


/// Every Dock widget, live: drag one onto the Dock (or click it) to add it; drag a widget off the Dock to remove it.
@MainActor
final class DockWidgetGallery {
    static let shared = DockWidgetGallery()
    private var window: NSPanel?

    func show(model: DockModel) {
        let w = window ?? {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 360), styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.titlebarAppearsTransparent = true
            p.title = "Dock Widgets"
            p.isFloatingPanel = true
            p.isReleasedWhenClosed = false
            p.isMovableByWindowBackground = true
            window = p
            return p
        }()
        let host = NSHostingView(rootView: DockWidgetGalleryView(model: model))
        w.contentView = host
        w.center()
        w.orderFrontRegardless()
    }
}

struct DockWidgetGalleryView: View {
    @ObservedObject var model: DockModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Drag a widget onto the Dock, or click to add or remove it. Drag one off the Dock to remove it.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 14) {
                    ForEach(DockWidgetKind.all) { k in
                        let on = model.hasWidget(k.id)
                        VStack(spacing: 8) {
                            DockWidgetTile(kind: k.id, size: 44, compact: k.span <= 1.3, model: model)
                                .frame(width: min(140, 44 * k.span), height: 44)
                                .allowsHitTesting(false)
                            Label(k.title, systemImage: on ? "checkmark.circle.fill" : k.symbol).font(.system(size: 11.5, weight: .medium))
                        }
                        .frame(maxWidth: .infinity).padding(12)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(on ? 0.12 : 0.05)))
                        .contentShape(Rectangle())
                        .onTapGesture { withAnimation(.spring(response: 0.35)) { if on { model.removeWidget(k.id) } else { model.addWidget(k.id) } } }
                        .onDrag { NSItemProvider(object: ("aio.widget:" + k.id) as NSString) }
                        .accessibilityLabel(k.title + (on ? ", in the Dock" : ""))
                        .accessibilityAddTraits(.isButton)
                    }
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 34).padding(.bottom, 18)
        .frame(minWidth: 520, minHeight: 320)
    }
}
