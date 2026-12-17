import AppKit

@main
enum SideRayMain {
    @MainActor
    static func main() {
        if handleCommandLine() { return }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    /// CLI helpers (no UI):
    ///   SideRay --set-key <provider>   read API key from stdin into ~/.sideray/keys.json (empty = delete)
    ///   SideRay --has-key <provider>   exit 0 if a key is stored
    ///   SideRay --ask "…" [--screen] [--role watcher]   one-shot question, streamed to stdout
    ///   SideRay --share-curate | --share-preview <url>   P8 share pipeline diagnostics
    ///   SideRay --commons <english query> | --image-gen <prompt>   small-talk picture diagnostics
    ///   SideRay --leisure-probe <url|bundle id>   work-vs-leisure (+ private site?) label the learner would store
    ///   SideRay --memory list|recall <q>|learn-text <text>|learn-day [date]   long-term memory diagnostics
    ///   SideRay --watch-once heartbeat|keyframe|chat[:back|break|ambient]|error:<text>|send:<text>   one proactive decision
    ///   SideRay --act "…" [--yes]   headless tool loop (normal steps need --yes; high-risk always refused)
    ///   SideRay --replay <N>   re-run the last N logged decisions with the current prompt/model
    ///   SideRay --eval [dir] [--model p:m[,p2:m2]] [--only id|tag] [--repeat N] [--jobs N] [--with-my-prompts] [--json out] [-v]
    ///                          fixed regression suite (evals/cases) scored per model
    private static func handleCommandLine() -> Bool {
        let args = CommandLine.arguments
        func value(after flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        if let name = value(after: "--set-key") {
            let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
            let ok = KeyStore.setAPIKey(input, for: name)
            print(ok ? "saved API key for '\(name)' in ~/.sideray/keys.json" : "failed to write key store")
            exit(ok ? 0 : 1)
        }
        if let name = value(after: "--has-key") {
            let has = KeyStore.hasKey(for: name)
            print(has ? "'\(name)': key present" : "'\(name)': no key")
            exit(has ? 0 : 1)
        }
        if let t = value(after: "--selftest-voice") {
            let explicitLocale = value(after: "--locale")
            Task { @MainActor in
                let cfg = ConfigStore().config
                L10n.apply(cfg.ui.language)
                exit(await SelfTest.voiceRoundTrip(text: t, locale: explicitLocale ?? cfg.voice.resolvedLocale))
            }
            RunLoop.main.run()
        }
        if args.contains("--dump-tools") {
            // Exact tool definitions as sent to Chat Completions providers (for size/latency measurements).
            let specs = MainActor.assumeIsolated { ToolRegistry().specs() }
            let wire = OpenAICompatibleProvider.body(LLMRequest(model: "m", system: "", messages: [.user("x")], tools: specs),
                                                     vision: true, tools: true, jsonSchema: false)["tools"] ?? []
            if let d = try? JSON.data(wire) { FileHandle.standardOutput.write(d) }
            exit(0)
        }
        if args.contains("--debrief") {
            Task { @MainActor in exit(await CLI.debrief()) }
            RunLoop.main.run()
        }
        if let m = value(after: "--realtime-probe") {
            let base = value(after: "--base") ?? "https://api.openai.com/v1"
            let provider = value(after: "--provider") ?? "openai"
            Task { @MainActor in exit(await CLI.realtimeProbe(base: base, provider: provider, model: m)) }
            RunLoop.main.run()
        }
        if let t = value(after: "--act") {
            let yes = args.contains("--yes")
            Task { @MainActor in exit(await CLI.act(t, autoApproveNormal: yes)) }
            RunLoop.main.run()
        }
        if let t = value(after: "--watch-once") {
            let prev = value(after: "--prev")
            let image = value(after: "--image")
            Task { @MainActor in exit(await CLI.watchOnce(trigger: t, prev: prev, imagePath: image)) }
            RunLoop.main.run()
        }
        if args.contains("--share-curate") {
            Task { @MainActor in exit(await CLI.shareCurate()) }
            RunLoop.main.run()
        }
        if let t = value(after: "--leisure-probe") {
            Task { @MainActor in exit(await CLI.leisureProbe(t)) }
            RunLoop.main.run()
        }
        if let q = value(after: "--commons") {
            Task { @MainActor in exit(await CLI.commons(q)) }
            RunLoop.main.run()
        }
        if let p = value(after: "--image-gen") {
            Task { @MainActor in exit(await CLI.imageGen(p)) }
            RunLoop.main.run()
        }
        if let u = value(after: "--share-preview") {
            Task { @MainActor in exit(await CLI.sharePreview(u)) }
            RunLoop.main.run()
        }
        if let cmd = value(after: "--memory") {
            let arg = args.firstIndex(of: cmd).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
            Task { @MainActor in exit(await CLI.memory(cmd, arg)) }
            RunLoop.main.run()
        }
        if args.contains("--eval") {
            let opts = EvalRunner.Options.parse(args)
            Task { @MainActor in exit(await EvalRunner.run(opts)) }
            RunLoop.main.run()
        }
        if let n = value(after: "--replay") {
            Task { @MainActor in exit(await CLI.replay(limit: Int(n) ?? 50)) }
            RunLoop.main.run()
        }
        if let q = value(after: "--web-search") {
            Task { @MainActor in exit(await CLI.webSearch(q)) }
            RunLoop.main.run()
        }
        if let u = value(after: "--fetch-page") {
            Task { @MainActor in exit(await CLI.fetchPage(u)) }
            RunLoop.main.run()
        }
        if args.contains("--mcp") {
            Task { @MainActor in exit(await CLI.mcp()) }
            RunLoop.main.run()
        }
        if let q = value(after: "--ask") {
            let role: ModelRole = value(after: "--role") == "watcher" ? .watcher : .chat
            let screen = args.contains("--screen")
            Task { @MainActor in exit(await CLI.ask(q, screen: screen, role: role)) }
            RunLoop.main.run()
        }
        return false
    }
}
