# Contributing to SideRay

Thanks for helping! Issues and pull requests are welcome.

## Setup

You need macOS 15+ on Apple silicon and **Command Line Tools only** (Swift 6.2+). No Xcode, and therefore no XCTest — tests use Swift Testing.

```bash
scripts/create-dev-cert.sh   # once: self-signed "SideRay Dev" cert so TCC permissions survive rebuilds
scripts/build-app.sh         # → build/SideRay.app  (release by default; `debug` also works)
open build/SideRay.app
scripts/test.sh              # unit tests
```

Screen Recording, Accessibility and Microphone permissions are bound to the signed `.app`, so do real testing with the `.app`, not the bare binary.

**Shortcut while developing:** if your terminal already has Screen Recording and Accessibility, you can run the binary directly with a throwaway data directory:

```bash
SIDERAY_HOME=/tmp/sideray-dev $(swift build -c release --show-bin-path)/SideRay
```

Delete that directory afterwards — it contains your real browsing timeline.

## Toolchain gotchas

- **TestingMacros flake:** with Command Line Tools, `swift-plugin-server` sometimes fails with “plugin for module 'TestingMacros' not found”. `scripts/test.sh` retries on exactly that error. It always fails inside sandboxes that intercept subprocesses — run it outside.
- **No macros that ship only with Xcode.** That means **no `@State`, `#Preview` or `@Observable`**. For local view state use the `Local` helper:
  ```swift
  @StateObject private var text = Local("")   // read: text.v   bind: $text.v
  ```
- Inside `#expect(...)` you can't call mutating methods — assign to a temporary first.

## Headless self-tests

Most behaviour can be checked from the command line, against your real config and provider (API keys can also come from `SIDERAY_KEY_<PROVIDER>`, e.g. `SIDERAY_KEY_DEEPSEEK`):

| Command | What it does |
|---|---|
| `SideRay --ask "question" [--screen]` | Real prompt + provider; streams the answer, prints time-to-first-token, usage and cache hits |
| `SideRay --watch-once heartbeat\|keyframe\|chat\|error:<text>\|send:<text>` | One real proactive decision on the current screen (or `--image file`), printing the JSON verdict and gate results |
| `SideRay --act "instruction" [--yes]` | Headless tool loop: safe actions run, normal ones need `--yes`, high-risk ones are always refused. **Only test inside /tmp.** |
| `SideRay --eval [--model svc:model,…] [--repeat 3]` | Fixed eval suite in `evals/cases` through the app's real pipeline — see [evals/README.md](evals/README.md) |
| `SideRay --replay N` | Replay the last N logged interventions with the current prompt/model |
| `SideRay --memory list\|recall <q>` | Long-term memory checks |
| `SideRay --dump-tools` | The tool descriptions actually sent to the model |
| `SIDERAY_SELFTEST_SETTINGS=1 SIDERAY_SELFTEST_OUT=dir SideRay` | Screenshot every Settings page, then quit (use `SIDERAY_HOME=<temp dir>`) |
| `scripts/make-demo.sh [en\|zh]` | Regenerate the README demo GIFs (assistant + friend) and screenshots (`docs/media/`): SideRay's real UI playing a script (`DemoRecorder.swift`, `scripts/demo/`) on a Mac desktop drawn in code (`DemoDesktop.swift`), captured from SideRay's own windows only. Needs ffmpeg; covers the main screen for ~1.5 min per language. |

Delete screenshots and temp directories as soon as you're done; `.gitignore` excludes images and local data, but don't rely on it.

## Ground rules

- **No third-party dependencies.** System frameworks only (SQLite3, URLSession, ScreenCaptureKit, Carbon hotkeys…).
- **Swift 6 strict concurrency.** UI and app state live on `@MainActor`.
- **Performance is a hard requirement:** idle CPU < 1 %, memory < 80 MB. Event-driven only — no polling. Measure memory with `footprint <pid>` (phys_footprint, ~20 MB), not `ps` RSS.
- **Privacy:** user data stays in `~/.sideray/`; nothing goes anywhere except the user's own model provider. Unit tests automatically use a temporary data directory.
- **The desktop figure is not Clippy.** It never moves, pops up or speaks on its own, and it is still when idle (no running animation). Every path that cancels an answer must call `resetInFlight()`, or the animation keeps running.
- **Every optional feature is off by default** and gets a `SettingsHelp` entry (what it is, what it needs, what it costs, what leaves the Mac), shown with `HelpToggleRow`.
- **Bilingual (English & Simplified Chinese):** wrap new user-facing text and prompts with `L10n.s(zh, en)` (`Sources/SideRay/App/L10n.swift`).

### Prompts and models

- Built-in prompts are in `Sources/SideRay/Brain/Persona.swift`. Safety rules, output formats, decision examples and the friend-mode rules (`companionRules`, `companionImageRules`) are always appended and must **not** become user-editable.
- Examples in the prompt must not copy cases from `evals/cases`.
- **Run the eval suite before and after** changing a prompt or switching models (`--repeat 3` when comparing models), and watch for regressions where it now stays silent when it should speak. Only change an eval case if the case itself is wrong — never to make a model pass.
- When switching to a new endpoint, check `reasoning_tokens` in the usage to confirm thinking is really off — OpenAI-compatible endpoints disagree on which parameter does it.

### Features with extra rules

- **Long-term memory:** stored only in `memory/facts.json`; keep the “never remember” list in the extraction rules; memory goes into the user message, never the system prompt (keeps the cache warm).
- **Sharing:** links are always opened and verified by the program before being shown — never let the model produce links directly. Only generic keywords may go to external search (`ShareCurator.sanitize`). Don't work around sites' anti-scraping (e.g. by harvesting cookies).
- **Chat images:** web images must pass a vision check (name the subject first, then judge). Never draw the user, real people or “selfies”.
- **Friend mode** has its own gate (`CompanionGate`) and never chats after ≥ 20 minutes of continuous work.
- **Browser URLs** are read with pid-targeted Apple Events (`BrowserInfo` / `AE`), not `tell application id` — several instances of the same browser may be running.
- **Info.plist ATS** keeps only `NSAllowsArbitraryLoads`; adding keys like `NSAllowsLocalNetworking` silently disables it and plain-HTTP endpoints fail with -1022.

## Pull requests

- Keep changes focused; include tests for logic changes (`scripts/test.sh` must pass).
- For UI changes, attach a screenshot of SideRay's own windows only — no personal screen content.
- For prompt/model changes, paste the before/after `--eval` summary.
- Never commit API keys, certificates, screenshots or anything from `~/.sideray/`.

By contributing you agree that your contributions are licensed under the [MIT License](LICENSE).
