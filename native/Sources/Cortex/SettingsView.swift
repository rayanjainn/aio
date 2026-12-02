import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Hooks the Settings window needs from the app.
struct SettingsActions {
    var reregisterHotkeys: () -> Void
    var systemDockHidden: () -> Bool
    var setSystemDockHidden: (Bool) -> Void
    var engineSummary: () -> String
    var reindex: () -> Void
    var toggleScreenMemory: () -> Void
    var openDiagnostics: () -> Void
    var addDockFolder: () -> Void
    var dockHasWidget: (String) -> Bool
    var dockSetWidget: (String, Bool) -> Void
    var dockModel: () -> DockModel? = { nil }
    var engine: EngineClient
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, shortcuts, snippets, quicklinks, launcher, island, dock, appearance, ai, connections, memory, privacy, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .shortcuts: "Shortcuts"
        case .memory: "Screen Memory"
        case .snippets: "Snippets"
        case .quicklinks: "Quicklinks"
        case .launcher: "Launcher"
        case .island: "Island"
        case .dock: "Dock"
        case .appearance: "Appearance"
        case .ai: "AI"
        case .connections: "Connections"
        case .privacy: "Privacy & Permissions"
        case .about: "About & Updates"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .shortcuts: "keyboard"
        case .memory: "clock.arrow.circlepath"
        case .snippets: "text.quote"
        case .quicklinks: "link"
        case .launcher: "square.grid.3x3"
        case .island: "capsule.portrait"
        case .dock: "dock.rectangle"
        case .appearance: "paintbrush"
        case .ai: "sparkles"
        case .connections: "link.circle"
        case .privacy: "hand.raised"
        case .about: "info.circle"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var prefs: Prefs
    let actions: SettingsActions
    @State var section: SettingsSection

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $section) { s in
                Label(s.title, systemImage: s.symbol).tag(s)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 230)
        } detail: {
            Group {
                switch section {
                case .general: GeneralPane(prefs: prefs, actions: actions)
                case .shortcuts: ShortcutsPane(actions: actions)
                case .memory: MemoryPane(actions: actions)
                case .snippets: SnippetsPane()
                case .quicklinks: QuicklinksPane()
                case .launcher: LauncherPane(prefs: prefs)
                case .island: IslandPane(prefs: prefs)
                case .dock: DockPane(prefs: prefs, actions: actions)
                case .appearance: AppearancePane(prefs: prefs)
                case .ai: AIPane()
                case .privacy: PrivacyPane(prefs: prefs, actions: actions)
                case .connections: ConnectionsPane(engine: actions.engine)
                case .about: AboutPane(actions: actions)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(section.title)
        }
        .frame(minWidth: 760, minHeight: 500)
    }
}

// MARK: panes

struct GeneralPane: View {
    @ObservedObject var prefs: Prefs
    let actions: SettingsActions

    var body: some View {
        Form {
            Section("Startup") {
                Toggle("Open AIO at login", isOn: Binding(get: { prefs.launchAtLogin }, set: { prefs.launchAtLogin = $0 }))
            }
            Section("Nudges") {
                Toggle("Tell me when an app drains the battery", isOn: $prefs.batteryCoach)
                Toggle("Hide other apps when a focus session starts", isOn: $prefs.focusHideOthers)
            }
            Section("Move to another Mac") {
                HStack {
                    Button("Export settings…") { SettingsTransfer.export() }
                    Button("Import settings…") { SettingsTransfer.importFrom() }
                }
                Text("Copies your Dock, widgets, snippets, quicklinks, layouts and preferences to a folder (an iCloud Drive folder works). Your AI keys are never exported.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Keyboard") {
                Toggle("Hyper key: Caps Lock presses ⌃⌥⌘⇧ together with another key", isOn: $prefs.hyperKey)
                Text("Use it as a modifier in Settings → Shortcuts, e.g. Hyper+Space. Needs Accessibility. Undone when you turn it off or quit AIO.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Search engine") {
                LabeledContent("Status", value: actions.engineSummary())
                Button("Re-index now") { actions.reindex() }
            }
            Section("Screen memory") {
                Text("AIO can remember what was on your screen so you can search it later. It is off until you turn it on, and it never captures password fields or apps you block.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Pause / resume screen memory") { actions.toggleScreenMemory() }
            }
        }
    }
}

struct ShortcutRecorder: View {
    let id: String
    @State private var accel: String
    @State private var recording = false
    @State private var monitor: Any?
    let onChange: () -> Void

    init(id: String, accel: String, onChange: @escaping () -> Void) {
        self.id = id
        _accel = State(initialValue: accel)
        self.onChange = onChange
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(recording ? "Type shortcut…" : Accelerator.display(accel)) { toggle() }
                .buttonStyle(.bordered)
                .frame(minWidth: 130)
            if let err = HotKeyCenter.shared.errors[id] { Text(err).font(.caption).foregroundStyle(.orange) }
            if ConfigFile.shortcuts()[id] != nil {
                Button("Reset") { set(nil) }.buttonStyle(.borderless).font(.caption)
            }
        }
        .onDisappear { stop() }
    }

    private var defaultAccel: String { ShortcutTable.all.first(where: { $0.id == id })?.accel ?? "" }

    private func set(_ new: String?) {
        ConfigFile.setShortcut(id, new)
        accel = new ?? defaultAccel
        onChange()
    }

    private func toggle() {
        if recording { stop(); return }
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }                     // esc cancels
            if event.keyCode == 51 { set(""); stop(); return nil }            // delete turns it off
            if let text = Accelerator.format(keyCode: event.keyCode, flags: event.modifierFlags.intersection(.deviceIndependentFlagsMask)) {
                set(text)
                stop()
            }
            return nil
        }
    }

    private func stop() {
        recording = false
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
    }
}

struct ShortcutsPane: View {
    let actions: SettingsActions
    @State private var tick = 0
    @State private var appIDs: [String] = ConfigFile.shortcuts().keys.filter { $0.hasPrefix("app:") }.sorted()

    @ObservedObject private var prefs = Prefs.shared

    var body: some View {
        Form {
            Section("⌘Tab") {
                Toggle("Use AIO's app switcher for ⌘Tab", isOn: $prefs.cmdTabSwitcher)
                Text("Apps with live window previews. Hold ⌘: ⇥ next, ⇧⇥ back, ` or ↓ into the app's windows, Q quit, H hide, Esc cancel. Let go to switch. Needs Accessibility.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(["General", "Windows"], id: \.self) { group in
                Section(group) {
                    ForEach(ShortcutTable.all.filter { $0.group == group }, id: \.id) { entry in
                        LabeledContent(entry.label) {
                            ShortcutRecorder(id: entry.id, accel: ShortcutTable.effective().first(where: { $0.id == entry.id })?.accel ?? entry.accel) {
                                actions.reregisterHotkeys()
                                tick += 1
                            }
                            .id("\(entry.id)-\(tick)")
                        }
                    }
                }
            }
            Section("Open an app") {
                ForEach(appIDs, id: \.self) { id in
                    LabeledContent(appName(id)) {
                        HStack {
                            ShortcutRecorder(id: id, accel: ConfigFile.shortcuts()[id] ?? "") { actions.reregisterHotkeys() }
                            Button(role: .destructive) {
                                ConfigFile.setShortcut(id, nil)
                                appIDs.removeAll { $0 == id }
                                actions.reregisterHotkeys()
                            } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                    }
                }
                Button("Add an app…") { addApp() }
            }
            Section { Text("Click a shortcut, then press the new combination. Delete turns one off. Window shortcuts need Accessibility access (Privacy & Permissions).").font(.callout).foregroundStyle(.secondary) }
        }
    }

    private func appName(_ id: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: String(id.dropFirst(4))) else { return String(id.dropFirst(4)) }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let bid = Bundle(url: url)?.bundleIdentifier else { return }
        let id = "app:" + bid
        if ConfigFile.shortcuts()[id] == nil { ConfigFile.setShortcut(id, "") }
        if !appIDs.contains(id) { appIDs.append(id) }
    }
}

struct IslandPane: View {
    @ObservedObject var prefs: Prefs
    var body: some View {
        Form {
            Section {
                Toggle("Show the Island", isOn: $prefs.islandEnabled)
                Toggle("Expand when the pointer touches it", isOn: $prefs.islandHoverExpand)
                Toggle("Hide it while a full-screen app is showing", isOn: $prefs.islandHideFullscreen)
                Toggle("Also show a pill on my other displays", isOn: $prefs.islandAllDisplays)
                LabeledContent("Hover delay") {
                    HStack {
                        Slider(value: $prefs.islandHoverDelay, in: 0...0.8).frame(width: 200)
                        Text(String(format: "%.2f s", prefs.islandHoverDelay)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Toggle("Music takes priority over timers and downloads", isOn: $prefs.islandMusicFirst)
                LabeledContent("Show the next meeting") {
                    HStack {
                        Slider(value: $prefs.islandMeetingLead, in: 5...60, step: 5).frame(width: 200)
                        Text("\(Int(prefs.islandMeetingLead)) min before").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Picker("Show the Island on", selection: $prefs.islandDisplay) {
                    Text("Automatic (the display with the notch)").tag("auto")
                    ForEach(NSScreen.screens, id: \.localizedName) { s in Text(s.localizedName).tag(s.localizedName) }
                }
                Text("Swipe sideways with two fingers to change page. Drop files on it to park them on the Shelf.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Apps in the Island") {
                ForEach(prefs.islandApps, id: \.self) { bundle in
                    HStack {
                        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20)
                            Text(FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
                        } else { Text(bundle) }
                        Spacer()
                        Button("Remove") { prefs.islandApps.removeAll { $0 == bundle } }.buttonStyle(.borderless)
                    }
                }
                Button("Add an app…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.application]
                    panel.directoryURL = URL(fileURLWithPath: "/Applications")
                    panel.allowsMultipleSelection = true
                    NSApp.activate(ignoringOtherApps: true)
                    if panel.runModal() == .OK {
                        for u in panel.urls { if let id = Bundle(url: u)?.bundleIdentifier, !prefs.islandApps.contains(id) { prefs.islandApps.append(id) } }
                    }
                }
                Text("They appear on the Island's Tools page, one tap to open.").font(.callout).foregroundStyle(.secondary)
            }
            Section("Shelf rules") {
                TextEditor(text: $prefs.shelfRules)
                    .font(.system(size: 12, design: .monospaced)).frame(minHeight: 70)
                Text("One rule per line: file types, an arrow, a folder. Files you drop on the Island are also copied there. Example:  png jpg heic -> ~/Pictures/Shelf")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Live activities") {
                Toggle("Now Playing (any app)", isOn: $prefs.islandMusic)
                Toggle("Synced lyrics", isOn: $prefs.islandLyrics)
                Toggle("Volume and brightness HUD (replaces the macOS overlay)", isOn: $prefs.islandHUD)
                Toggle("Next meeting, with a Join button", isOn: $prefs.islandCalendar)
                Toggle("Charging when you plug in", isOn: $prefs.islandCharging)
                Toggle("AirPods and Bluetooth devices connecting", isOn: $prefs.islandBluetooth)
                Toggle("Downloads in progress", isOn: $prefs.islandDownloads)
                Toggle("Microphone / camera in use", isOn: $prefs.islandPrivacy)
            }
            Section {
                Text("The HUD needs Accessibility access to take over the volume and brightness keys. Calendar and Bluetooth ask for their own permission the first time they're used.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct DockPane: View {
    static func apply(_ p: Prefs, size: Double, magnification: Double, spacing: Double, roundness: Double, dots: Bool = true) {
        p.dockIconSize = size; p.dockMagnification = magnification; p.dockSpacing = spacing; p.dockRoundness = roundness
        p.dockMagnify = magnification > 1.01; p.dockIndicators = dots
    }

    @ObservedObject var prefs: Prefs
    let actions: SettingsActions
    @State private var hidden = false
    @State private var widgetTick = 0

    var body: some View {
        Form {
            Section {
                Toggle("Show the AIO Dock", isOn: $prefs.dockEnabled)
                Picker("Position", selection: $prefs.dockEdge) {
                    Text("Bottom").tag("bottom")
                    Text("Left").tag("left")
                    Text("Right").tag("right")
                }
                .pickerStyle(.segmented)
                Toggle("Hide automatically (reveal at the screen edge)", isOn: $prefs.dockAutohide)
                Toggle("Magnify icons under the pointer", isOn: $prefs.dockMagnify)
                LabeledContent("Icon size") {
                    HStack {
                        Slider(value: $prefs.dockIconSize, in: 28...96, step: 2).frame(width: 220)
                        Text("\(Int(prefs.dockIconSize)) pt").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            Section("Presets") {
                HStack {
                    Button("Classic") { Self.apply(prefs, size: 48, magnification: 1.7, spacing: 8, roundness: 0.42) }
                    Button("Compact") { Self.apply(prefs, size: 36, magnification: 1.35, spacing: 4, roundness: 0.3) }
                    Button("Large") { Self.apply(prefs, size: 64, magnification: 1.3, spacing: 10, roundness: 0.5) }
                    Button("Minimal") { Self.apply(prefs, size: 40, magnification: 1.0, spacing: 6, roundness: 0.2, dots: false) }
                    Button("Showy") { Self.apply(prefs, size: 52, magnification: 2.1, spacing: 9, roundness: 0.6) }
                }
                Picker("Show the Dock on", selection: $prefs.dockDisplay) {
                    Text("Main display").tag("main")
                    ForEach(NSScreen.screens.dropFirst(), id: \.localizedName) { s in Text(s.localizedName).tag(s.localizedName) }
                }
            }
            Section("Feel") {
                LabeledContent("Magnification") {
                    HStack {
                        Slider(value: $prefs.dockMagnification, in: 1.1...2.2).frame(width: 220)
                        Text(String(format: "%.0f%%", (prefs.dockMagnification - 1) * 100)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }.disabled(!prefs.dockMagnify)
                LabeledContent("Spacing") {
                    HStack {
                        Slider(value: $prefs.dockSpacing, in: 0...20, step: 1).frame(width: 220)
                        Text("\(Int(prefs.dockSpacing)) pt").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Corner roundness") {
                    HStack {
                        Slider(value: $prefs.dockRoundness, in: 0.1...0.7).frame(width: 220)
                        Text(String(format: "%.0f%%", prefs.dockRoundness * 100)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Toggle("Click the active app's icon to hide it", isOn: $prefs.dockClickHides)
                Toggle("Running-app dots", isOn: $prefs.dockIndicators)
                Toggle("Bounce while an app launches", isOn: $prefs.dockBounce)
                Toggle("Show running apps that aren't pinned", isOn: $prefs.dockShowRunning)
                Toggle("Gather them into one Active Apps tile", isOn: $prefs.dockGroupRunning)
                if let dock = actions.dockModel() {
                    LabeledContent("Presets") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(DockPreset.all) { preset in
                                    let theme = DockWidgetTheme.named(preset.theme)
                                    Button { preset.apply(to: dock) } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(theme.colors.isEmpty ? AnyShapeStyle(Color.white.opacity(0.15)) : AnyShapeStyle(LinearGradient(colors: theme.colors, startPoint: .topLeading, endPoint: .bottomTrailing)))
                                                .frame(width: 120, height: 34)
                                                .overlay(HStack(spacing: 5) {
                                                    ForEach(preset.widgets, id: \.self) { w in
                                                        Image(systemName: DockWidgetKind.find(w)?.symbol ?? "square").font(.system(size: 11, weight: .semibold))
                                                    }
                                                }.foregroundStyle(theme.ink))
                                            Text(preset.name).font(.caption.weight(.semibold))
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .help(preset.detail)
                                }
                            }
                        }
                    }
                }
                LabeledContent("Widget style") {
                    HStack(spacing: 8) {
                        ForEach(DockWidgetTheme.all) { t in
                            Button { prefs.dockWidgetTheme = t.id } label: {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(t.colors.isEmpty ? AnyShapeStyle(Color.white.opacity(0.15)) : AnyShapeStyle(LinearGradient(colors: t.colors, startPoint: .topLeading, endPoint: .bottomTrailing)))
                                    .frame(width: 30, height: 30)
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(prefs.dockWidgetTheme == t.id ? Color.accentColor : Color.white.opacity(0.2), lineWidth: prefs.dockWidgetTheme == t.id ? 2 : 0.6))
                            }
                            .buttonStyle(.plain)
                            .help(t.name)
                        }
                    }
                }
                Button("Reset Dock look to defaults") {
                    prefs.dockIconSize = 44; prefs.dockMagnification = 1.55; prefs.dockSpacing = 7; prefs.dockRoundness = 0.42
                    prefs.dockDarken = 0; prefs.dockIndicators = true; prefs.dockBounce = true; prefs.dockShowRunning = true
                }
            }
            Section("Look") {
                HStack {
                    Button("Clear") { prefs.dockDarken = 0 }
                    Button("Smoky") { prefs.dockDarken = 0.3 }
                    Button("Midnight") { prefs.dockDarken = 0.6 }
                }
                LabeledContent("Glass darkness") {
                    HStack {
                        Slider(value: $prefs.dockDarken, in: 0...0.8).frame(width: 220)
                        Text("\(Int(prefs.dockDarken * 100))%").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            Section("Top Bar") {
                Toggle("Use the AIO Top Bar instead of the macOS menu bar", isOn: $prefs.topBar)
                Text("Same height as your menu bar, clear over the wallpaper. Every app menu is read live and opens as a real menu. Needs Accessibility.")
                    .font(.callout).foregroundStyle(.secondary)
                if prefs.topBar {
                    TopBarModulesEditor(prefs: prefs)
                    Toggle("Show seconds in the clock", isOn: $prefs.topBarSeconds)
                }
            }
            Section("Menu bar") {
                Toggle("Also show the Dock as a menu in the menu bar", isOn: $prefs.dockMenuBar)
            }
            Section("Profiles") {
                let names = DockModel.profiles().keys.sorted()
                Picker("With an external display", selection: $prefs.dockProfileExternal) {
                    Text("Don't switch").tag("")
                    ForEach(names, id: \.self) { Text($0).tag($0) }
                }
                Picker("On the built-in display only", selection: $prefs.dockProfileBuiltIn) {
                    Text("Don't switch").tag("")
                    ForEach(names, id: \.self) { Text($0).tag($0) }
                }
                Text("Save a profile from ⌘K: type  dock work  and press Return. Switch with  dock work.").font(.callout).foregroundStyle(.secondary)
            }
            Section("Dock widgets") {
                ForEach(DockWidgetKind.all) { k in
                    Toggle(isOn: Binding(get: { actions.dockHasWidget(k.id) }, set: { actions.dockSetWidget(k.id, $0); widgetTick += 1 })) {
                        Label(k.title, systemImage: k.symbol)
                    }
                }
                .id(widgetTick)
                Text("Live tiles that sit in the Dock between your apps. Right-click a tile to remove it; drag to reorder.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Items") {
                Toggle("Window previews when hovering an app", isOn: $prefs.dockPreviews)
                Toggle("Show the Trash", isOn: $prefs.dockShowTrash)
                Button("Add a folder…") { actions.addDockFolder() }
                Text("Drag icons to reorder, drag one away to remove it, drop files on an app to open them with it, right-click for more. Previews need Screen Recording access.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("macOS Dock") {
                Toggle("Hide the macOS Dock while AIO runs", isOn: Binding(get: { hidden }, set: { hidden = $0; actions.setSystemDockHidden($0) }))
                Text("AIO restores your Dock settings when it quits. If it ever doesn't, run:  defaults delete com.apple.dock autohide-delay; killall Dock")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .onAppear { hidden = actions.systemDockHidden() }
    }
}

struct AppearancePane: View {
    @ObservedObject var prefs: Prefs
    var body: some View {
        Form {
            Section("Theme") {
                Picker("Glass", selection: $prefs.theme) {
                    Text("Graphite").tag("graphite")
                    Text("Frost").tag("frost")
                    Text("Ink").tag("ink")
                }
                .pickerStyle(.segmented)
                Text("Shared by ⌘K, the Dock, the Island, widgets, the Launcher and the Top Bar panels. Open ones update as they redraw.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Palette glass") {
                LabeledContent("Darkness") {
                    HStack {
                        Slider(value: $prefs.paletteDarken, in: 0...0.8).frame(width: 220)
                        Text("\(Int(prefs.paletteDarken * 100))%").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Text("Lower is clearer Liquid Glass; higher is easier to read over busy windows.").font(.callout).foregroundStyle(.secondary)
            }
            Section("⌘K size") {
                LabeledContent("Width") {
                    HStack {
                        Slider(value: $prefs.paletteWidth, in: 560...1100, step: 10).frame(width: 220)
                        Text("\(Int(prefs.paletteWidth)) pt").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Height") {
                    HStack {
                        Slider(value: $prefs.paletteRows, in: 4...14, step: 1).frame(width: 220)
                        Text("\(Int(prefs.paletteRows)) rows").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Toggle("Show what ⌘K can do (AI, GitHub, Clipboard…) under the search field", isOn: $prefs.paletteChips)
                Button("Reset size") { prefs.paletteWidth = 740; prefs.paletteRows = 8 }
                Text("Open ⌘K while you drag to see it change. Type  help  in ⌘K for the full list of commands.").font(.callout).foregroundStyle(.secondary)
            }
            Section("Top Bar") {
                Toggle("Use the AIO Top Bar instead of the macOS menu bar", isOn: $prefs.topBar)
                Text("Same height as your menu bar, clear over the wallpaper. Every app menu is read live and opens as a real menu. Needs Accessibility.")
                    .font(.callout).foregroundStyle(.secondary)
                if prefs.topBar {
                    TopBarModulesEditor(prefs: prefs)
                    Toggle("Show seconds in the clock", isOn: $prefs.topBarSeconds)
                }
            }
            Section("Menu bar") {
                Picker("Style", selection: $prefs.menuBarStyle) {
                    Text("macOS default").tag("off")
                    Text("Black (blends with the notch)").tag("black")
                    Text("Smoked glass").tag("smoke")
                    Text("Fade").tag("fade")
                }
                Text("Draws behind the menu bar, so every menu and icon works as before. With \u{201C}Reduce transparency\u{201D} on, macOS draws the menu bar solid and the style can\u{2019}t show through. macOS still picks the text colour from your wallpaper, so Black and Smoked read best in Dark mode.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Desktop widgets") {
                Toggle("Snap widgets to a grid when you let go", isOn: $prefs.widgetSnap)
                Text("Drag a widget's bottom-right corner to resize it.").font(.callout).foregroundStyle(.secondary)
            }
            Section("Window snapping") {
                Toggle("Animate snapping", isOn: $prefs.windowAnimate)
                Toggle("Snap by dragging a window to a screen edge or corner", isOn: $prefs.windowDragSnap)
                if prefs.windowDragSnap && WindowSnapDrag.systemTilingOn {
                    HStack {
                        Text("macOS is tiling dragged windows itself, so AIO stays out of the way. To use AIO's (corners, gaps, glass preview), turn off \u{201C}Drag windows to screen edges to tile\u{201D}.")
                            .font(.callout).foregroundStyle(.secondary)
                        Button("Open Desktop & Dock") {
                            if let u = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension") { NSWorkspace.shared.open(u) }
                        }
                    }
                }
                LabeledContent("Gap between windows") {
                    HStack {
                        Slider(value: $prefs.windowGap, in: 0...24, step: 2).frame(width: 220)
                        Text("\(Int(prefs.windowGap)) pt").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Text("Press a half shortcut again (⌃⌥← twice) to cycle ½ → ⅔ → ⅓. Drag to the top edge to maximise, to a side for halves, into a corner for quarters.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let button: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(granted ? Color.green : Color.secondary).font(.system(size: 18))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted { Button(button, action: action) }
        }
    }
}

struct PrivacyPane: View {
    @ObservedObject var prefs: Prefs
    let actions: SettingsActions
    var body: some View {
        Form {
            if !prefs.onboardingDone {
                Section {
                    Text("Welcome to AIO. Grant what you want to use — everything is optional, and you can change it later.")
                    Button("Done") { prefs.onboardingDone = true }
                }
            }
            PermissionsCenter()
            Section("Now Playing") {
                Text("AIO reads what's playing from macOS itself, so Apple Music, Spotify, browsers and more need no permission.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct AboutPane: View {
    let actions: SettingsActions
    @State private var status = "Not checked yet"
    @State private var update: UpdateInfo?
    @State private var checking = false
    @ObservedObject private var updater = SelfUpdater.shared
    @ObservedObject private var prefs = Prefs.shared

    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: AppInfo.version)
                LabeledContent("Signed by", value: AppInfo.signer)
                LabeledContent("macOS", value: ProcessInfo.processInfo.operatingSystemVersionString)
            }
            Section("Updates") {
                Toggle("Install updates automatically", isOn: $prefs.autoUpdate)
                Text("AIO checks every few hours and installs a new version when you've been away from the keyboard for a minute. Permissions carry over as long as releases are signed with the same certificate.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Status", value: updater.message.isEmpty ? status : updater.message)
                HStack {
                    Button(checking ? "Checking…" : "Check for updates") { Task { await check() } }.disabled(checking)
                    if let update {
                        Button("Install \(update.tag)") { Task { await SelfUpdater.shared.install(update) } }
                        Button("Download only") { NSWorkspace.shared.open(update.url) }
                    }
                }
            }
            Section("Troubleshooting") {
                Button("Open Diagnostics") { actions.openDiagnostics() }
                Button("Reveal log files") { NSWorkspace.shared.activateFileViewerSelecting([Log.fileURL]) }
            }
        }
    }

    private func check() async {
        checking = true
        defer { checking = false }
        do {
            if let u = try await UpdateChecker.check(current: AppInfo.version) {
                update = u
                status = "\(u.tag) is available"
            } else {
                update = nil
                status = "You're up to date"
            }
        } catch {
            status = "Couldn't check: \(error.localizedDescription)"
        }
    }
}

// MARK: window

@MainActor
final class SettingsController {
    private var window: NSWindow?
    private let actions: SettingsActions

    init(actions: SettingsActions) { self.actions = actions }

    func show(_ section: SettingsSection = .general) {
        let view = SettingsView(prefs: .shared, actions: actions, section: section)
        let host = NSHostingView(rootView: view)
        if let w = window {
            w.contentView = host
        } else {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 540),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = "AIO Settings"
            w.isReleasedWhenClosed = false
            w.center()
            w.contentView = host
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}


struct SnippetsPane: View {
    @ObservedObject private var store = SnippetStore.shared
    @State private var name = ""
    @State private var text = ""

    var body: some View {
        Form {
            Section("New snippet") {
                TextField("Name", text: $name)
                TextEditor(text: $text).frame(height: 90).font(.system(size: 12))
                Button("Add snippet") {
                    guard !text.isEmpty else { return }
                    store.add(name: name.isEmpty ? String(text.prefix(40)) : name, text: text)
                    name = ""; text = ""
                }
            }
            Section("Your snippets") {
                if store.items.isEmpty { Text("None yet. In the palette, type  snip  to paste one into any app.").foregroundStyle(.secondary) }
                ForEach($store.items) { $item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField("Name", text: $item.name).textFieldStyle(.roundedBorder)
                            TextField("Keyword", text: $item.keyword).textFieldStyle(.roundedBorder).frame(width: 110)
                            Button(role: .destructive) { store.remove(item) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                        Text(item.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .onChange(of: item) { _, _ in store.save() }
                }
            }
        }
    }
}

struct QuicklinksPane: View {
    @ObservedObject private var store = QuicklinkStore.shared
    @State private var name = ""
    @State private var keyword = ""
    @State private var url = ""

    var body: some View {
        Form {
            Section("New quicklink") {
                TextField("Name", text: $name)
                TextField("Keyword (type it in the palette)", text: $keyword)
                TextField("URL — use {query} for the text you type", text: $url)
                Button("Add quicklink") {
                    guard !name.isEmpty, !keyword.isEmpty, !url.isEmpty else { return }
                    store.items.append(Quicklink(name: name, keyword: keyword, url: url)); store.save()
                    name = ""; keyword = ""; url = ""
                }
            }
            Section("Your quicklinks") {
                ForEach($store.items) { $item in
                    HStack {
                        TextField("Name", text: $item.name).textFieldStyle(.roundedBorder).frame(width: 150)
                        TextField("Keyword", text: $item.keyword).textFieldStyle(.roundedBorder).frame(width: 80)
                        TextField("URL", text: $item.url).textFieldStyle(.roundedBorder)
                        Button(role: .destructive) { store.items.removeAll { $0.id == item.id }; store.save() } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }
                    .onChange(of: item) { _, _ in store.save() }
                }
                Button("Restore defaults") { store.items = QuicklinkStore.defaults; store.save() }
            }
        }
    }
}


struct MemoryPane: View {
    let actions: SettingsActions
    @State private var recording = false
    @State private var retention = 30
    @State private var blocked = ""
    @State private var raw = false
    @State private var status = "Checking…"

    var body: some View {
        Form {
            Section {
                Toggle("Remember what's on my screen", isOn: Binding(get: { recording }, set: { want in
                    if want != recording { Task { await toggle() } }
                }))
                Text("AIO reads the text on your screen (on this Mac only) so you can search it later: type  mem  in the palette. It never captures password fields or blocked apps. Needs Screen Recording access. ⌘⇧P pauses it.")
                    .font(.callout).foregroundStyle(.secondary)
                LabeledContent("Engine", value: status)
            }
            Section("Retention & privacy") {
                Stepper("Keep \(retention) days", value: $retention, in: 1...365).onChange(of: retention) { _, _ in Task { await save() } }
                Toggle("Keep screenshots (uses much more disk)", isOn: $raw).onChange(of: raw) { _, _ in Task { await save() } }
                TextField("Never capture these apps (comma-separated)", text: $blocked).onSubmit { Task { await save() } }
                Button("Save") { Task { await save() } }
            }
        }
        .task { await load() }
    }

    private func config() async -> [String: Any] {
        guard let data = try? await actions.engine.call("config_get"),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        return obj
    }

    private func load() async {
        let cfg = await config()
        retention = (cfg["retentionDays"] as? NSNumber)?.intValue ?? 30
        raw = (cfg["rawStorage"] as? Bool) ?? false
        blocked = ((cfg["blockedApps"] as? [String]) ?? []).joined(separator: ", ")
        if let d = try? await actions.engine.call("recording_get"), let v = (try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])) as? Bool {
            recording = v
            status = v ? "Remembering" : "Paused"
        } else { status = "Engine not running" }
    }

    private func toggle() async {
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        _ = try? await actions.engine.call("recording_toggle")
        await load()
    }

    private func save() async {
        var cfg = await config()
        cfg["retentionDays"] = retention
        cfg["rawStorage"] = raw
        cfg["blockedApps"] = blocked.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        _ = try? await actions.engine.call("config_set", cfg)
    }
}


struct LauncherPane: View {
    @ObservedObject var prefs: Prefs

    var body: some View {
        Form {
            Section {
                Text("A full-screen launcher for every app on your Mac. Open it with ⌃⌥L (change it in Shortcuts), the menu bar, ⌘K → \u{201C}launcher\u{201D}, or a hot corner. Right-click an app to put it in a folder, rename, hide or uninstall it.")
                    .font(.callout).foregroundStyle(.secondary)
                Picker("Hot corner", selection: $prefs.launcherHotCorner) {
                    Text("None").tag("none")
                    Text("Top left").tag("topLeft")
                    Text("Top right").tag("topRight")
                    Text("Bottom left").tag("bottomLeft")
                    Text("Bottom right").tag("bottomRight")
                }
            }
            Section("Look") {
                LabeledContent("Icon size") {
                    HStack {
                        Slider(value: $prefs.launcherIconSize, in: 48...128, step: 4).frame(width: 220)
                        Text("\(Int(prefs.launcherIconSize)) pt").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Columns") {
                    HStack {
                        Slider(value: $prefs.launcherColumns, in: 2...14, step: 1).frame(width: 220)
                        Text(prefs.launcherColumns < 3 ? "Fill the screen" : "\(Int(prefs.launcherColumns))").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Toggle("Show app names", isOn: $prefs.launcherShowTitles)
                HStack {
                    Button("Group apps into folders by category") { (NSApp.delegate as? AppDelegate)?.launcherAutoGroup() }
                    Button("Remove all folders") { (NSApp.delegate as? AppDelegate)?.launcherReset() }
                }
                Toggle("Show widgets (date, music, weather, calendar)", isOn: $prefs.launcherWidgets)
                HStack {
                    Text("Drag widgets between the left and right columns, or right-click one to move or hide it.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("All on the left") { prefs.launcherWidgetLayout = .standard }
                    Button("All on the right") { prefs.launcherWidgetLayout = LauncherWidgetLayout(left: [], right: LauncherWidgetLayout.all) }
                }
                LabeledContent("Background dimming") {
                    HStack {
                        Slider(value: $prefs.launcherDim, in: 0...0.7).frame(width: 220)
                        Text("\(Int(prefs.launcherDim * 100))%").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("Choose wallpaper…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.image]
                        NSApp.activate(ignoringOtherApps: true)
                        if panel.runModal() == .OK, let u = panel.url { prefs.launcherWallpaper = u.path }
                    }
                    Button("Use song artwork") { prefs.launcherWallpaper = "music" }
                        .help("The playing song's colours, moving slowly behind your apps")
                    if prefs.launcherWallpaper == "music" {
                        Text("Song artwork").foregroundStyle(.secondary)
                        Button("Remove") { prefs.launcherWallpaper = "" }
                    } else if !prefs.launcherWallpaper.isEmpty {
                        Text(URL(fileURLWithPath: prefs.launcherWallpaper).lastPathComponent).foregroundStyle(.secondary).lineLimit(1)
                        Button("Remove") { prefs.launcherWallpaper = "" }
                    }
                }
            }
        }
    }
}


/// Which modules sit on the right of the Top Bar, and in what order: for every app, or a profile that takes
/// over while one app is in front (coding tools with CPU and network, Music with now playing…).
struct TopBarModulesEditor: View {
    @ObservedObject var prefs: Prefs
    @State private var target = ""     // "" = every app; else a bundle id

    private var list: [String] {
        get { target.isEmpty ? prefs.topBarModules : (prefs.topBarProfiles[target] ?? prefs.topBarModules) }
    }
    private func set(_ new: [String]) {
        if target.isEmpty { prefs.topBarModules = new } else { prefs.topBarProfiles[target] = new }
    }
    private var apps: [(String, String)] {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap { a in a.bundleIdentifier.map { ($0, a.localizedName ?? $0) } }
        let saved = prefs.topBarProfiles.keys.filter { k in !running.contains { $0.0 == k } }.map { ($0, $0) }
        return (running + saved).sorted { $0.1 < $1.1 }
    }

    var body: some View {
        let on = list
        VStack(alignment: .leading, spacing: 4) {
            Picker("Modules for", selection: $target) {
                Text("Every app").tag("")
                ForEach(apps, id: \.0) { id, name in Text(prefs.topBarProfiles[id] != nil ? "\(name) (own set)" : name).tag(id) }
            }
            ForEach(Array(on.enumerated()), id: \.element) { i, id in
                if let m = TopBarModule(rawValue: id) {
                    HStack {
                        Image(systemName: m.symbol).frame(width: 20)
                        Text(m.title)
                        Spacer()
                        Button { move(i, -1) } label: { Image(systemName: "chevron.up") }.buttonStyle(.borderless).disabled(i == 0).help("Move left")
                        Button { move(i, 1) } label: { Image(systemName: "chevron.down") }.buttonStyle(.borderless).disabled(i == on.count - 1).help("Move right")
                        Button { var l = on; l.remove(at: i); set(l) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).help("Remove")
                    }
                }
            }
            let off = TopBarModule.allCases.filter { !on.contains($0.rawValue) }
            HStack {
                if !off.isEmpty {
                    Menu("Add a module") {
                        ForEach(off) { m in Button { var l = on; l.insert(m.rawValue, at: max(0, l.count - 1)); set(l) } label: { Label(m.title, systemImage: m.symbol) } }
                    }
                    .fixedSize()
                }
                if target.isEmpty {
                    Button("Reset") { prefs.topBarModules = TopBarModule.standard.map(\.rawValue) }
                } else if prefs.topBarProfiles[target] != nil {
                    Button("Use the default set for this app") { prefs.topBarProfiles[target] = nil }
                }
            }
            if !prefs.topBarPinned.isEmpty {
                Text("Pinned app icons: " + prefs.topBarPinned.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                Button("Unpin all") { prefs.topBarPinned = [] }.buttonStyle(.link)
            }
        }
    }

    private func move(_ i: Int, _ d: Int) {
        var l = list
        let j = i + d
        guard l.indices.contains(j) else { return }
        l.swapAt(i, j)
        set(l)
    }
}
