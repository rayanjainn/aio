# AIO end-to-end check

Drives the real AIO on a Mac, times how fast each part reacts, takes screenshots and short clips, and zips the results
(plus AIO's logs, with keys and tokens blanked) to your Desktop.

```bash
curl -fsSL https://raw.githubusercontent.com/rayanjainn/aio/main/qa/e2e.sh -o ~/Downloads/aio-e2e.sh
bash ~/Downloads/aio-e2e.sh
```

Before the first run, give your terminal **Accessibility** (System Settings → Privacy & Security), allow
**Automation → System Events** when asked, then quit and reopen the terminal. Screenshots need **Screen Recording** for
the terminal too.

Hands off the keyboard and mouse for about 4 minutes. It hides your other apps (they stay open) for clean screenshots,
opens TextEdit, Calculator, Notes and Calendar briefly, and puts your clipboard text back at the end. AIO's clipboard
history will contain the two test strings it copies.

Options: `SHOTS=0` (no screenshots), `VIDEO=0` (no clips), `HIDE=0` (don't hide apps),
`ONLY="act snap"` (only some parts: `palette act snap drag switcher island launcher music dock perf`).

Never collected: clipboard history, shelf, snippets, screen memory, browser data, API keys.
