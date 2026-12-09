# ClaudePet

A pixel Claude that lives on your desktop: it walks on top of your windows, leaps between them,
climbs their sides, reacts to your cursor, apps and typing, and reacts when Claude Code is
thinking, waiting for you, or done. Click it to chat with Claude: ask it anything, weather and news included.
No Claude Code (it needs a paid Claude plan)? **🤖 Connect AI** in the menu walks you through a free Groq key
instead; web search works there too, within Groq's free limits (about 2–4 searches a minute, ~1,000 questions a day).
Drop a file on it to convert it (images ↔ pdf, video → mp3/gif, documents → pdf; video needs ffmpeg,
documents need LibreOffice).
For work: **Tidy clipboard** (menu, or the chips under the chat box on Mac) summarizes, translates, polishes or
spell-checks the text you copied and puts the result back on the clipboard. Drop a PDF, image or text/csv file
(Word files too on Mac) and tap the **READ** sign to get a summary and ask about it in chat.
After an update, a short "What's new" slideshow opens once (slides are `whatsNew` in `lines.json`).

## Install

Download the latest files from **Releases**.

- **macOS** — open `ClaudePet-mac.dmg`, drag ClaudePet to Applications, then run
  `Install Claude Code hooks.command` so the pet reacts to Claude Code.
  The app isn't signed: the first time, right-click → Open.
- **Windows** — run `ClaudePet-Setup.exe` (no admin needed). The installer can add the
  Claude Code hooks and start the pet with Windows. SmartScreen may warn: More info → Run anyway.

The pet checks for new releases every few hours and offers **Update** in its menu
(right-click the pet, or the menu-bar / tray icon). Updates are checked against `SHA256SUMS.txt`.

## Guide

A full how-to (touch and play, menu, what it reacts to, Claude Code, settings, updates,
troubleshooting) is built in: right-click the pet → Guide, or the Guide tab in Settings.

## Settings

Right-click the pet → Settings: language (English / 한국어 / 日本語), size, activity, gravity,
how much it talks, color, which reactions are on, start at login, and Claude Code hooks.
Settings are saved in `~/.claude-pet/settings.json`.

## Build

```bash
./build.sh            # macOS app, dist/ClaudePet-mac.zip and .dmg
./build-windows.sh    # needs go and makensis; dist/ClaudePet-Setup.exe
```

Lines and menu text for every language are in `lines.json`.

## Release

Bump `VERSION`, commit, then push a tag. GitHub Actions builds both platforms and publishes the release:

```bash
git tag v1.1.0 && git push origin v1.1.0
```
