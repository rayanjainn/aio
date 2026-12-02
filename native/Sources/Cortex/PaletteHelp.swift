import SwiftUI

/// Everything ⌘K can do, in one list: the chips under the search field and the `help` page both come from here.
struct PaletteCapability: Identifiable, Equatable {
    let id: String
    let label: String
    let symbol: String
    /// What gets typed when you pick it (a prefix, or a full example for things with no prefix).
    let insert: String
    let detail: String
    /// Shown as a chip in the empty palette.
    var chip = true

    static let all: [PaletteCapability] = [
        .init(id: "ai", label: "AI", symbol: "sparkles", insert: "ai ", detail: "Summarise, fix grammar, explain or reply to what you copied"),
        .init(id: "ask", label: "Ask", symbol: "bubble.left.and.text.bubble.right", insert: "? ", detail: "Ask AI anything:  ? how do I undo a git commit"),
        .init(id: "gh", label: "GitHub", symbol: "arrow.triangle.pull", insert: "gh ", detail: "Your PRs, reviews and notifications; gh <words> searches them"),
        .init(id: "clip", label: "Clipboard", symbol: "doc.on.clipboard", insert: "clip ", detail: "Everything you copied, searchable"),
        .init(id: "tab", label: "Tabs", symbol: "safari", insert: "tab ", detail: "Every open tab in Safari, Chrome, Arc, Brave, Edge"),
        .init(id: "win", label: "Windows", symbol: "macwindow.on.rectangle", insert: "win ", detail: "Every window of every app, on every Space"),
        .init(id: "calc", label: "Maths", symbol: "function", insert: "12% of 80", detail: "Maths, units and currency:  5 km to mi · 100 usd to eur", chip: false),
        .init(id: "emoji", label: "Emoji", symbol: "face.smiling", insert: ":", detail: "Type  :fire  to find and copy an emoji"),
        .init(id: "tr", label: "Translate", symbol: "character.bubble", insert: "tr es ", detail: "tr <language> <text>:  tr fr where is the station"),
        .init(id: "event", label: "Event", symbol: "calendar.badge.plus", insert: "event ", detail: "event lunch with Sam tomorrow 1pm"),
        .init(id: "remind", label: "Remind", symbol: "checklist", insert: "remind ", detail: "remind call mom at 6pm"),
        .init(id: "cal", label: "Today", symbol: "calendar", insert: "cal", detail: "Today's schedule, with Join buttons for calls"),
        .init(id: "note", label: "Note", symbol: "square.and.pencil", insert: "note ", detail: "Jot something down"),
        .init(id: "snip", label: "Snippets", symbol: "text.quote", insert: "snip ", detail: "Paste saved text; {ask:Name} fields ask before pasting"),
        .init(id: "pin", label: "Pins", symbol: "pin", insert: "pin ", detail: "Keep bits of the clipboard one command away"),
        .init(id: "menu", label: "Menus", symbol: "filemenu.and.selection", insert: "menu ", detail: "Search the menu bar of the app you're in"),
        .init(id: "kill", label: "Quit", symbol: "xmark.octagon", insert: "kill ", detail: "Quit or force-quit an app"),
        .init(id: "port", label: "Ports", symbol: "network", insert: "port ", detail: "What's listening on a port, and stop it"),
        .init(id: "define", label: "Define", symbol: "character.book.closed", insert: "define ", detail: "Dictionary lookup"),
        .init(id: "shell", label: "Shell", symbol: "terminal", insert: "> ", detail: "Run a command in Terminal"),
        .init(id: "layout", label: "Layouts", symbol: "rectangle.3.group", insert: "layout ", detail: "Save and restore window arrangements"),
        .init(id: "space", label: "Spaces", symbol: "square.stack.3d.up", insert: "space ", detail: "Save your whole setup and switch back any time"),
        .init(id: "mem", label: "Memory", symbol: "clock.arrow.circlepath", insert: "mem ", detail: "Search what you've seen on screen (if Screen Memory is on)"),
        .init(id: "widget", label: "Widgets", symbol: "square.grid.2x2", insert: "widget ", detail: "Add a desktop widget"),
        .init(id: "dock", label: "Dock", symbol: "dock.rectangle", insert: "dock ", detail: "Dock presets and settings"),
    ]

    static var chips: [PaletteCapability] { all.filter(\.chip) }

    /// The `help` page: one row per capability; picking one types its prefix.
    static func helpRows(filter: String) -> [PaletteRow] {
        let f = filter.lowercased()
        return all.filter { f.isEmpty || $0.label.lowercased().contains(f) || $0.detail.lowercased().contains(f) }.map {
            PaletteRow(id: "help:\($0.id)", title: $0.label, subtitle: $0.detail, symbol: $0.symbol, iconPath: nil,
                       tag: $0.insert.trimmingCharacters(in: .whitespaces), kind: .command("query:" + $0.insert), section: "What ⌘K can do")
        }
    }
}

/// A row of chips under the search field while nothing is typed: what you can do, one click (or ⇥) away.
struct CapabilityChips: View {
    let onPick: (PaletteCapability) -> Void
    @State private var hovered: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(PaletteCapability.chips) { c in
                    Button { onPick(c) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: c.symbol).font(.system(size: 10.5, weight: .semibold))
                            Text(c.label).font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(.white.opacity(hovered == c.id ? 0.98 : 0.72))
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(Capsule().fill(Color.white.opacity(hovered == c.id ? 0.16 : 0.07)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(hovered == c.id ? 0.22 : 0.10), lineWidth: 0.5))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovered = h ? c.id : (hovered == c.id ? nil : hovered) } }
                    .help(c.detail)
                }
                Button { onPick(PaletteCapability(id: "help", label: "All", symbol: "", insert: "help", detail: "")) } label: {
                    Text("All ›").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                        .padding(.horizontal, 8).frame(height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Everything ⌘K can do (type  help)")
            }
            .padding(.horizontal, 18)
        }
        .frame(height: PaletteModel.chipsHeight)
    }
}
