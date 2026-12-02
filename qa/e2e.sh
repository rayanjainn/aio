#!/bin/bash
# AIO end-to-end check: drives the real app on this Mac, measures how fast each part reacts, takes screenshots and
# short clips, collects the logs, and zips it all to your Desktop. Runs in about 4 minutes. Hands off the keyboard and
# mouse while it runs. Written for the bash that ships with macOS (3.2).
#
#   bash e2e.sh                 # everything
#   SHOTS=0 VIDEO=0 bash e2e.sh # no screenshots or clips (only numbers and logs)
#   HIDE=0 bash e2e.sh          # don't hide your other apps first
#   ONLY="act snap" bash e2e.sh # only some parts: palette act snap drag switcher island launcher music dock more perf
#   MAXMB=30 bash e2e.sh        # size limit for the zip (default 28 MB): clips, then screenshots are trimmed to fit
#
# What it collects: test results and timings, AIO's own logs (~/.cortex/logs), AIO's settings with any key, token
# or password values blanked, AIO crash reports, CPU/memory samples and call-stack samples of AIO. It never collects
# your clipboard history, shelf, snippets, screen memory or browser data. Screenshots and clips show the whole screen,
# which is why it hides your other apps first; run it in a clean account (like the recording one) to be sure.
set -u
SHOTS="${SHOTS:-1}"; VIDEO="${VIDEO:-1}"; HIDE="${HIDE:-1}"; ONLY="${ONLY:-}"; MAXMB="${MAXMB:-28}"
STAMP=$(date +%Y%m%d-%H%M%S)
OUT="${TMPDIR:-/tmp}/aio-e2e-$STAMP"; mkdir -p "$OUT/shots" "$OUT/clips" "$OUT/samples" "$OUT/logs"
RAW="${TMPDIR:-/tmp}/aio-e2e-raw-$STAMP"; mkdir -p "$RAW"
RES="$OUT/results.tsv"; printf 'test\tstatus\tms\tdetail\n' > "$RES"
H="$OUT/h.js"; LABEL="$OUT/.label"; echo "start" > "$LABEL"
ZIP="$HOME/Desktop/aio-e2e-$STAMP.zip"

say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
note() { printf '  %s\n' "$*"; }
want() { [ -z "$ONLY" ] && return 0; case " $ONLY " in *" $1 "*) return 0;; esac; return 1; }
result() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" >> "$RES"; printf '  %-28s %-5s %6s ms  %s\n' "$1" "$2" "$3" "$4"; }
label() { echo "$1" > "$LABEL"; }
# Screenshots: main display only, saved as 1440-px JPEGs (~150 KB). Retina PNGs would be 5-10 MB each.
shot() {
  [ "$SHOTS" = 1 ] || return 0
  screencapture -x -m -t png "$RAW/$1.png" 2>/dev/null || return 0
  sips -s format jpeg -s formatOptions 55 -Z 1440 "$RAW/$1.png" --out "$OUT/shots/$1.jpg" >/dev/null 2>&1
  rm -f "$RAW/$1.png"
}
# Clips: recorded raw (big), shrunk to 960x540 at the end so the recording itself doesn't slow the tests.
clip() { [ "$VIDEO" = 1 ] || return 0; screencapture -x -m -V "$2" "$RAW/$1.mov" >/dev/null 2>&1 & }
js() { osascript -l JavaScript "$H" "$@" </dev/null 2>>"$OUT/helper-errors.txt"; }
field() { printf '%s' "$1" | /usr/bin/perl -ne 'if (/"'"$2"'":(-?[0-9.]+|"[^"]*")/) { $v=$1; $v =~ s/"//g; print $v }'; }
key() { js key "$@" >/dev/null; }

# ---------------------------------------------------------------------------------------------------------------
# The helper: JavaScript for Automation, so it can read window lists, the clipboard and post keys/mouse events
# without installing anything.
cat > "$H" <<'JS'
ObjC.import('CoreGraphics'); ObjC.import('AppKit'); ObjC.import('Foundation');
var app = Application.currentApplication(); app.includeStandardAdditions = true;
var SE = Application('System Events');
var MODS = { cmd: 1048576, ctrl: 262144, alt: 524288, shift: 131072 };
var MODNAMES = { cmd: 'command down', ctrl: 'control down', alt: 'option down', shift: 'shift down' };
function now() { return Date.now(); }
function aioWindows() {
  var raw = ObjC.castRefToObject($.CGWindowListCopyWindowInfo(1 /* on screen only */, 0));
  var list = ObjC.deepUnwrap(raw) || [], out = [];
  for (var i = 0; i < list.length; i++) {
    var w = list[i], o = w.kCGWindowOwnerName;
    if (o !== 'AIO' && o !== 'Cortex') continue;
    var b = w.kCGWindowBounds;
    out.push({ id: w.kCGWindowNumber, layer: w.kCGWindowLayer, alpha: Math.round((w.kCGWindowAlpha || 0) * 100) / 100,
               x: Math.round(b.X), y: Math.round(b.Y), w: Math.round(b.Width), h: Math.round(b.Height) });
  }
  return out;
}
function sig(ws) { return ws.map(function (w) { return w.id + ':' + w.x + ',' + w.y + ',' + w.w + 'x' + w.h + '@' + w.alpha; }).sort().join('|'); }
function press(code, mods) {
  var using = (mods || '').split(',').filter(function (m) { return MODNAMES[m]; }).map(function (m) { return MODNAMES[m]; });
  if (using.length) SE.keyCode(code, { using: using }); else SE.keyCode(code);
}
function cgKey(code, down, flags) {
  var e = $.CGEventCreateKeyboardEvent(null, code, down); $.CGEventSetFlags(e, flags); $.CGEventPost(0, e);
}
function mouse(type, x, y) { var e = $.CGEventCreateMouseEvent(null, type, $.CGPointMake(x, y), 0); $.CGEventPost(0, e); }
// Waits until AIO's windows change, then until they hold still for `still` ms. Returns when each happened.
function waitChange(before, timeout, still) {
  var t0 = now(), first = -1, last = before, lastAt = t0, frames = 0;
  while (now() - t0 < timeout) {
    var s = sig(aioWindows());
    if (s !== last) { if (first < 0) first = now() - t0; last = s; lastAt = now(); frames++; }
    else if (first >= 0 && now() - lastAt >= still) break;
    delay(0.008);
  }
  return { appear: first, settled: first < 0 ? -1 : lastAt - t0, frames: frames, windows: aioWindows() };
}
// The front app's document window: the largest standard window (not a tiny helper/panel window).
function frontWindow() {
  try {
    var p = SE.processes.whose({ frontmost: true })[0], ws = p.windows(), best = null, area = -1;
    for (var i = 0; i < ws.length; i++) {
      var w = ws[i], sub = '';
      try { sub = w.subrole(); } catch (e) {}
      if (sub && sub !== 'AXStandardWindow') continue;
      var pos = w.position(), size = w.size(), a = size[0] * size[1];
      if (a > area) { area = a; best = { app: p.name(), x: pos[0], y: pos[1], w: size[0], h: size[1], n: ws.length }; }
    }
    return best || { app: p.name(), x: -1, y: -1, w: -1, h: -1, n: ws.length };
  } catch (e) { return { app: '?', x: -1, y: -1, w: -1, h: -1, err: String(e) }; }
}
function fsig(f) { return f.x + ',' + f.y + ',' + f.w + 'x' + f.h; }
// Main display in points, top-left origin (the same space as window positions). Falls back to Finder's desktop size.
function screenInfo() {
  var out = { screens: [] };
  try {
    var all = $.NSScreen.screens, H = all.objectAtIndex(0).frame.size.height;
    for (var i = 0; i < all.count; i++) {
      var s = all.objectAtIndex(i), f = s.frame, v = s.visibleFrame, top = 0;
      try { top = s.safeAreaInsets.top; } catch (e) {}
      out.screens.push({ x: f.origin.x, y: H - (f.origin.y + f.size.height), w: f.size.width, h: f.size.height,
                         vx: v.origin.x, vy: H - (v.origin.y + v.size.height), vw: v.size.width, vh: v.size.height,
                         scale: s.backingScaleFactor, notch: top });
    }
  } catch (e) { out.err = String(e); }
  var m = out.screens[0];
  if (!m || !(m.w > 0)) {
    var b = Application('Finder').desktop.window.bounds();
    m = { x: 0, y: 0, w: b.width || b[2], h: b.height || b[3], vx: 0, vy: 25, vw: b.width || b[2], vh: (b.height || b[3]) - 25, scale: 0, notch: 0 };
    out.screens = [m]; out.fallback = true;
  }
  out.w = m.w; out.h = m.h; out.vx = m.vx; out.vy = m.vy; out.vw = m.vw; out.vh = m.vh; out.scale = m.scale; out.notch = m.notch;
  out.count = out.screens.length;
  return out;
}
// The AIO Dock: the widest AIO window touching the bottom (or a side) of the main display.
function dockRect() {
  var sc = screenInfo(), best = null;
  aioWindows().forEach(function (w) {
    var bottom = Math.abs(w.y + w.h - sc.h) < 140 && w.w > 200 && w.h < 260;
    var side = (w.x < 10 || Math.abs(w.x + w.w - sc.w) < 10) && w.h > 200 && w.w < 260;
    if ((bottom || side) && (!best || w.w * w.h > best.w * best.h)) { best = w; best.edge = bottom ? 'bottom' : (w.x < 10 ? 'left' : 'right'); }
  });
  return best || { x: -1, y: -1, w: 0, h: 0, edge: 'none' };
}
function run(argv) {
  var cmd = argv[0];
  if (cmd === 'windows') return JSON.stringify(aioWindows());
  if (cmd === 'screen') return JSON.stringify(screenInfo());
  if (cmd === 'dockrect') return JSON.stringify(dockRect());
  if (cmd === 'rclick') { var rx = +argv[1], ry = +argv[2]; mouse(5, rx, ry); delay(0.2); mouse(3, rx, ry); delay(0.05); mouse(4, rx, ry); return 'ok'; }
  if (cmd === 'click') { var cx = +argv[1], cy = +argv[2]; mouse(5, cx, cy); delay(0.15); mouse(1, cx, cy); delay(0.05); mouse(2, cx, cy); return 'ok'; }
  if (cmd === 'front') return JSON.stringify(frontWindow());
  if (cmd === 'clipcount') return String($.NSPasteboard.generalPasteboard.changeCount);
  if (cmd === 'clipget') { var s = $.NSPasteboard.generalPasteboard.stringForType($.NSPasteboardTypeString); return s.isNil() ? '' : s.js; }
  if (cmd === 'clipset') { var pb = $.NSPasteboard.generalPasteboard; pb.clearContents; pb.setStringForType($(argv[1]), $.NSPasteboardTypeString); return 'ok'; }
  if (cmd === 'key') { press(parseInt(argv[1], 10), argv[2] || ''); return 'ok'; }
  if (cmd === 'type') { SE.keystroke(argv[1]); return 'ok'; }
  if (cmd === 'typeslow') { var t = argv[1], d = parseFloat(argv[2] || '0.06'); for (var i = 0; i < t.length; i++) { SE.keystroke(t[i]); delay(d); } return 'ok'; }
  // keywait CODE MODS TIMEOUT STILL: press a key, report when AIO's windows changed and settled.
  if (cmd === 'keywait') {
    var before = sig(aioWindows()), t0 = now();
    press(parseInt(argv[1], 10), argv[2] || '');
    var r = waitChange(before, parseInt(argv[3] || '2500', 10), parseInt(argv[4] || '180', 10));
    return JSON.stringify(r);   // times include ~20 ms of System Events overhead
  }
  // snapwait CODE MODS: press a window shortcut, report how the front window's frame moved.
  if (cmd === 'snapwait') {
    var b = frontWindow(), last = fsig(b), t0 = now(), first = -1, lastAt = t0, seen = 0;
    press(parseInt(argv[1], 10), argv[2] || '');
    while (now() - t0 < 2500) {
      var f = frontWindow(), s = fsig(f);
      if (s !== last) { if (first < 0) first = now() - t0; last = s; lastAt = now(); seen++; }
      else if (first >= 0 && now() - lastAt >= 250) break;
      delay(0.01);
    }
    var a = frontWindow();
    return JSON.stringify({ first: first, settled: first < 0 ? -1 : lastAt - t0, steps: seen, before: b, after: a });
  }
  // drag X1 Y1 X2 Y2: drag with the left button (slowly, like a hand), then report the front window's frame.
  if (cmd === 'drag') {
    var x1 = +argv[1], y1 = +argv[2], x2 = +argv[3], y2 = +argv[4], n = 30;
    mouse(5, x1, y1); delay(0.15); mouse(1, x1, y1); delay(0.15);
    for (var k = 1; k <= n; k++) { mouse(6, x1 + (x2 - x1) * k / n, y1 + (y2 - y1) * k / n); delay(0.016); }
    delay(0.5); var wins = aioWindows();
    mouse(2, x2, y2); delay(0.9);
    return JSON.stringify({ aioDuring: wins, after: frontWindow() });
  }
  // hover X Y: move the mouse there and report AIO's window change.
  if (cmd === 'hover') {
    var bh = sig(aioWindows()); mouse(5, +argv[1], +argv[2]);
    return JSON.stringify(waitChange(bh, parseInt(argv[3] || '2000', 10), 220));
  }
  if (cmd === 'sweep') { // sweep Y X1 X2: slide the mouse along a line (Dock magnification)
    var y = +argv[1], xa = +argv[2], xb = +argv[3];
    for (var j = 0; j <= 90; j++) { mouse(5, xa + (xb - xa) * j / 90, y); delay(0.016); }
    return 'ok';
  }
  // switcher: hold ⌥, press ⇥ (and again), report when the switcher appeared, screenshot, let go.
  if (cmd === 'switcher') {
    var shotPath = argv[1], sb = sig(aioWindows()), ts = now();
    cgKey(58, true, MODS.alt); delay(0.08);
    cgKey(48, true, MODS.alt); cgKey(48, false, MODS.alt);
    var r1 = waitChange(sb, 2000, 200);
    if (shotPath) app.doShellScript('screencapture -x ' + shotPath);
    cgKey(48, true, MODS.alt); cgKey(48, false, MODS.alt); delay(0.5);
    cgKey(58, false, 0); delay(0.6);
    r1.front = frontWindow(); r1.after = aioWindows(); return JSON.stringify(r1);
  }
  return 'unknown command ' + cmd;
}
JS

# ---------------------------------------------------------------------------------------------------------------
say "AIO end-to-end check → $ZIP"
note "Hands off the keyboard and mouse until it says Done (about 4 minutes)."

AIO_PID=$(pgrep -x AIO || pgrep -x Cortex | head -1)
if [ -z "$AIO_PID" ]; then
  note "AIO is not running; opening it…"; open -a AIO 2>/dev/null || open -a Cortex 2>/dev/null; sleep 6
  AIO_PID=$(pgrep -x AIO || pgrep -x Cortex | head -1)
fi
[ -n "$AIO_PID" ] || { echo "✗ AIO isn't running and couldn't be opened. Install it from aio.raycode.tech first."; exit 1; }
AIO_PID=$(echo "$AIO_PID" | head -1)

if ! osascript -e 'tell application "System Events" to get name of first process' >/dev/null 2>&1; then
  echo "✗ This terminal can't control the Mac yet. System Settings → Privacy & Security → Accessibility: turn on your"
  echo "  terminal app (and allow Automation → System Events when asked). Then quit the terminal, reopen it, run again."
  exit 1
fi
if ! js windows >/dev/null 2>&1; then echo "✗ The JavaScript helper failed:"; cat "$OUT/helper-errors.txt"; exit 1; fi

# ---- background CPU/memory sampler (every 0.5 s, tagged with the current test) ----------------------------------
ENGINE_PID=$(pgrep -x aiod | head -1)
( printf 'time\ttest\taio_cpu\taio_mb\taiod_cpu\taiod_mb\n'
  while kill -0 "$AIO_PID" 2>/dev/null; do
    a=$(ps -o pcpu=,rss= -p "$AIO_PID" 2>/dev/null | awk '{printf "%s\t%d", $1, $2/1024}')
    e=$( [ -n "$ENGINE_PID" ] && ps -o pcpu=,rss= -p "$ENGINE_PID" 2>/dev/null | awk '{printf "%s\t%d", $1, $2/1024}')
    printf '%s\t%s\t%s\t%s\n' "$(date +%H:%M:%S)" "$(cat "$LABEL")" "$a" "${e:-	}"
    sleep 0.5
  done ) > "$OUT/perf.tsv" 2>/dev/null &
SAMPLER=$!
cleanup() { kill "$SAMPLER" 2>/dev/null; }
trap cleanup EXIT

# ---- environment --------------------------------------------------------------------------------------------
if want env || true; then
  say "Environment"
  {
    echo "date: $(date)"
    sw_vers
    echo "model: $(sysctl -n hw.model) cpu: $(sysctl -n machdep.cpu.brand_string 2>/dev/null) mem: $(( $(sysctl -n hw.memsize) / 1073741824 )) GB"
    echo "AIO: $(defaults read /Applications/AIO.app/Contents/Info.plist CFBundleShortVersionString 2>/dev/null || echo '?')  pid=$AIO_PID  aiod pid=${ENGINE_PID:-none}"
    echo "app path: $(ps -o comm= -p "$AIO_PID")"
    echo "screen: $(js screen)"
    echo "appearance: $(defaults read -g AppleInterfaceStyle 2>/dev/null || echo Light)  reduce motion: $(defaults read com.apple.universalaccess reduceMotion 2>/dev/null || echo 0)  reduce transparency: $(defaults read com.apple.universalaccess reduceTransparency 2>/dev/null || echo 0)"
    echo "menu bar autohide: $(defaults read -g _HIHideMenuBar 2>/dev/null || echo 0)  dock autohide: $(defaults read com.apple.dock autohide 2>/dev/null || echo 0)"
    echo "AIO windows at start: $(js windows)"
  } > "$OUT/environment.txt" 2>&1
  cat "$OUT/environment.txt" | sed 's/^/  /'
  open "cortex://run/app.diagnostics.export"; sleep 1.5
fi

# Keep the user's clipboard text so it can be put back at the end.
CLIP_SAVED=$(js clipget); CLIP_SAVED_SET=1

if [ "$HIDE" = 1 ]; then
  note "Hiding other apps for clean screenshots (they stay open; click them in the Dock to bring them back)."
  osascript -e 'tell application "System Events" to set visible of (every process whose visible is true and name is not "AIO" and name is not "Cortex" and name is not "Finder") to false' >/dev/null 2>&1
  osascript -e 'tell application "Finder" to close every window' >/dev/null 2>&1
fi
sleep 1
key 53; sleep 0.4   # Esc anything that is open
shot 00-start

# ---- idle -----------------------------------------------------------------------------------------------------
if want perf; then
  say "Idle (10 s)"; label idle
  sample "$AIO_PID" 4 -file "$OUT/samples/idle.txt" >/dev/null 2>&1 &
  sleep 10
fi

# ---- ⌘K ---------------------------------------------------------------------------------------------------------
if want palette; then
  say "⌘K palette"; label palette-open
  clip palette 6
  r=$(js keywait 40 cmd 2500 200)   # ⌘K
  ap=$(field "$r" appear); st=$(field "$r" settled)
  if [ "${ap:--1}" != "-1" ]; then result "palette.open" PASS "$ap" "settled ${st}ms, windows: $(echo "$r" | /usr/bin/perl -ne 'print scalar(() = /"id"/g)')"; else result "palette.open" FAIL "-" "no AIO window appeared after ⌘K"; fi
  echo "$r" > "$OUT/palette-open.json"
  sleep 0.5; shot 10-palette-empty
  r=$(js keywait 53 "" 1500 200); result "palette.close" "$( [ "$(field "$r" appear)" != "-1" ] && echo PASS || echo FAIL)" "$(field "$r" appear)" "Esc"
  sleep 0.6
  label palette-typing
  sample "$AIO_PID" 6 -file "$OUT/samples/palette-typing.txt" >/dev/null 2>&1 &
  n=11
  for q in "2+2*3" "10 km to mi" "100 usd to eur" "ai " "gh " "clip " "tab " "emoji fire" "kill " "snip " "tomorrow 3pm lunch with sam" "safari" "settings"; do
    key 40 cmd; sleep 0.45
    js typeslow "$q" 0.035 >/dev/null; sleep 0.9
    slug=$(echo "$q" | tr -cs 'a-zA-Z0-9' '-' | sed 's/-*$//' | cut -c1-24)
    shot "$n-palette-$slug"; n=$((n + 1))
    key 53; sleep 0.35
  done
  # Typing speed: a fast burst, then how long until the result list stops changing.
  key 40 cmd; sleep 0.45
  label palette-burst
  b=$(js windows); t0=$(/usr/bin/perl -MTime::HiRes=time -e 'printf "%d", time*1000')
  js type "what is the weather in tokyo" >/dev/null
  t1=$(/usr/bin/perl -MTime::HiRes=time -e 'printf "%d", time*1000')
  result "palette.typing-burst" INFO "$((t1 - t0))" "28 characters typed in one go (time the keystrokes took to deliver)"
  sleep 0.8; shot 30-palette-burst; key 53; sleep 0.4
fi

# ---- ⌃⌥A Act on this --------------------------------------------------------------------------------------------
if want act || want snap || want drag; then
  label textedit
  osascript <<'AS' >/dev/null 2>&1
tell application "TextEdit"
  activate
  close every document saving no
  make new document with properties {text:"The quick brown fox jumps over the lazy dog. AIO end-to-end test sentence."}
end tell
delay 0.8
tell application "System Events" to tell process "TextEdit"
  set frontmost to true
  try
    set position of window 1 to {220, 160}
    set size of window 1 to {760, 520}
  end try
end tell
AS
  sleep 1
fi

if want act; then
  say "⌃⌥A Act on this"; label act
  osascript -e 'tell application "TextEdit" to activate' >/dev/null; sleep 0.4
  key 0 cmd; sleep 0.3          # select all
  js clipset "AIO-E2E-BEFORE" >/dev/null; sleep 0.2
  c0=$(js clipcount)
  clip act 5
  r=$(js keywait 0 ctrl,alt 3000 250)   # ⌃⌥A
  sleep 0.4
  c1=$(js clipcount); got=$(js clipget)
  ap=$(field "$r" appear)
  shot 40-act
  copied=no; [ "$c1" != "$c0" ] && [ "$got" != "AIO-E2E-BEFORE" ] && copied=yes
  if [ "$ap" != "-1" ] && [ "$copied" = yes ]; then result "act.hotkey" PASS "$ap" "palette opened and the selection was copied"
  elif [ "$ap" != "-1" ]; then result "act.hotkey" FAIL "$ap" "palette opened but the selection was NOT copied (clipboard: '$(echo "$got" | cut -c1-40)')"
  elif [ "$copied" = yes ]; then result "act.hotkey" FAIL "-" "selection copied but no palette appeared"
  else result "act.hotkey" FAIL "-" "nothing happened: no palette, no copy"
  fi
  echo "$r" > "$OUT/act.json"
  key 53; sleep 0.5
  # Same thing through the URL scheme, to tell a hotkey problem from an action problem.
  osascript -e 'tell application "TextEdit" to activate' >/dev/null; sleep 0.3; key 0 cmd; sleep 0.2
  js clipset "AIO-E2E-BEFORE" >/dev/null; c0=$(js clipcount)
  open "cortex://run/act"; sleep 1.4
  c1=$(js clipcount); shot 41-act-url
  result "act.url-scheme" INFO "-" "cortex://run/act (clipboard changed: $( [ "$c1" != "$c0" ] && echo yes || echo no))"
  key 53; sleep 0.4
  # ⌃⌥⇧V paste as plain text, and the ⌥ hotkeys registered at all?
  grep -E "hotkeys:|hotkey .* not registered" "$HOME/.cortex/logs/native.log" 2>/dev/null | tail -5 > "$OUT/hotkey-log.txt"
  result "hotkeys.registered" INFO "-" "$(tail -1 "$OUT/hotkey-log.txt" 2>/dev/null | cut -c1-120)"
fi

# ---- window snapping ----------------------------------------------------------------------------------------------
if want snap; then
  say "Window snapping (⌃⌥ + arrows / letters)"; label snap
  scr=$(js screen)
  VX=$(field "$scr" vx); VY=$(field "$scr" vy); VW=$(field "$scr" vw); VH=$(field "$scr" vh)
  osascript -e 'tell application "TextEdit" to activate' >/dev/null; sleep 0.5
  clip snapping 12
  # name keycode mods expected-x expected-width   (x and width checked; heights depend on the AIO Dock)
  while read -r name code mods ex ew; do
    [ -z "$name" ] && continue
    r=$(js snapwait "$code" "$mods")
    fx=$(echo "$r" | /usr/bin/perl -ne '/"after":\{[^}]*"x":(-?\d+)/ && print $1')
    fw=$(echo "$r" | /usr/bin/perl -ne '/"after":\{[^}]*"w":(-?\d+)/ && print $1')
    fx=${fx:-99999}; fw=${fw:-99999}
    first=$(field "$r" first); settled=$(field "$r" settled); steps=$(field "$r" steps)
    exv=$(awk -v vx="$VX" -v vw="$VW" "BEGIN{printf \"%d\", $ex}"); ewv=$(awk -v vx="$VX" -v vw="$VW" "BEGIN{printf \"%d\", $ew}")
    dx=$(( fx > exv ? fx - exv : exv - fx )); dw=$(( fw > ewv ? fw - ewv : ewv - fw ))
    if [ "$first" = "-1" ]; then st=FAIL; why="window didn't move"
    elif [ "$dx" -le 24 ] && [ "$dw" -le 24 ]; then st=PASS; why="x=$fx w=$fw (want $exv/$ewv), ${steps} frame steps, settled ${settled}ms"
    else st=WARN; why="x=$fx w=$fw but want $exv/$ewv"; fi
    result "snap.$name" "$st" "$first" "$why"
    echo "$name $r" >> "$OUT/snap.jsonl"
    sleep 0.35
  done <<EOF
left 123 ctrl,alt vx vw/2
right 124 ctrl,alt vx+vw/2 vw/2
top 126 ctrl,alt vx vw
bottom 125 ctrl,alt vx vw
topLeft 32 ctrl,alt vx vw/2
topRight 34 ctrl,alt vx+vw/2 vw/2
bottomLeft 38 ctrl,alt vx vw/2
bottomRight 40 ctrl,alt vx+vw/2 vw/2
center 8 ctrl,alt vx+vw/4 vw/2
leftThird 2 ctrl,alt vx vw/3
centerThird 3 ctrl,alt vx+vw/3 vw/3
rightThird 5 ctrl,alt vx+2*vw/3 vw/3
leftTwoThirds 14 ctrl,alt vx 2*vw/3
rightTwoThirds 17 ctrl,alt vx+vw/3 2*vw/3
max 36 ctrl,alt vx vw
EOF
  shot 50-snap-last
  # Repeat a half: does pressing ⌃⌥← again cycle sizes (½ → ⅔ → ⅓) like Rectangle, or stay?
  js snapwait 123 ctrl,alt >/dev/null; sleep 0.3
  r=$(js snapwait 123 ctrl,alt); fw=$(echo "$r" | /usr/bin/perl -ne '/"after":\{[^}]*"w":(-?\d+)/ && print $1')
  result "snap.left-twice" INFO "$(field "$r" first)" "width after a second ⌃⌥← = $fw (½ = $((${VW%.*} / 2)))"
  r=$(js snapwait 51 ctrl,alt); result "snap.restore" "$( [ "$(field "$r" first)" != "-1" ] && echo PASS || echo FAIL)" "$(field "$r" first)" "⌃⌥⌫ restore"
  sleep 0.4
fi

# ---- drag a window to a screen edge ----------------------------------------------------------------------------------
if want drag; then
  say "Drag a window to the edge (snap by dragging)"; label drag
  tiling=$(defaults read com.apple.WindowManager EnableTilingByEdgeDrag 2>/dev/null || echo "default(on)")
  result "drag.macos-tiling" INFO "-" "macOS 'drag windows to screen edges to tile' = $tiling (AIO's drag snapping only runs when this is off)"
  osascript -e 'tell application "TextEdit" to activate' >/dev/null
  osascript -e 'tell application "System Events" to tell process "TextEdit" to set position of window 1 to {300, 200}' -e 'tell application "System Events" to tell process "TextEdit" to set size of window 1 to {700, 480}' >/dev/null 2>&1
  sleep 0.6
  scr=$(js screen); SWD=$(field "$scr" w); SHT=$(field "$scr" h)
  clip drag 6
  r=$(js drag 650 212 2 400)
  fx=$(echo "$r" | /usr/bin/perl -ne '/"after":\{[^}]*"x":(-?\d+)/ && print $1'); fw=$(echo "$r" | /usr/bin/perl -ne '/"after":\{[^}]*"w":(-?\d+)/ && print $1')
  fx=${fx:-99999}; fw=${fw:-99999}
  half=$(( ${SWD%.*} / 2 )); d=$(( fw > half ? fw - half : half - fw ))
  if [ "${fx:-999}" -le 24 ] && [ "$d" -le 40 ]; then result "drag.left-edge" PASS "-" "window snapped to the left half ($fx, $fw)"
  else result "drag.left-edge" FAIL "-" "dropped at the left edge, window is x=$fx w=$fw (no drag snapping)"; fi
  echo "$r" > "$OUT/drag-left.json"; shot 55-drag-left
  osascript -e 'tell application "System Events" to tell process "TextEdit" to set position of window 1 to {300, 200}' -e 'tell application "System Events" to tell process "TextEdit" to set size of window 1 to {700, 480}' >/dev/null 2>&1
  sleep 0.6
  r=$(js drag 350 212 $(( ${SWD%.*} / 2 )) 3)
  fw=$(echo "$r" | /usr/bin/perl -ne '/"after":\{[^}]*"w":(-?\d+)/ && print $1')
  result "drag.top-edge" INFO "-" "dropped at the top edge, width now $fw (maximize would be ≈${SWD%.*})"
  echo "$r" > "$OUT/drag-top.json"; shot 56-drag-top
  sleep 0.5
fi

if want act || want snap || want drag; then
  osascript -e 'tell application "TextEdit" to close every document saving no' -e 'tell application "TextEdit" to quit' >/dev/null 2>&1
  sleep 0.6
fi

# ---- ⌥⇥ switcher ----------------------------------------------------------------------------------------------------
if want switcher; then
  say "⌥⇥ window switcher"; label switcher
  open -a "Calculator"; sleep 0.6; open -a "Notes" 2>/dev/null; sleep 0.8; open -a "Calendar"; sleep 1.2
  clip switcher 5
  r=$(js switcher "$OUT/shots/60-switcher.png")
  ap=$(field "$r" appear)
  result "switcher.open" "$( [ "$ap" != "-1" ] && echo PASS || echo FAIL)" "$ap" "front after release: $(echo "$r" | /usr/bin/perl -ne '/"front":\{"app":"([^"]*)"/ && print $1')"
  echo "$r" > "$OUT/switcher.json"
  sleep 0.6
  osascript -e 'quit app "Calculator"' -e 'quit app "Notes"' -e 'quit app "Calendar"' >/dev/null 2>&1; sleep 0.8
fi

# ---- the Island ------------------------------------------------------------------------------------------------------
if want island; then
  say "Island (notch)"; label island
  scr=$(js screen); SWD=$(field "$scr" w); MID=$(( ${SWD%.*} / 2 ))
  js hover "$MID" 400 800 >/dev/null; sleep 0.5; shot 70-island-collapsed
  clip island 6
  r=$(js hover "$MID" 4 2500)
  result "island.hover" "$( [ "$(field "$r" appear)" != "-1" ] && echo PASS || echo FAIL)" "$(field "$r" appear)" "settled $(field "$r" settled)ms, $(field "$r" frames) window changes"
  echo "$r" > "$OUT/island-hover.json"; sleep 0.4; shot 71-island-hover
  r=$(js hover "$MID" 500 2500)
  result "island.leave" "$( [ "$(field "$r" appear)" != "-1" ] && echo PASS || echo FAIL)" "$(field "$r" appear)" "collapse; settled $(field "$r" settled)ms"
  sleep 0.5
  r=$(js keywait 49 ctrl,alt 2500 250)   # ⌃⌥Space
  result "island.expand-key" "$( [ "$(field "$r" appear)" != "-1" ] && echo PASS || echo FAIL)" "$(field "$r" appear)" "⌃⌥Space, settled $(field "$r" settled)ms"
  sleep 0.5; shot 72-island-expanded
  sample "$AIO_PID" 3 -file "$OUT/samples/island-expanded.txt" >/dev/null 2>&1
  js keywait 49 ctrl,alt 2000 250 >/dev/null; sleep 0.5
  # Volume HUD (only if the Island draws it): press volume up then down via the media key path.
  osascript -e 'set v to output volume of (get volume settings)' -e 'set volume output volume (v + 6)' -e 'delay 0.5' -e 'set volume output volume v' >/dev/null 2>&1
  sleep 0.2; shot 73-island-volume
  sleep 1
fi

# ---- Launcher --------------------------------------------------------------------------------------------------------
if want launcher; then
  say "Launcher (⌃⌥L)"; label launcher
  clip launcher 5
  r=$(js keywait 37 ctrl,alt 3000 300)
  result "launcher.open" "$( [ "$(field "$r" appear)" != "-1" ] && echo PASS || echo FAIL)" "$(field "$r" appear)" "settled $(field "$r" settled)ms"
  sleep 0.6; shot 80-launcher
  sample "$AIO_PID" 3 -file "$OUT/samples/launcher.txt" >/dev/null 2>&1 &
  js typeslow "cal" 0.08 >/dev/null; sleep 0.8; shot 81-launcher-search
  key 53; sleep 0.4                     # first Esc clears the search
  r=$(js keywait 53 "" 2500 300)
  result "launcher.close" "$( [ "$(field "$r" appear)" != "-1" ] && echo PASS || echo FAIL)" "$(field "$r" appear)" "Esc, settled $(field "$r" settled)ms"
  sleep 0.6
fi

# ---- Music player ----------------------------------------------------------------------------------------------------
if want music; then
  say "Music player (⌃⌥P)"; label music
  clip music 5
  r=$(js keywait 35 ctrl,alt 3000 300)
  result "music.open" "$( [ "$(field "$r" appear)" != "-1" ] && echo PASS || echo FAIL)" "$(field "$r" appear)" "settled $(field "$r" settled)ms"
  sleep 1; shot 90-music
  sample "$AIO_PID" 4 -file "$OUT/samples/music-player.txt" >/dev/null 2>&1
  r=$(js keywait 53 "" 2500 300)
  [ "$(field "$r" appear)" = "-1" ] && r=$(js keywait 35 ctrl,alt 2500 300)
  result "music.close" "$( [ "$(field "$r" appear)" != "-1" ] && echo PASS || echo FAIL)" "$(field "$r" appear)" "settled $(field "$r" settled)ms"
  sleep 0.6
fi

# ---- Dock ------------------------------------------------------------------------------------------------------------
if want dock; then
  say "Dock (magnification sweep)"; label dock
  scr=$(js screen); SWD=$(field "$scr" w); SHT=$(field "$scr" h)
  js windows > "$OUT/dock-windows.json"
  d=$(js dockrect); echo "$d" > "$OUT/dock-rect.json"
  DX=$(field "$d" x); DY=$(field "$d" y); DW=$(field "$d" w); DH=$(field "$d" h); DE=$(field "$d" edge)
  js hover 200 400 600 >/dev/null; shot 95-dock
  if [ "$DE" = bottom ]; then
    y=$(( DY + DH - 34 )); x1=$(( DX + 30 )); x2=$(( DX + DW - 30 ))
    clip dock 6
    sample "$AIO_PID" 3 -file "$OUT/samples/dock-sweep.txt" >/dev/null 2>&1 &
    js sweep "$y" "$x1" "$x2" >/dev/null; js sweep "$y" "$x2" "$x1" >/dev/null
    js hover $(( DX + DW / 2 )) "$y" 800 >/dev/null; sleep 0.3; shot 96-dock-hover
    result "dock.sweep" INFO "-" "dock at $DX,$DY ${DW}x$DH; see clips/dock.mp4 and samples/dock-sweep.txt"
    # Right-click an empty spot of the bar (its presets/settings menu), then a tile.
    js rclick $(( DX + 14 )) $(( DY + DH / 2 )) >/dev/null; sleep 0.6; shot 97-dock-menu; key 53; sleep 0.3
    js rclick $(( DX + DW / 3 )) "$y" >/dev/null; sleep 0.6; shot 98-dock-tile-menu; key 53; sleep 0.3
    # Hover a tile long enough for a window preview.
    js hover $(( DX + 60 )) "$y" 600 >/dev/null; sleep 1.4; shot 99-dock-preview
  elif [ "$DE" = none ]; then result "dock.found" FAIL "-" "no AIO Dock window on the main display"
  else result "dock.sweep" INFO "-" "dock on the $DE edge ($DX,$DY ${DW}x$DH): sweep skipped"; fi
  js hover 200 400 600 >/dev/null
fi

# ---- more surfaces (through AIO's own cortex:// links, so no coordinates are guessed) ---------------------------------
if want more; then
  say "More: ⌘K actions, Island pages, music styles, widgets, timer, settings"; label more
  # ⌘K: Enter on a sum copies the answer.
  js clipset "AIO-E2E-BEFORE" >/dev/null
  key 40 cmd; sleep 0.45; js typeslow "12*12" 0.04 >/dev/null; sleep 0.7; key 36; sleep 0.6
  got=$(js clipget); result "palette.enter-calc" "$( [ "$got" = 144 ] && echo PASS || echo WARN)" "-" "clipboard after Enter: '$(echo "$got" | cut -c1-20)'"
  key 53; sleep 0.3
  # ⌘K empty state, and the query that should list what it can do.
  key 40 cmd; sleep 0.6; shot 31-palette-empty-again; js typeslow "help" 0.05 >/dev/null; sleep 0.7; shot 32-palette-help; key 53; sleep 0.3
  # Reopen timing again now the menu cache is warm (the first open reads the front app's menus in the background).
  r=$(js keywait 40 cmd 2500 200); result "palette.reopen" "$( [ "$(field "$r" appear)" != "-1" ] && echo PASS || echo FAIL)" "$(field "$r" appear)" "settled $(field "$r" settled)ms"
  key 53; sleep 0.3
  for page in shelf tools calendar; do
    open "cortex://run/island.$page"; sleep 1.1; shot "74-island-$page"
  done
  open "cortex://run/island.collapse"; sleep 0.8
  open "cortex://run/timer.5"; sleep 1.2; shot 75-island-timer; open "cortex://run/timer.stop"; sleep 0.6
  # Music player: the five styles and lyrics.
  open "cortex://run/music.open"; sleep 1.2
  n=1; for kc in 18 19 20 21 23; do key "$kc" ""; sleep 1.0; shot "91-music-style-$n"; n=$((n + 1)); done
  js type "l" >/dev/null; sleep 1.0; shot 92-music-lyrics; js type "l" >/dev/null
  open "cortex://run/music.close"; sleep 0.8
  # Widgets gallery, launcher widgets, settings.
  open "cortex://run/app.addWidget"; sleep 1.2; shot 93-widget-gallery; key 53; sleep 0.5
  open "cortex://run/app.settings"; sleep 1.5; shot 94-settings
  osascript -e 'tell application "System Events" to keystroke "w" using command down' >/dev/null 2>&1; sleep 0.5
  result "more.surfaces" INFO "-" "screenshots 31-32, 74-75, 91-94"
fi

# ---- wrap up ---------------------------------------------------------------------------------------------------------
label done
key 53
kill "$SAMPLER" 2>/dev/null
wait 2>/dev/null   # clips and samples
[ "${CLIP_SAVED_SET:-0}" = 1 ] && [ -n "$CLIP_SAVED" ] && js clipset "$CLIP_SAVED" >/dev/null

say "Collecting logs"
cp "$HOME"/.cortex/logs/*.log "$OUT/logs/" 2>/dev/null
cp "$HOME"/.cortex/logs/*.log.1 "$OUT/logs/" 2>/dev/null
cp "$HOME"/.cortex/logs/diagnostics.txt "$OUT/logs/" 2>/dev/null
for f in "$OUT"/logs/*.log "$OUT"/logs/*.1; do [ -f "$f" ] && tail -n 6000 "$f" > "$f.tmp" && mv "$f.tmp" "$f"; done
redact() { /usr/bin/perl -pe 's/("[^"]*(?:key|token|secret|password|auth)[^"]*"\s*:\s*)"[^"]*"/$1"<removed>"/gi'; }
for f in prefs.json widgets.json launcher.json; do [ -f "$HOME/.cortex/native/$f" ] && redact < "$HOME/.cortex/native/$f" > "$OUT/logs/$f"; done
[ -f "$HOME/.cortex/config.json" ] && redact < "$HOME/.cortex/config.json" > "$OUT/logs/config.json"
log show --last 15m --style compact --predicate 'subsystem == "dev.cortex.native" OR process == "AIO" OR process == "aiod"' > "$OUT/logs/unified.log" 2>/dev/null
mkdir -p "$OUT/crashes"
find "$HOME/Library/Logs/DiagnosticReports" -maxdepth 2 \( -iname 'AIO*' -o -iname 'Cortex*' -o -iname 'aiod*' -o -iname 'cortexd*' \) -mtime -14 -exec cp {} "$OUT/crashes/" \; 2>/dev/null

# per-test CPU summary
awk -F'\t' 'NR>1 && $3!="" { n[$2]++; s[$2]+=$3; if ($3>m[$2]) m[$2]=$3; if ($4>mem[$2]) mem[$2]=$4 }
  END { printf "%-16s %8s %8s %8s\n", "test", "avg cpu", "max cpu", "max MB"; for (k in n) printf "%-16s %7.1f%% %7.1f%% %8d\n", k, s[k]/n[k], m[k], mem[k] }' \
  "$OUT/perf.tsv" > "$OUT/perf-summary.txt" 2>/dev/null

say "Shrinking clips"
for f in "$RAW"/*.mov; do
  [ -f "$f" ] || continue
  b=$(basename "$f" .mov)
  if avconvert --preset Preset960x540 --source "$f" --output "$OUT/clips/$b.mp4" --replace >/dev/null 2>&1 \
     || avconvert -p PresetLowQuality -s "$f" -o "$OUT/clips/$b.mp4" >/dev/null 2>&1; then
    note "$b: $(du -h "$OUT/clips/$b.mp4" | cut -f1)"
  else note "$b: couldn't shrink, left out"; fi
done
rm -rf "$RAW" "$H" "$LABEL"
pass=$(grep -c $'\tPASS\t' "$RES"); fail=$(grep -c $'\tFAIL\t' "$RES"); warn=$(grep -c $'\tWARN\t' "$RES")
say "Results: $pass passed, $fail failed, $warn to check"
cat "$OUT/perf-summary.txt" 2>/dev/null | sed 's/^/  /'
# Fit the size limit: drop the biggest clips first, then shrink screenshots further.
zipit() { rm -f "$ZIP"; (cd "$(dirname "$OUT")" && zip -qr -9 "$ZIP" "$(basename "$OUT")"); }
mb() { echo $(( $(stat -f %z "$ZIP") / 1048576 )); }
zipit
while [ "$(mb)" -ge "$MAXMB" ] && ls "$OUT"/clips/*.mp4 >/dev/null 2>&1; do
  big=$(ls -S "$OUT"/clips/*.mp4 | head -1); note "over ${MAXMB} MB: leaving out $(basename "$big")"; rm -f "$big"; zipit
done
if [ "$(mb)" -ge "$MAXMB" ]; then
  note "still over ${MAXMB} MB: shrinking screenshots"
  for f in "$OUT"/shots/*.jpg; do sips -s formatOptions 40 -Z 1000 "$f" >/dev/null 2>&1; done; zipit
fi
say "Done → $ZIP ($(du -h "$ZIP" | cut -f1))"
note "Send that zip back. Your other apps are hidden, not closed: click them in the Dock to bring them back."
open -R "$ZIP" 2>/dev/null
