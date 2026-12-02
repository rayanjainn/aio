import AppKit
import SwiftUI
import QuickLookThumbnailing

/// Clicking a folder in the Dock fans out its newest files in a glass grid above the icon: click to open, drag
/// a file out to drop it anywhere, ⌘-click to show it in Finder. Esc or a click elsewhere closes it.
@MainActor
final class DockStack {
    static let shared = DockStack()
    private var panel: NSPanel?
    private let model = DockStackModel()
    private var monitors: [Any] = []

    func toggle(folder: URL, anchor: NSPoint, edge: String) {
        if panel?.isVisible == true, model.folder == folder { hide(); return }
        model.load(folder)
        let p = panel ?? build()
        let size = DockStackView.size(count: model.files.count)
        var frame = NSRect(x: anchor.x - size.width / 2, y: anchor.y + 10, width: size.width, height: size.height)
        switch edge {
        case "left": frame.origin = NSPoint(x: anchor.x + 10, y: anchor.y - size.height / 2)
        case "right": frame.origin = NSPoint(x: anchor.x - size.width - 10, y: anchor.y - size.height / 2)
        default: break
        }
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) }) {
            let v = screen.visibleFrame
            frame.origin.x = min(max(frame.minX, v.minX + 8), v.maxX - frame.width - 8)
            frame.origin.y = min(max(frame.minY, v.minY + 8), v.maxY - frame.height - 8)
        }
        p.setFrame(frame, display: true)
        model.appeared = false
        p.alphaValue = 1
        p.orderFrontRegardless()
        withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82)) { model.appeared = true }
        watch()
    }

    func hide() {
        monitors.forEach(NSEvent.removeMonitor); monitors.removeAll()
        guard let panel, panel.isVisible else { return }
        withAnimation(.easeIn(duration: 0.12)) { model.appeared = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) { [weak self] in
            guard let self, !self.model.appeared else { return }
            self.panel?.orderOut(nil)
        }
    }

    private func watch() {
        monitors.forEach(NSEvent.removeMonitor); monitors.removeAll()
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            if e.keyCode == 53 { MainActor.assumeIsolated { self?.hide() }; return nil }
            return e
        }) { monitors.append(m) }
    }

    private func build() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 2)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.animationBehavior = .none
        let host = NSHostingView(rootView: DockStackView(model: model, onClose: { [weak self] in self?.hide() }))
        host.sizingOptions = []
        p.contentView = host
        panel = p
        return p
    }
}

struct StackFile: Identifiable, Equatable {
    let url: URL
    let date: Date
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

@MainActor
final class DockStackModel: ObservableObject {
    @Published var folder: URL?
    @Published var files: [StackFile] = []
    @Published var thumbs: [URL: NSImage] = [:]
    @Published var appeared = false

    /// The 24 newest items (by date added when the volume knows it, else modified), folders included.
    func load(_ url: URL) {
        folder = url
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .contentModificationDateKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        files = items.compactMap { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return StackFile(url: u, date: v?.addedToDirectoryDate ?? v?.contentModificationDate ?? .distantPast)
        }.sorted { $0.date > $1.date }.prefix(24).map { $0 }
        for f in files where thumbs[f.url] == nil {
            let req = QLThumbnailGenerator.Request(fileAt: f.url, size: CGSize(width: 96, height: 96), scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
                guard let image = rep?.nsImage else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.thumbs[f.url] = image } }
            }
        }
        if thumbs.count > 300 { thumbs.removeAll() }
    }
}

struct DockStackView: View {
    @ObservedObject var model: DockStackModel
    let onClose: () -> Void
    @State private var hovered: URL?
    static let cell: CGFloat = 92
    static let cols = 4

    static func size(count: Int) -> CGSize {
        let rows = max(1, Int((Double(min(max(count, 1), 24)) / Double(cols)).rounded(.up)))
        return CGSize(width: CGFloat(cols) * cell + 32, height: CGFloat(min(rows, 4)) * (cell + 8) + 84)
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(model.folder?.lastPathComponent ?? "").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { if let f = model.folder { NSWorkspace.shared.open(f) }; onClose() } label: {
                    Label("Open in Finder", systemImage: "arrow.up.forward.app").font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            if model.files.isEmpty {
                Text("Empty").font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cell), spacing: 0), count: Self.cols), spacing: 8) {
                        ForEach(Array(model.files.enumerated()), id: \.element.id) { i, f in
                            tile(f)
                                .scaleEffect(model.appeared ? 1 : 0.6, anchor: .bottom)
                                .opacity(model.appeared ? 1 : 0)
                                .animation(.spring(response: 0.36, dampingFraction: 0.8).delay(model.appeared ? Double(i) * 0.012 : 0), value: model.appeared)
                        }
                    }
                }
            }
        }
        .padding(14)
        .cortexGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous), darken: 0.3)
        .glassRim(cornerRadius: 24)
        .environment(\.colorScheme, .dark)
        .scaleEffect(model.appeared ? 1 : 0.94, anchor: .bottom)
        .opacity(model.appeared ? 1 : 0)
    }

    private func tile(_ f: StackFile) -> some View {
        VStack(spacing: 4) {
            Image(nsImage: model.thumbs[f.url] ?? NSWorkspace.shared.icon(forFile: f.url.path)).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(width: 52, height: 52)
                .shadow(color: .black.opacity(0.3), radius: 3, y: 2)
            Text(f.name).font(.system(size: 10.5)).lineLimit(2).multilineTextAlignment(.center).truncationMode(.middle)
                .foregroundStyle(.white.opacity(hovered == f.url ? 0.98 : 0.75))
                .frame(width: Self.cell - 10, height: 28, alignment: .top)
        }
        .frame(width: Self.cell, height: Self.cell)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(hovered == f.url ? 0.12 : 0)))
        .contentShape(Rectangle())
        .onHover { h in hovered = h ? f.url : (hovered == f.url ? nil : hovered) }
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) { NSWorkspace.shared.activateFileViewerSelecting([f.url]) } else { NSWorkspace.shared.open(f.url) }
            onClose()
        }
        .onDrag { NSItemProvider(object: f.url as NSURL) }
        .help(f.name)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(f.name)
        .accessibilityAddTraits(.isButton)
    }
}
