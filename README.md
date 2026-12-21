<p align="center"><img src="docs/icon.png" width="128" alt="SideRay"></p>

<h1 align="center">SideRay</h1>

<p align="center"><b>An open-source, proactive AI companion for macOS.</b><br>
It watches your screen, speaks up first when it matters, and operates your Mac when you ask.<br>
Think <i>JARVIS</i> — plus a friend who catches your missing attachment <i>before</i> you hit send.</p>

<p align="center"><b>English</b> · <a href="README.zh-CN.md">简体中文</a></p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B_(Apple_Silicon)-111827?style=flat-square&logo=apple&logoColor=white" alt="macOS 15+ Apple Silicon">
  <img src="https://img.shields.io/badge/Swift_6-Zero_Dependencies-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6 Zero Dependencies">
  <img src="https://img.shields.io/badge/Idle_Footprint-~20_MB_%2F_0%25_CPU-0F766E?style=flat-square" alt="~20 MB / 0% CPU idle">
  <a href="https://github.com/wuula/sideray/releases"><img src="https://img.shields.io/github/v/release/wuula/sideray?style=flat-square&color=2563EB" alt="Latest Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-4B5563?style=flat-square" alt="MIT License"></a>
</p>

<p align="center"><b>43s real-machine demo (with English voice)</b><br><sub>Terminal error catch · Missing email attachment · Voice cleanup with confirmation · Live animated GIF avatar swap · Friend small talk &amp; interest card · Unified thread</sub></p>

https://github.com/user-attachments/assets/34335646-c033-4efd-a981-fbe3aaf33da3

<details>
<summary><b>More scripted demos (English UI)</b></summary>
<br>
<p align="center"><b>As an assistant</b><br><sub>Spots an npm conflict, a missing attachment, and a drift from today's goal · cleans up Downloads after asking first</sub></p>
<p align="center"><img src="docs/media/demo-en.gif" width="840" alt="SideRay assistant mode demo"></p>
<p align="center"><b>As a friend</b><br><sub>A casual word at a natural pause · a curated share · hold right ⌥ to ask about what's on screen</sub></p>
<p align="center"><img src="docs/media/demo-friend-en.gif" width="840" alt="SideRay friend mode demo"></p>
</details>

---

## Why SideRay

In December 2026 OpenAI's **Skydive** showed what happens when a model can see your whole desktop and drive your Mac in real time. It's built around *doing things for you*.

SideRay takes the other half of that idea: an assistant that is **always looking, speaks up on its own, and isn't afraid to correct you** — in one short sentence, out loud, then gets out of the way. It can also take the wheel, but only when you ask.

| | SideRay | Typical Electron AI Apps | Passive Chatbots |
|---|---|---|---|
| **Footprint** | Native Swift 6 · zero deps · ~20 MB idle | 400–800 MB RAM · Chromium | Browser tab |
| **Initiative** | Proactive voice remarks when it matters | Waits for you to prompt | Waits for you to copy-paste |
| **Mac Control** | Script-first (Shell / AppleScript / AX) + risk-tier confirmation | Slow screenshot-click loops | None |
| **Privacy & Cost** | BYOK / local Ollama & MLX · daily budget caps · no server | Cloud subscription / telemetry | Cloud account |

### Key Features

- 🖥️ **Sees what you see**: event-driven screen + accessibility context (no constant video stream), with exclusion zones for password managers, private windows and sensitive sites.
- 🗣️ **Speaks first, briefly**: terminal errors, drifting from today's goal, a missing attachment or typo before you hit send. Proactively active by default — tell her *"talk less"* or *"no small talk while coding"* anytime to dial the pace down.
- 📅 **A daily rhythm**: in the morning she asks for today's one important thing (what "drifting" is measured against); in the evening she writes a short debrief.
- 🎙️ **Ask anytime**: `⌥Space` to type, hold right `⌥` to talk, double-tap right `⌥` for "take a look at my screen".
- 🛠️ **Hands when you want them**: Shell, AppleScript, keyboard shortcuts and accessibility clicks — scripts first, not slow see-and-click loops. Hardened risk policy gates destructive commands, inline interpreters (`python -c`, `node -e`), subshells, and outbound sends behind explicit confirmation; chat apps like WeChat are read-only by default.
- 💬 **Friend mode (optional)**: unifies casual off-screen small talk and curated interest shares into one popup + spoken summary + clickable detail card. Engagement warms the pace up, and she never silently slows down unless you explicitly ask her to talk less.
- 🧠 **Remembers you (optional)**: picks up your plans, projects and the people you mention, stored strictly locally on your Mac.
- 🫧 **A face on your desktop**: a small figure at the edge of the screen — still when idle, animated only while listening / thinking / speaking. **Hot-swap in your own PNG or animated GIF / APNG / WebP.**
- 🔌 **Bring your own model**: 1-click presets for **OpenAI, Anthropic, Gemini, DeepSeek, OpenRouter, Ollama, and LM Studio**, live `/models` catalog fetch, and separate models for watching (fast, no thinking) vs. chatting (smart). Optional OpenAI Realtime voice and Gemini Live vision.
- 📊 **Built-in budget & transparency**: daily call/token usage tracking with configurable watcher caps (never blocks your own chat), a **Recent Observations** inspector showing what the watcher saw and why it stayed quiet, Markdown + 1-click code copy + `⌘F` search in chat, and sanitized diagnostics export.
- 🧩 **MCP**: plug in MCP servers with the same config format as Claude Desktop (calendar, files, …).

## Screenshots

<table>
<tr>
<td width="38%" valign="top"><img src="docs/media/chat-en.png" alt="Chat window: her remarks, your questions and what she did, in one thread"><br><sub><b>One thread</b> — Markdown, code copy, ⌘F search, remarks, shares and actions together.</sub></td>
<td valign="top"><img src="docs/media/settings-en.png" alt="Settings: models page"><br><sub><b>Bring your own model</b> — 1-click presets, model fetch, daily usage &amp; budget caps.</sub><br><br><img src="docs/media/confirm-en.png" alt="Confirmation panel for a risky command"><br><sub><b>Risky actions wait for you</b> — deleting, subshells, or sending always asks first.</sub></td>
</tr>
</table>

> The hero video is recorded on a real macOS desktop running SideRay (offline demo mode, zero personal screen content). The screenshots and scripted demos above are generated by `scripts/make-demo.sh`.

## Install

Requires **macOS 15+** on **Apple silicon**.

1. Download the latest `SideRay-x.y.z.dmg` from [Releases](../../releases) and drag SideRay into **Applications**.
2. **First launch on macOS** — SideRay is not notarized by Apple (that requires a paid developer account):
   - Open SideRay; when macOS says it can't verify the developer, click **Done**.
   - Go to **System Settings → Privacy & Security**, scroll down, click **Open Anyway** next to SideRay and confirm.
   - Only once. Every release is signed with the same certificate, so **updates keep your permissions**.
3. Follow the **2-step onboarding**: grant **Screen Recording** & **Accessibility** (plus Microphone / Speech Recognition for voice), then pick a provider preset, enter your API key (or local Ollama URL), fetch models and test the connection.

> Verify the download: `shasum -a 256 -c SideRay-x.y.z.dmg.sha256`. Verify it was built from this repo by GitHub Actions: `gh attestation verify SideRay-x.y.z.dmg --repo wuula/sideray`.

SideRay follows your macOS language automatically (**English** and **简体中文**), or switch anytime in **Settings → General → Language**. Update checks run automatically against GitHub Releases.

## Shortcuts

| Key | What it does |
|---|---|
| `⌥Space` | Type a question |
| Hold right `⌥` | Talk |
| Double-tap right `⌥` | "Take a look at my screen" |
| `⌃⌥P` | Pause / resume watching |
| `⌃⌥S` | Stop speaking / interrupt realtime call |
| `⌃⌥Space` | Realtime voice call (only when enabled) |
| `⌘F` (in chat) | Search conversation history |
| `Esc` | Dismiss the current bubble (never secretly slows her down) |

All shortcuts can be changed in Settings. Every optional feature has a **?** explaining what it does, what it needs, what it costs and what leaves your Mac.

## Cost

SideRay itself is free; you pay your model provider directly with your own key (or run locally for $0 via Ollama / LM Studio / MLX).

- **Watching** is one call to your *watcher* model with a downscaled screenshot — on app switches, terminal errors, pre-send checks, and every 10 minutes while active (tips & small talk upgrade to your smarter *chat* model when vision-compatible). At most one routine look every 10 s, and none after 2 minutes of inactivity. Proactive pace starts active by default and can be dialed down anytime by telling her *"be quieter"*.
- **Daily safety caps**: built-in usage tracking (`~/.sideray/usage.json`) pauses background watching once your configured daily call or token budget is reached (default 400 calls / 2M tokens/day; 0 = unlimited), while **never blocking your own chat**.
- Use a **cheap, fast vision model for watching** (with reasoning/thinking turned off) and save the smart one for conversations.
- Optional features show their own cost notes in each **?**. Realtime voice and live vision are billed continuously and cost far more than regular watching.

## Privacy

SideRay looks at your screen, so please read this:

- **Where data goes**: screenshots and on-screen text are sent only to **the model provider you configure**, with your own API key. There is no SideRay server.
- **What is never captured**: apps you exclude (password managers are excluded by default), sensitive sites and private/incognito windows — matching frames are dropped before anything is sent.
- **Where data lives**: everything stays on your Mac in `~/.sideray/` (config, chat history, activity timeline, memories, usage stats). API keys are in `~/.sideray/keys.json` (mode `0600`). Screenshots are never stored on disk.
- **Full visibility & control**: inspect recent watcher decisions in **Settings → Proactive**, export sanitized diagnostics (keys & URL credentials automatically redacted) for bug reports, or pause anytime with `⌃⌥P` (the menu-bar face closes its eyes while paused).

## Custom avatar

Settings → General → Avatar → **Add…** (or drag an image onto the desktop figure) — the caption, chat window and desktop figure all switch together. A square PNG with a transparent background works best.

You can also give her a different picture for each state (listening, thinking, speaking, …) and use **animated GIF / APNG / WebP**. Click the **?** next to the avatar setting for file names and tips.

## Uninstall

1. Quit SideRay from the menu-bar icon and move it from Applications to the Trash.
2. Delete your data: `rm -rf ~/.sideray`
3. Optionally revoke permissions: `tccutil reset ScreenCapture com.sideray.app && tccutil reset Accessibility com.sideray.app` (or remove SideRay in System Settings → Privacy & Security).

## Build from source

Command Line Tools (Swift 6.2+) are enough — no Xcode needed.

```bash
git clone https://github.com/wuula/sideray.git && cd sideray
scripts/create-dev-cert.sh      # once: a local self-signed cert so permissions survive rebuilds
scripts/build-app.sh            # → build/SideRay.app
open build/SideRay.app
```

- Tests: `scripts/test.sh`
- Icon: edit `scripts/make-icon.swift`, then run `scripts/make-icon.sh`.

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for setup, toolchain gotchas, headless self-tests and ground rules.

## Community

- [Reddit (r/SideProject)](https://www.reddit.com/r/SideProject/)
- [LINUX DO](https://linux.do/)
- [GitHub Issues](https://github.com/wuula/sideray/issues)

<details>
<summary><b>Releasing (maintainers)</b></summary>

1. Once: `scripts/create-release-cert.sh` creates the fixed release certificate (private key outside the repo in `~/.sideray-release/` — **back it up**; a new certificate makes every user re-grant permissions once). Add it to the repo's Actions secrets as `MACOS_CERT_P12` and `MACOS_CERT_PASSWORD`.
2. Each release: `git tag v0.3.0 && git push origin v0.3.0`. GitHub Actions tests, builds, signs, packages the DMG, attests build provenance and publishes the release.
3. Locally: `SIDERAY_SIGN_IDENTITY="SideRay Release" SIDERAY_VERSION=0.3.0 scripts/build-app.sh && scripts/make-dmg.sh`.

</details>

## Inspired by

SideRay borrows the best ideas from products people love — and the lessons from ones they didn't:

| Inspiration | What SideRay takes from it |
|---|---|
| **JARVIS** (Iron Man) | The original vision: an assistant that's always there, has context, and talks to you like a person. |
| **OpenAI Skydive** | A model that sees your desktop and operates your Mac. SideRay's twist: *proactive* advice first, plus screen exclusion zones and a script-first tool loop with risk tiers. |
| **Tolan** & **Microsoft Copilot's Mico** | A non-human, simple, expressive companion character instead of a realistic avatar; the companion brings up topics, not just answers. |
| **Nomi** / **Replika** | What companion users value most is being remembered and a stable personality → long-term memory, a fixed persona, conversations that pick up where they left off. |
| **ChatGPT Pulse** | Proactively prepared cards you can pull into a conversation ("let's talk about this"), dynamically paced by how you react. |
| **Claude Desktop** | MCP server configuration format, so existing servers just work. |
| **OpenAI Realtime** / **Gemini Live** | Optional low-latency speech-to-speech conversation and streaming vision. |
| **Clippy** 📎 | What *not* to do: popping up uninvited. SideRay's desktop figure never moves or talks on its own without going through an interrupt budget. |

> SideRay is an independent open-source project and is not affiliated with or endorsed by any of the companies or products named above. All trademarks belong to their respective owners.

## License

[MIT](LICENSE)
