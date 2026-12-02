import XCTest
import AppKit
import Carbon.HIToolbox
@testable import Cortex

final class CalculatorTests: XCTestCase {
    func testBasicArithmetic() {
        XCTAssertEqual(Calculator.evaluate("12*(3+4)"), "84")
        XCTAssertEqual(Calculator.evaluate("2^10"), "1024")
        XCTAssertEqual(Calculator.evaluate("10/4"), "2.5")
        XCTAssertEqual(Calculator.evaluate("-3 + 5"), "2")
        XCTAssertEqual(Calculator.evaluate("sqrt(81)"), "9")
        XCTAssertEqual(Calculator.evaluate("1,000 + 1"), "1001")
    }

    func testRejectsNonMath() {
        XCTAssertNil(Calculator.evaluate("safari"))
        XCTAssertNil(Calculator.evaluate("42"))          // a bare number isn't an expression
        XCTAssertNil(Calculator.evaluate("1/0"))
        XCTAssertNil(Calculator.evaluate("(1+"))
        XCTAssertNil(Calculator.evaluate("2 + abc"))
    }
}

final class ConverterTests: XCTestCase {
    func testLengthMassTemperature() {
        XCTAssertEqual(UnitConverter.convert("10 km to mi")?.value, "6.21371 mi")
        XCTAssertEqual(UnitConverter.convert("32f in c")?.value, "0 °C")
        XCTAssertEqual(UnitConverter.convert("1 kg to lb")?.value, "2.20462 lb")
        XCTAssertEqual(UnitConverter.convert("1 gb to mb")?.value, "1024 MB")
    }

    func testRejectsMismatchedUnits() {
        XCTAssertNil(UnitConverter.convert("5 kg to km"))
        XCTAssertNil(UnitConverter.convert("hello"))
    }

    func testCurrencyParsing() {
        let c = CurrencyService.parse("100 usd to inr")
        XCTAssertEqual(c?.amount, 100)
        XCTAssertEqual(c?.from, "USD")
        XCTAssertEqual(c?.to, "INR")
        XCTAssertNil(CurrencyService.parse("100 to inr"))
    }

    func testEmojiSearch() {
        XCTAssertEqual(EmojiSearch.search("fire").first?.c, "🔥")
        XCTAssertTrue(EmojiSearch.search("zzzzzz").isEmpty)
    }
}

final class ShortcutTests: XCTestCase {
    func testParsesAccelerators() {
        let k = Accelerator.parse("Control+Alt+KeyU")
        XCTAssertEqual(k?.key, UInt32(kVK_ANSI_U))
        XCTAssertEqual(k?.modifiers, UInt32(controlKey) | UInt32(optionKey))
        XCTAssertEqual(Accelerator.parse("CommandOrControl+K")?.modifiers, UInt32(cmdKey))
        XCTAssertEqual(Accelerator.parse("Alt+Tab")?.key, UInt32(kVK_Tab))
        XCTAssertEqual(Accelerator.parse("Control+Alt+ArrowLeft")?.key, UInt32(kVK_LeftArrow))
        XCTAssertNil(Accelerator.parse("Control+Alt+Nonsense"))
    }

    func testDisplayText() {
        XCTAssertEqual(Accelerator.display("Control+Alt+KeyK"), "⌃⌥K")
        XCTAssertEqual(Accelerator.display("CommandOrControl+Shift+KeyP"), "⌘⇧P")
        XCTAssertEqual(Accelerator.display(""), "Not set")
    }

    func testEveryDefaultShortcutParses() {
        for entry in ShortcutTable.all where !entry.accel.isEmpty {
            XCTAssertNotNil(Accelerator.parse(entry.accel), "\(entry.id): \(entry.accel)")
        }
    }

    func testNoTwoDefaultsCollide() {
        var seen: [String: String] = [:]
        for entry in ShortcutTable.all where !entry.accel.isEmpty {
            if let other = seen[entry.accel] { XCTFail("\(entry.id) and \(other) share \(entry.accel)") }
            seen[entry.accel] = entry.id
        }
    }
}

final class WindowGeometryTests: XCTestCase {
    private let area = CGRect(x: 0, y: 25, width: 1600, height: 900)
    private let current = CGRect(x: 100, y: 100, width: 800, height: 600)

    func testHalvesAndThirds() {
        XCTAssertEqual(WindowManager.rect(for: "left", in: area, current: current), CGRect(x: 0, y: 25, width: 800, height: 900))
        XCTAssertEqual(WindowManager.rect(for: "right", in: area, current: current), CGRect(x: 800, y: 25, width: 800, height: 900))
        XCTAssertEqual(WindowManager.rect(for: "topLeft", in: area, current: current), CGRect(x: 0, y: 25, width: 800, height: 450))
        XCTAssertEqual(WindowManager.rect(for: "bottomRight", in: area, current: current), CGRect(x: 800, y: 475, width: 800, height: 450))
        XCTAssertEqual(WindowManager.rect(for: "centerThird", in: area, current: current)?.width ?? 0, 1600.0 / 3, accuracy: 0.001)
        XCTAssertEqual(WindowManager.rect(for: "max", in: area, current: current), area)
    }

    func testCenterKeepsSizeAndAlmostMaxInsets() {
        let c = WindowManager.rect(for: "center", in: area, current: current)
        XCTAssertEqual(c?.size, current.size)
        XCTAssertEqual(c?.midX ?? 0, area.midX, accuracy: 0.001)
        XCTAssertEqual(WindowManager.rect(for: "almostMax", in: area, current: current)?.width ?? 0, 1440, accuracy: 0.001)
        XCTAssertNil(WindowManager.rect(for: "bogus", in: area, current: current))
    }

    func testPressingAHalfAgainCycles() {
        XCTAssertEqual(WindowManager.cycleFraction(0), 0.5)
        XCTAssertEqual(WindowManager.cycleFraction(1), 2.0 / 3.0, accuracy: 0.0001)
        XCTAssertEqual(WindowManager.cycleFraction(2), 1.0 / 3.0, accuracy: 0.0001)
        XCTAssertEqual(WindowManager.cycleFraction(3), 0.5)
        let twoThirdsRight = WindowManager.rect(for: "right", in: area, current: current, fraction: 2.0 / 3.0)!
        XCTAssertEqual(twoThirdsRight.maxX, area.maxX, accuracy: 0.001)
        XCTAssertEqual(twoThirdsRight.width, 1600 * 2.0 / 3.0, accuracy: 0.001)
        let thirdBottom = WindowManager.rect(for: "bottom", in: area, current: current, fraction: 1.0 / 3.0)!
        XCTAssertEqual(thirdBottom.maxY, area.maxY, accuracy: 0.001)
    }

    func testDragZones() {
        let screens = [(frame: CGRect(x: 0, y: 0, width: 1600, height: 1000), visible: CGRect(x: 0, y: 25, width: 1600, height: 975))]
        XCTAssertEqual(WindowSnapDrag.zone(for: CGPoint(x: 0, y: 500), screens: screens), "left")
        XCTAssertEqual(WindowSnapDrag.zone(for: CGPoint(x: 1599, y: 500), screens: screens), "right")
        XCTAssertEqual(WindowSnapDrag.zone(for: CGPoint(x: 800, y: 0), screens: screens), "max")
        XCTAssertEqual(WindowSnapDrag.zone(for: CGPoint(x: 0, y: 40), screens: screens), "topLeft")
        XCTAssertEqual(WindowSnapDrag.zone(for: CGPoint(x: 1599, y: 990), screens: screens), "bottomRight")
        XCTAssertEqual(WindowSnapDrag.zone(for: CGPoint(x: 20, y: 0), screens: screens), "topLeft")
        XCTAssertNil(WindowSnapDrag.zone(for: CGPoint(x: 800, y: 500), screens: screens))
        XCTAssertNil(WindowSnapDrag.zone(for: CGPoint(x: 800, y: 999), screens: screens))
    }
}

final class GitHubQueryTests: XCTestCase {
    func testRepoNames() {
        XCTAssertTrue(GitHubIndex.isRepoName("rayanjainn/aio"))
        XCTAssertTrue(GitHubIndex.isRepoName("apple/swift-nio"))
        XCTAssertTrue(GitHubIndex.isRepoName("a.b/c_d"))
        XCTAssertFalse(GitHubIndex.isRepoName("aio"))
        XCTAssertFalse(GitHubIndex.isRepoName("a/b/c"))
        XCTAssertFalse(GitHubIndex.isRepoName("/aio"))
        XCTAssertFalse(GitHubIndex.isRepoName("some words/x"))
    }

    func testEncodingKeepsQualifiersSafe() {
        XCTAssertEqual(GitHubIndex.enc("is:pr c++ a&b"), "is:pr%20c%2B%2B%20a%26b")
    }

    @MainActor func testGitHubPrefixes() {
        XCTAssertTrue(PaletteModel.isGitHubQuery("gh"))
        XCTAssertTrue(PaletteModel.isGitHubQuery("gh repo x"))
        XCTAssertTrue(PaletteModel.isGitHubQuery("github"))
        XCTAssertFalse(PaletteModel.isGitHubQuery("ghost"))
    }
}

final class WidgetGridTests: XCTestCase {
    let area = CGRect(x: 0, y: 0, width: 1440, height: 875)

    func testSnapsTopLeftToGrid() {
        let r = WidgetGrid.snap(CGRect(x: 130, y: 500, width: 170, height: 170), in: area, avoiding: [])
        XCTAssertEqual(r.minX, 24 + 93, accuracy: 0.01)
        XCTAssertEqual((area.maxY - 24 - r.maxY).truncatingRemainder(dividingBy: 93), 0, accuracy: 0.01)
    }

    func testStaysOnScreenAndAvoidsOthers() {
        let off = WidgetGrid.snap(CGRect(x: 1400, y: -50, width: 356, height: 170), in: area, avoiding: [])
        XCTAssertTrue(area.insetBy(dx: 23, dy: 23).contains(off))
        let taken = WidgetGrid.snap(CGRect(x: 24, y: 681, width: 170, height: 170), in: area, avoiding: [])
        let next = WidgetGrid.snap(taken, in: area, avoiding: [taken])
        XCTAssertFalse(next.insetBy(dx: 2, dy: 2).intersects(taken))
    }

    func testResizePicksNearestSize() {
        XCTAssertEqual(WidgetResizeHandle.nearest(to: CGSize(width: 340, height: 180)), .medium)
        XCTAssertEqual(WidgetResizeHandle.nearest(to: CGSize(width: 360, height: 330)), .large)
        XCTAssertEqual(WidgetResizeHandle.nearest(to: CGSize(width: 150, height: 160)), .small)
    }
}

final class DockResizeTests: XCTestCase {
    func testDragMapsToClampedSize() {
        XCTAssertEqual(DockResizeHandle.size(from: 44, drag: 0), 44)
        XCTAssertEqual(DockResizeHandle.size(from: 44, drag: 40), 64)
        XCTAssertEqual(DockResizeHandle.size(from: 44, drag: -100), 28)
        XCTAssertEqual(DockResizeHandle.size(from: 80, drag: 200), 96)
    }
}

final class ClockFormatTests: XCTestCase {
    func testMinutesAndHours() {
        XCTAssertEqual(clock(0), "0:00")
        XCTAssertEqual(clock(187), "3:07")
        XCTAssertEqual(clock(3599), "59:59")
        XCTAssertEqual(clock(5521), "1:32:01")
        XCTAssertEqual(clock(11523), "3:12:03")
        XCTAssertEqual(clock(-5), "0:00")
        XCTAssertEqual(clock(.nan), "0:00")
    }
}

final class UpdateTests: XCTestCase {
    func testVersionComparison() {
        XCTAssertTrue(UpdateChecker.isNewer("v0.3.0-native.5", than: "v0.3.0-native.4"))
        XCTAssertFalse(UpdateChecker.isNewer("v0.3.0-native.4", than: "v0.3.0-native.4"))
        XCTAssertTrue(UpdateChecker.isNewer("v0.4.0", than: "v0.3.9"))
        XCTAssertFalse(UpdateChecker.isNewer("0.2.1", than: "v0.3.0-native.1"))
        XCTAssertTrue(UpdateChecker.isNewer("v0.4.0", than: "v0.3.9"))
        XCTAssertTrue(UpdateChecker.isNewer("v0.3.10", than: "v0.3.9"))
        XCTAssertFalse(UpdateChecker.isNewer("v0.3.0-native.8", than: "v0.3.9"))
    }
}

@MainActor
final class LyricsTests: XCTestCase {
    func testParsesTimedLines() {
        let lines = LyricsService.parse("[00:12.50] Hello\n[01:02.00] World\nnot a lyric\n[00:30.00]")
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0].time, 12.5, accuracy: 0.001)
        XCTAssertEqual(lines[0].text, "Hello")
        XCTAssertEqual(lines[1].text, "")       // [00:30.00] has no words
        XCTAssertEqual(lines[2].text, "World")
        XCTAssertEqual(lines.map(\.time), lines.map(\.time).sorted())
    }

    func testRepeatedStampsAndIndex() {
        let lines = LyricsService.parse("[00:10.00][00:40.00]Chorus\n[00:20.00]Verse")
        XCTAssertEqual(lines.map(\.text), ["Chorus", "Verse", "Chorus"])
        XCTAssertNil(LyricsService.index(in: lines, at: 5))
        XCTAssertEqual(LyricsService.index(in: lines, at: 10), 0)
        XCTAssertEqual(LyricsService.index(in: lines, at: 25), 1)
        XCTAssertEqual(LyricsService.index(in: lines, at: 400), 2)
        XCTAssertNil(LyricsService.index(in: [], at: 3))
    }

    func testArtworkPaletteKeepsTextReadable() {
        let image = NSImage(size: NSSize(width: 30, height: 30))
        image.lockFocus()
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 30, height: 30).fill()
        image.unlockFocus()
        let grid = ArtworkPalette.grid(image)
        XCTAssertEqual(grid.count, 9)
        for c in grid {
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            XCTAssertLessThanOrEqual(b, 0.63)      // white artwork is toned down behind white text
        }
    }
}

@MainActor
final class CalendarLinkTests: XCTestCase {
    func testFindsMeetingLinks() {
        XCTAssertEqual(CalendarService.joinURL(in: [nil, "Join: https://meet.google.com/abc-defg-hij now"])?.host, "meet.google.com")
        XCTAssertEqual(CalendarService.joinURL(in: ["https://acme.zoom.us/j/123?pwd=x"])?.host, "acme.zoom.us")
        XCTAssertNil(CalendarService.joinURL(in: ["Room 4B", "bring snacks"]))
    }
}

final class PrettyModelTests: XCTestCase {
    func testClaudeModelNames() {
        XCTAssertEqual(CodingUsageService.prettyModel("claude-sonnet-4-5-20250929"), "Sonnet 4.5")
        XCTAssertEqual(CodingUsageService.prettyModel("gpt-5-codex"), "gpt-5-codex")
        XCTAssertEqual(tokenString(1_250_000), "1.2M")
        XCTAssertEqual(tokenString(950), "950")
    }
}

@MainActor
final class PaletteCurationTests: XCTestCase {
    private func result(_ plugin: String, _ title: String, url: String? = nil) -> EngineResult {
        EngineResult(id: UUID().uuidString, pluginId: plugin, sourceType: "unknown", title: title, subtitle: nil, content: nil,
                     path: nil, url: url, score: 1, action: "open", metadata: nil)
    }

    func testEmptyQueryShowsAppsNotCommitsOrFileURLs() {
        let input = [result("git", "a1b2 — fix"), result("browser", "x", url: "file:///tmp/a.svg"), result("apps", "Safari"), result("commands", "Sleep")]
        let out = PaletteModel.curate(input, forEmptyQuery: true)
        XCTAssertEqual(out.map(\.title), ["Safari", "Sleep"])
    }

    func testCurationDropsDuplicatesAndMissingFiles() {
        func file(_ path: String) -> EngineResult {
            EngineResult(id: UUID().uuidString, pluginId: "files", sourceType: "file", title: "browser.rs", subtitle: nil, content: nil,
                         path: path, url: nil, score: 1, action: "open", metadata: nil)
        }
        let input = [file("/Users/a/projects/x/browser.rs"), file("/Users/a/Projects/x/browser.rs"), file("/Users/a/old/browser.rs"), file("/Users/a/gone/browser.rs")]
        let out = PaletteModel.curate(input, forEmptyQuery: false, fileExists: { $0 != "/Users/a/gone/browser.rs" })
        XCTAssertEqual(out.map { $0.path ?? "" }, ["/Users/a/projects/x/browser.rs", "/Users/a/old/browser.rs"])
    }

    func testIrrelevantClipboardRowsAreDropped() {
        let input = [result("apps", "Safari"), result("clipboard", "mkdir -p ~/photo_tracker"), result("clipboard", "open safari docs"),
                     result("apps", "Visual Studio Code"), result("shell", "ls")]
        XCTAssertEqual(PaletteModel.curate(input, forEmptyQuery: false, query: "safari").map(\.title), ["Safari", "open safari docs"])
        XCTAssertEqual(PaletteModel.curate(input, forEmptyQuery: false, query: "vsc").map(\.title), ["Visual Studio Code"])
        XCTAssertTrue(PaletteModel.isSubsequence("sfr", of: "safari"))
        XCTAssertFalse(PaletteModel.isSubsequence("xyz", of: "safari"))
    }

    func testClipboardIsCappedAndAppsComeFirst() {
        let clips = (0..<8).map { result("clipboard", "note \($0)") }
        let out = PaletteModel.curate(clips + [result("apps", "Notes")], forEmptyQuery: false, query: "note")
        XCTAssertEqual(out.first?.title, "Notes")
        XCTAssertEqual(out.filter { $0.pluginId == "clipboard" }.count, 3)
    }

    func testBrowserTabScriptAndParsing() {
        let script = BrowserTabs.script(bundle: "com.brave.Browser", safari: false)
        XCTAssertTrue(script.contains("application id \"com.brave.Browser\""))
        XCTAssertTrue(script.contains("character id 9"))
        XCTAssertFalse(script.contains("& tab &"))          // `tab` is the browser's tab class inside tell
        let tabs = BrowserTabs.parse("1\t1\tInbox\thttps://mail.example\n1\t2\tDocs\thttps://docs.example\nbad line\n", bundle: "b")
        XCTAssertEqual(tabs.map(\.title), ["Inbox", "Docs"])
        XCTAssertEqual(tabs.last?.index, 2)
    }

    func testQuickAddParsesTitleAndTime() {
        let p = QuickAdd.parse("lunch with Sam tomorrow at 1pm")
        XCTAssertEqual(p.title, "Lunch with Sam")
        XCTAssertTrue(p.hasTime)
        XCTAssertNotNil(p.date)
        if let d = p.date { XCTAssertEqual(Calendar.current.component(.hour, from: d), 13) }
        let plain = QuickAdd.parse("buy milk")
        XCTAssertEqual(plain.title, "Buy milk")
        XCTAssertNil(plain.date)
    }

    func testDockBadgeDisplay() {
        XCTAssertEqual(DockBadge.display("3"), "3")
        XCTAssertEqual(DockBadge.display("250"), "99+")
        XCTAssertNil(DockBadge.display("0"))
        XCTAssertNil(DockBadge.display("  "))
        XCTAssertEqual(DockBadge.display("!"), "!")
        XCTAssertEqual(DockBadge.display("com.apple.something"), "")
    }

    func testSnippetPlaceholders() {
        let out = SnippetExpander.expand("Hi {clipboard} on {day}, id {uuid}", clipboard: "Sam")
        XCTAssertTrue(out.hasPrefix("Hi Sam on "))
        XCTAssertFalse(out.contains("{"))
    }

    func testBrowserTabMatchingAndIds() {
        let tabs = [BrowserTab(bundle: "b", window: 1, index: 2, title: "SwiftUI docs", url: "https://developer.apple.com"),
                    BrowserTab(bundle: "b", window: 1, index: 3, title: "News", url: "https://example.com")]
        XCTAssertEqual(BrowserTabs.matching(tabs, "swiftui apple").count, 1)
        XCTAssertEqual(BrowserTabs.matching(tabs, "").count, 2)
        XCTAssertEqual(BrowserTabs.parse("tab:com.brave.Browser|2|5")?.index, 5)
        XCTAssertNil(BrowserTabs.parse("nope"))
    }

    func testShelfRulesCopyMatchingFiles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("shelf-\(UUID().uuidString)")
        let src = root.appendingPathComponent("in")
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        let png = src.appendingPathComponent("a.png"), txt = src.appendingPathComponent("b.txt")
        try Data("x".utf8).write(to: png); try Data("y".utf8).write(to: txt)
        let dest = root.appendingPathComponent("pics").path
        let n = ShelfStore.route([png, txt], rules: "png, jpg -> \(dest)\nnot a rule")
        XCTAssertEqual(n, 1)
        XCTAssertTrue(fm.fileExists(atPath: dest + "/a.png"))
        XCTAssertFalse(fm.fileExists(atPath: dest + "/b.txt"))
        try? fm.removeItem(at: root)
    }

    func testDevToolsEpochBase64AndHash() {
        let epoch = DevTools.results(for: "1700000000")
        XCTAssertEqual(epoch.count, 1)
        XCTAssertTrue(epoch[0].value.hasPrefix("2023-11-14"))
        XCTAssertTrue(DevTools.results(for: "b64 hello").contains { $0.value == "aGVsbG8=" })
        XCTAssertTrue(DevTools.results(for: "b64 aGVsbG8=").contains { $0.value == "hello" })
        XCTAssertEqual(DevTools.results(for: "sha256 abc").first?.value, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(DevTools.results(for: "md5 abc").first?.value, "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertTrue(DevTools.results(for: "hello world").isEmpty)
    }

    func testSnippetFormDetection() {
        XCTAssertTrue(SnippetForm.needsInput("Hi {ask:Name}"))
        XCTAssertFalse(SnippetForm.needsInput("Hi {date}"))
    }

    func testAISettingsReadsOlderFiles() throws {
        let old = #"{"provider":"openai","baseURL":"https://x/v1","model":"m","apiKey":"k"}"#
        let s = try JSONDecoder().decode(AISettings.self, from: Data(old.utf8))
        XCTAssertEqual(s.provider, "openai")
        XCTAssertEqual(s.cloudKey, "")
        XCTAssertEqual(s.cloudModel, "gpt-oss:120b")
    }

    func testShortcutDefaultsIncludeNewCommands() {
        let ids = Set(ShortcutTable.all.map(\.id))
        XCTAssertTrue(ids.isSuperset(of: ["act", "clip.plain", "dictate"]))
    }

    func testGroupingKeepsFirstAppearanceOrder() {
        let rows = ["Files", "Applications", "Files", "Git"].enumerated().map { i, s in
            PaletteRow(id: "\(i)", title: "t\(i)", subtitle: "", symbol: "doc", iconPath: nil, tag: "", kind: .copy("x"), section: s)
        }
        XCTAssertEqual(PaletteModel.grouped(rows).map(\.section), ["Files", "Files", "Applications", "Git"])
    }

    func testURLNormalisation() {
        XCTAssertEqual(PaletteModel.normalizedURL("example.com"), "https://example.com")
        XCTAssertEqual(PaletteModel.normalizedURL("http://a.b/c"), "http://a.b/c")
        XCTAssertNil(PaletteModel.normalizedURL("notaurl"))
    }
}

final class LauncherWidgetLayoutTests: XCTestCase {
    func testMoveBetweenColumns() {
        let l = LauncherWidgetLayout.standard.moving("weather", toRight: true)
        XCTAssertEqual(l.left, ["date", "music", "month"])
        XCTAssertEqual(l.right, ["weather"])
        let back = l.moving("weather", toRight: false, before: "date")
        XCTAssertEqual(back.left, ["weather", "date", "music", "month"])
        XCTAssertEqual(back.right, [])
    }

    func testReorderAndNudge() {
        let l = LauncherWidgetLayout.standard.moving("month", toRight: false, before: "music")
        XCTAssertEqual(l.left, ["date", "month", "music", "weather"])
        XCTAssertEqual(l.nudging("date", by: -1), l)                    // already first
        XCTAssertEqual(l.nudging("date", by: 1).left, ["month", "date", "music", "weather"])
    }

    func testHideShowAndNormalize() {
        let h = LauncherWidgetLayout.standard.hiding("music")
        XCTAssertEqual(h.hidden, ["music"])
        XCTAssertEqual(h.moving("music", toRight: true).right, ["music"])
        let messy = LauncherWidgetLayout(left: ["date", "date", "bogus"], right: ["date", "month"])
        XCTAssertEqual(messy.normalized(), LauncherWidgetLayout(left: ["date"], right: ["month"]))
        XCTAssertEqual(LauncherWidgetLayout.standard.moving("bogus", toRight: true), .standard)
    }
}
