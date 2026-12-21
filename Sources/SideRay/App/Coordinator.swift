import AppKit

/// Wires user-facing interaction: typed chat (Option+Space → transcript), voice (hold right ⌥ →
/// caption + TTS), double-tap explain, proactive remarks + reaction tracking, daily goal, review.
@MainActor
final class Coordinator {
    /// Her face (caption + chat window) and the conversation thread.
    let avatar = AvatarModel()
    let thread = ChatThreadStore()
    let caption: CaptionPanel
    let inputBar = InputBar()
    let imageBubble = ImageBubble()
    private let speechOut = SpeechOutput()
    private let speechIn = SpeechInput()
    private let ptt = PushToTalk()
    let conversation: Conversation
    private let configStore: ConfigStore
    private let perception: PerceptionHub
    private var escMonitor: Any?
    private var localEscMonitor: Any?
    private var bubbleClickMonitor: Any?
    private var voiceReplyDone = true
    private var replyID = 0
    private var speechMutedForReply = false
    private var captionDismissed = false
    /// Whether the full chat window is currently on screen (set by AppDelegate).
    var isChatWindowVisible: () -> Bool = { false }
    /// Test hook (SelfTest).
    var onTypedReplyFinished: ((String) -> Void)?

    weak var watcher: Watcher?
    private struct ActiveRemark { let remark: Watcher.Remark; let shownAt: Date; var reacted: Bool; var quoted = false }
    /// How long after a remark the user's next words are treated as a possible reply to it.
    static let replyWindow: TimeInterval = 180
    private var activeRemark: ActiveRemark?
    private var pendingRemark: (Watcher.Remark, Date)?
    private var goalAskedAt: Date?
    private let confirmPanel = ConfirmPanel()
    private let realtime = RealtimeVoice()
    private var pendingDebrief: (text: String, at: Date)?
    private var debriefRunning = false
    private var reviewRunning = false
    private var countdownCancelled = false
    private var countingDown = false
    static let engagementWindow: TimeInterval = 45

    init(configStore: ConfigStore, perception: PerceptionHub) {
        self.configStore = configStore
        self.perception = perception
        conversation = Conversation(configStore: configStore, perception: perception)
        caption = CaptionPanel(avatar: avatar)
        applyConfig(configStore.config)
        caption.onShow = { [weak self] in self?.updateBubbleClickMonitor() }
        caption.onHide = { [weak self] in
            guard let self else { return }
            self.updateBubbleClickMonitor()
            guard self.avatar.mood == .speaking || self.avatar.mood == .sharing else { return }
            if self.speechOut.isSpeaking || self.conversation.isBusy { return }
            self.avatar.mood = .idle
        }
        imageBubble.onVisibilityChange = { [weak self] _ in self?.updateBubbleClickMonitor() }
        conversation.threadContext = { [weak self] q in self?.thread.contextSummary(excludingQuestion: q) }
        conversation.prepareForInput = { [weak self] pid in await self?.inputBar.yieldFocus(to: pid) }
        conversation.finishInput = { [weak self] in self?.inputBar.reclaimAfterInput() }

        inputBar.onSubmit = { [weak self] q in self?.askTyped(q) }
        inputBar.onStop = { [weak self] in self?.cancelGeneration() }
        inputBar.onLayout = { [weak self] in
            guard let self else { return }
            self.caption.reanchor()
            self.imageBubble.reanchor(beside: self.caption.placement)
        }
        inputBar.onClose = { [weak self] in
            guard let self else { return }
            // Hide the dialog without interrupting any ongoing answer or speech.
            if !self.isUserBusy { self.flushPendingRemark() }
        }

        speechOut.onIdle = { [weak self] in
            guard let self, self.voiceReplyDone else { return }
            if (self.avatar.mood == .speaking || self.avatar.mood == .thinking || self.avatar.mood == .sharing),
               self.thread.pending == nil, !self.conversation.isBusy {
                self.avatar.mood = .idle
            }
            if self.caption.isVisible {
                self.caption.scheduleHide(after: self.configStore.config.ui.captionLingerSeconds)
            }
            self.flushPendingRemark()
        }
        speechIn.onPartial = { [weak self] t in self?.caption.show("🎙 " + t) }
        speechIn.onStatus = { [weak self] s in self?.caption.show(s) }

        ptt.onBegin = { [weak self] in self?.beginListening() }
        ptt.onEnd = { [weak self] in self?.endListening() }
        ptt.onCancel = { [weak self] in self?.speechIn.cancel(); self?.resetInFlight(); self?.caption.hide() }
        ptt.onDoubleTap = { [weak self] in self?.askVoice("", mode: .explain) }
        ptt.start()

        // Esc hides dialogs/bubbles (or cancels a tool countdown) without interrupting speech. Observed, not swallowed.
        escMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let isEsc = e.keyCode == 53
            MainActor.assumeIsolated { if isEsc { self?.dismissDialogs(fromClick: false) } }
        }
        localEscMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == 53 {
                MainActor.assumeIsolated {
                    guard let self, !self.inputBar.isFocused else { return }
                    self.dismissDialogs(fromClick: false)
                }
            }
            return e
        }
    }

    func applyConfig(_ cfg: SideRayConfig) {
        inputBar.maxLines = cfg.ui.transcriptMaxLines
        inputBar.refreshLanguage()
        speechOut.configure(locale: cfg.voice.resolvedLocale, identifier: cfg.voice.ttsVoiceIdentifier,
                            rate: cfg.voice.rate, cloud: Self.cloudTTS(cfg))
    }

    /// Resolve `voice.cloudTTS` to an endpoint + key (nil → local voice).
    static func cloudTTS(_ cfg: SideRayConfig) -> SpeechOutput.Cloud? {
        guard cfg.voice.usesCloud, let t = cfg.voice.cloudTTS, let pc = cfg.providers[t.provider],
              var base = pc.baseURL else { return nil }
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/audio/speech") else { return nil }
        return .init(url: url, key: KeyStore.apiKey(for: t.provider), headers: pc.headers ?? [:], tts: t)
    }

    /// Menu "声音" → speak a sample with the current voice settings.
    /// Latest keyframe for settings tests (nil when privacy rules block the screen).
    func latestFrameJPEG() -> Data? {
        guard !perception.privacy.isBlocked else { return nil }
        return perception.latestKeyframe?.jpeg
    }

    func previewVoice() {
        speechMutedForReply = false
        voiceReplyDone = true
        speechOut.begin()
        speechOut.feed(fullText: L10n.s("你好，我是 SideRay。git push 被拒了，先 pull 一下再推。",
                                        "Hi, I'm SideRay. Your git push was rejected — pull first, then push again."))
        speechOut.finish()
    }

    /// For the gate: is the user in the middle of their own interaction with SideRay?
    var isUserBusy: Bool {
        inputBar.isVisible || speechIn.isRunning || conversation.isBusy || realtime.isActive
            || (speechOut.isSpeaking && activeRemark == nil)
    }

    // MARK: Realtime (full-duplex voice)

    func toggleRealtime() {
        if realtime.isActive { realtime.stop(); return }
        let cfg = configStore.config
        let session: RealtimeSession
        do { session = try RealtimeFactory.make(config: cfg) } catch {
            caption.flash("⚠︎ \(error)", duration: 4); return
        }
        speechOut.stop()
        speechIn.cancel()
        confirmPanel.cancel()
        conversation.cancel()
        resetInFlight()
        let ctx = perception.context.current
        let privacy = perception.privacy   // includes sites learned to be private
        let context = Prompting.contextBlock(ctx, journal: [], privacy: privacy, hasImage: !privacy.isBlocked)
        let instructions = Persona.system() + "\n\n" + Persona.modeHint(.voice) + "\n\n" + context
        realtime.latestImage = { [weak self] in
            guard let self, !self.perception.privacy.isBlocked, let kf = self.perception.latestKeyframe,
                  Date().timeIntervalSince(kf.capturedAt) < 120 else { return nil }
            return kf
        }
        captionDismissed = false
        realtime.onCaption = { [weak self] t in
            guard let self, !self.captionDismissed else { return }
            self.caption.show(t)
        }
        realtime.onEnd = { [weak self] err in
            self?.captionDismissed = false
            if let err {
                self?.caption.flash(L10n.s("⚠︎ 实时对话结束：\(err)", "⚠︎ Realtime call ended: \(err)"), duration: 4)
            } else {
                self?.caption.flash(L10n.s("实时对话已结束", "Realtime call ended"))
            }
        }
        caption.show(L10n.s("🔴 连接中…", "🔴 Connecting…"))
        Task { await realtime.start(session: session, instructions: instructions) }
    }

    func toggleInputBar() {
        if !inputBar.isVisible, let d = pendingDebrief, Date().timeIntervalSince(d.at) < 1800 {
            pendingDebrief = nil
            showDocument(title: L10n.s("今日小结", "Daily Debrief"), body: d.text)
            return
        }
        if !inputBar.isVisible, let asked = goalAskedAt, Date().timeIntervalSince(asked) < 900 {
            goalAskedAt = nil
            inputBar.showPrompt(L10n.s("今天想搞定什么？（Enter 记下，Esc 跳过）",
                                       "What do you want to get done today? (Enter to save, Esc to skip)")) { [weak self] text in
                DailyGoalStore.write(text)
                self?.thread.add(.me, .goal, text: text)
                self?.caption.flash(L10n.s("记下了：\(text)", "Got it: \(text)"))
            }
            return
        }
        inputBar.toggle()
    }

    func flash(_ text: String) {
        guard !speechOut.isSpeaking, !speechIn.isRunning else { return }
        caption.flash(text)
    }

    /// Her docked figure moved: the speech bubble (and its picture) follow.
    func reanchorBubbles() {
        if inputBar.isVisible { inputBar.reanchor(); return }   // → onLayout moves the caption + picture too
        caption.reanchor()
        imageBubble.reanchor(beside: caption.placement)
    }

    /// Install the click-outside monitor only while a caption or image bubble is visible (zero idle overhead).
    private func updateBubbleClickMonitor() {
        let needed = caption.isVisible || imageBubble.isVisible
        if needed, bubbleClickMonitor == nil {
            bubbleClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismissDialogs(fromClick: true) }
            }
        } else if !needed, let m = bubbleClickMonitor {
            NSEvent.removeMonitor(m)
            bubbleClickMonitor = nil
        }
    }

    /// Hide dialog bubbles on Esc or clicking elsewhere — never interrupts speech.
    /// Pressing Esc on an active proactive remark also teaches the gates to back off on similar remarks.
    func dismissDialogs(fromClick: Bool) {
        if !fromClick {
            if countingDown { countdownCancelled = true; return }
            if inputBar.isVisible && !inputBar.holdOpen {
                inputBar.close()
                return
            }
            if speechIn.isRunning {
                speechIn.cancel()
                resetInFlight()
                caption.hide()
                return
            }
        } else {
            guard !speechIn.isRunning, !countingDown else { return }
        }
        let hadImage = imageBubble.isVisible
        guard caption.isVisible || hadImage else { return }
        if !fromClick, let a = activeRemark, !a.reacted, Date().timeIntervalSince(a.shownAt) < 120 {
            react(.dismissed)
        }
        captionDismissed = true
        imageBubble.hide()
        caption.hide()
    }

    /// Dedicated hotkey (`hotkeys.stopSpeech`): interrupt speech / realtime call immediately.
    func stopSpeaking() {
        if realtime.isActive {
            realtime.stop()
            return
        }
        if let a = activeRemark, !a.reacted, Date().timeIntervalSince(a.shownAt) < 120,
           (speechOut.isSpeaking || caption.isVisible || imageBubble.isVisible) {
            react(.dismissed)
        }
        speechMutedForReply = true
        voiceReplyDone = true
        speechOut.stop()
        if speechIn.isRunning {
            speechIn.cancel()
            caption.hide()
        }
        let viewingText = inputBar.isVisible || isChatWindowVisible()
        confirmPanel.cancel()
        if !viewingText && conversation.isBusy {
            conversation.cancel()
            resetInFlight()
        } else if !conversation.isBusy, thread.pending == nil,
                  avatar.mood == .speaking || avatar.mood == .listening || avatar.mood == .sharing {
            avatar.mood = .idle
        }
        if !isUserBusy { flushPendingRemark() }
    }

    // MARK: Proactive remarks

    /// Unified Friend-Mode share delivery: pops up & speaks the one-line summary + clickable detail card
    /// (respecting busy/meeting/night guards — silently drops to the chat inbox when busy, caption-only during meetings/night).
    func presentShare(_ item: ShareItem, onOpen: @escaping () -> Void) {
        if isUserBusy || caption.isVisible {
            thread.add(.her, .share, text: item.line, kind: .card, card: item, notify: true)
            return
        }
        captionDismissed = false
        speechMutedForReply = false
        activeRemark = ActiveRemark(
            remark: Watcher.Remark(
                decision: WatcherDecision(speak: true, urgency: .low, line: item.line, topic: item.topic,
                                          reason: item.why, needsDeepLook: false),
                logID: nil, isChat: true),
            shownAt: Date(), reacted: false
        )
        caption.show(item.line)
        avatar.mood = .sharing
        imageBubble.showCard(item, linger: 20, beside: caption.placement) { [weak self] in
            self?.caption.hide()
            onOpen()
        }
        thread.add(.her, .share, text: item.line, kind: .card, card: item, notify: false)
        let quietVoice = !configStore.config.ui.speakRemarks
            || MeetingDetector.inMeeting(perception.context.current)
            || perception.usage.isNight(Date())
        if quietVoice {
            caption.scheduleHide(after: configStore.config.ui.captionLingerSeconds + 4)
        } else {
            voiceReplyDone = true
            speechOut.begin()
            speechOut.feed(fullText: item.line)
            speechOut.finish()
        }
    }

    func present(_ remark: Watcher.Remark) {
        if remark.delivery == .inbox {
            // Silent background delivery: save into the chat thread with an unread dot, no popup or speech.
            if let img = remark.image {
                thread.add(.her, remark.isChat ? .chat : .remark, text: remark.decision.line, kind: .image,
                           imagePath: img.file.path, credit: img.credit, notify: true)
            } else {
                thread.add(.her, remark.isChat ? .chat : .remark, text: remark.decision.line, notify: true)
            }
            return
        }
        if isUserBusy || caption.isVisible {
            // Don't talk over the user; keep only urgent ones for when they're done.
            if remark.decision.urgency == .high { pendingRemark = (remark, Date()) }
            return
        }
        show(remark)
    }

    private func show(_ remark: Watcher.Remark) {
        captionDismissed = false
        speechMutedForReply = false
        activeRemark = ActiveRemark(remark: remark, shownAt: Date(), reacted: false)
        caption.show(remark.decision.line)
        avatar.mood = remark.image == nil ? .speaking : .sharing
        if let img = remark.image {
            imageBubble.show(img, beside: caption.placement)
            thread.add(.her, remark.isChat ? .chat : .remark, text: remark.decision.line, kind: .image,
                       imagePath: img.file.path, credit: img.credit)
        } else {
            thread.add(.her, remark.isChat ? .chat : .remark, text: remark.decision.line)
        }
        // Late at night by the user's own rhythm, or explicitly downgraded to captionOnly: captions only.
        if remark.delivery == .captionOnly || MeetingDetector.inMeeting(perception.context.current)
            || !configStore.config.ui.speakRemarks || perception.usage.isNight(Date()) {
            // Caption only; a tip is a longer line, so it lingers long enough to read.
            let extra = remark.isTip ? 4 + Double(remark.decision.line.count) / 8 : 2
            caption.scheduleHide(after: configStore.config.ui.captionLingerSeconds + extra)
        } else {
            voiceReplyDone = true
            speechOut.begin()
            speechOut.feed(fullText: remark.decision.line)
            speechOut.finish()
        }
        let id = remark.logID
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.engagementWindow) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let a = self.activeRemark, a.remark.logID == id, !a.reacted else { return }
                self.react(.ignored)
            }
        }
    }

    private func flushPendingRemark() {
        guard let (r, at) = pendingRemark else { return }
        pendingRemark = nil
        guard Date().timeIntervalSince(at) < 60, !isUserBusy else { return }
        show(r)
    }

    private func react(_ reaction: Reaction) {
        guard var a = activeRemark, !a.reacted else { return }
        a.reacted = true
        activeRemark = a
        watcher?.recordReaction(logID: a.remark.logID, topic: a.remark.decision.topic, reaction, chat: a.remark.isChat,
                                tip: a.remark.isTip)
    }

    /// The remark the user is probably answering (once per remark: afterwards it lives in the history).
    private func takeQuote() -> Prompting.QuotedRemark? {
        guard var a = activeRemark, !a.quoted else { return nil }
        let age = Date().timeIntervalSince(a.shownAt)
        guard age < Self.replyWindow else { return nil }
        a.quoted = true
        activeRemark = a
        var line = a.remark.decision.line
        if let img = a.remark.image {
            line += img.kind == .generate
                ? L10n.s("（同时画了一张图给用户：\(img.query)）", " (also drew an image for the user: \(img.query))")
                : L10n.s("（同时发了一张照片给用户：\(img.query)）", " (also sent a photo to the user: \(img.query))")
        }
        return .init(line: line, secondsAgo: Int(age))
    }

    /// User engaged right after a remark → it was useful.
    private func noteEngagement() {
        if let a = activeRemark, !a.reacted, Date().timeIntervalSince(a.shownAt) < Self.engagementWindow {
            react(.accepted)
        }
    }

    // MARK: Daily goal

    func maybeAskDailyGoal() {
        let cfg = configStore.config
        guard cfg.watcher.dailyGoalPrompt, !isUserBusy, !caption.isVisible else { return }
        let ctx = perception.context.current
        guard !MeetingDetector.inMeeting(ctx), !ctx.isFullscreen, ActivityMonitor.idleSeconds() < 5 else { return }
        let d = UserDefaults.standard
        let key = "dailyGoalAskedDay"
        // Did the last morning question get an answer? (Stops asking someone who never does — no setting.)
        let streak = DailyGoal.unanswered(current: d.integer(forKey: "dailyGoalUnanswered"), lastAskedDay: d.string(forKey: key),
                                          checkedDay: d.string(forKey: "dailyGoalCheckedDay"),
                                          goalDay: DailyGoal.modifiedDay(DailyGoalStore.url))
        d.set(streak.count, forKey: "dailyGoalUnanswered")
        d.set(streak.checked, forKey: "dailyGoalCheckedDay")
        guard DailyGoal.shouldAsk(now: Date(), lastAskedDay: d.string(forKey: key), goalWrittenToday: DailyGoalStore.writtenToday,
                                  unanswered: streak.count) else { return }
        d.set(DailyGoal.dayKey(Date()), forKey: key)
        goalAskedAt = Date()
        caption.show(L10n.s("早～今天有什么想搞定的吗？想说就按 ⌥Space",
                            "Morning! Anything you want to get done today? Press ⌥Space if you feel like telling me"))
        thread.add(.her, .goal, text: L10n.s("早～今天有什么想搞定的吗？", "Morning! Anything you want to get done today?"))
        caption.scheduleHide(after: 8)
    }

    // MARK: Daily debrief

    func runDebrief(manual: Bool) {
        guard !debriefRunning else { return }
        debriefRunning = true
        if manual { caption.show(L10n.s("🧾 正在写今日小结…", "🧾 Writing daily debrief…")) }
        Task {
            defer { debriefRunning = false }
            let r = await Debrief.generate(configStore: configStore, journal: perception.journal, log: watcher?.log)
            switch r {
            case .success(let text):
                thread.add(.her, .debrief, text: L10n.s("今日小结：\n", "Daily debrief:\n") + text, notify: !manual)
                if manual {
                    caption.hide()
                    showDocument(title: L10n.s("今日小结", "Daily Debrief"), body: text)
                } else {
                    pendingDebrief = (text, Date())
                    caption.show(L10n.s("今日小结写好了，按 ⌥Space 查看", "Daily debrief ready — press ⌥Space to read"))
                    caption.scheduleHide(after: 8)
                }
            case .failure(let e):
                if manual { caption.flash("⚠︎ \(e)", duration: 3) }
            }
        }
    }

    func maybeDebrief() {
        let key = "debriefDay"
        // When they wrap up for the day (learned end of work + switching to leisure), not at a fixed clock time.
        let window = Debrief.window(fallback: configStore.config.watcher.debriefTime, usage: perception.usage)
        guard Debrief.isDue(now: Date(), window: window, windingDown: watcher?.windingDown() ?? false,
                            lastDay: UserDefaults.standard.string(forKey: key)),
              !isUserBusy, !caption.isVisible, ActivityMonitor.idleSeconds() < 5,
              !MeetingDetector.inMeeting(perception.context.current) else { return }
        UserDefaults.standard.set(DailyGoal.dayKey(Date()), forKey: key)
        runDebrief(manual: false)
    }

    /// Read-only document in the transcript panel (selectable, copyable).
    private func showDocument(title: String, body: String) {
        if !inputBar.isVisible { inputBar.show() }
        inputBar.beginReply(question: title)
        inputBar.finishReply(body)
    }

    // MARK: Review (复盘)

    func runReview() {
        guard !reviewRunning else { return }
        reviewRunning = true
        caption.show(L10n.s("🧾 复盘中…", "🧾 Reviewing…"))
        Task {
            defer { reviewRunning = false }
            let result = await Review.run(configStore: configStore, log: watcher?.log)
            caption.hide()
            switch result {
            case .failure(let err):
                let a = NSAlert()
                a.messageText = L10n.s("复盘失败", "Review Failed")
                a.informativeText = "\(err)"
                NSApp.activate(); a.runModal()
            case .success(let report):
                let a = NSAlert()
                a.messageText = L10n.s("复盘：最近 7 天", "Review: Last 7 Days")
                a.informativeText = report.text
                if report.suggestions.isEmpty {
                    a.addButton(withTitle: L10n.s("好", "OK"))
                    NSApp.activate(); a.runModal()
                    return
                }
                a.addButton(withTitle: L10n.s("采纳这些建议", "Apply Suggestions"))
                a.addButton(withTitle: L10n.s("不用了", "Dismiss"))
                NSApp.activate()
                if a.runModal() == .alertFirstButtonReturn {
                    do {
                        try Review.apply(report.suggestions, configStore: configStore)
                        let n = report.suggestions.count
                        caption.flash(L10n.s("已采纳 \(n) 条建议", "Applied \(n) \(n == 1 ? "suggestion" : "suggestions")"))
                    } catch {
                        caption.flash(L10n.s("⚠︎ 写入失败：\(error)", "⚠︎ Failed to save: \(error)"))
                    }
                }
            }
        }
    }

    // MARK: Action approval

    /// normal → visible countdown, Esc cancels; high → explicit confirmation panel.
    func approve(_ risk: Risk, _ summary: String) async -> Bool {
        let cfg = configStore.config.actions
        switch risk {
        case .safe:
            return true
        case .high:
            inputBar.holdOpen = true
            defer { inputBar.holdOpen = false }
            let ok = await confirmPanel.ask(summary, timeout: cfg.confirmTimeoutSeconds, below: inputBar.isDocked ? nil : inputBar.frame)
            if !ok { caption.flash(L10n.s("已取消：\(summary)", "Cancelled: \(summary)")) }
            return ok
        case .normal:
            guard cfg.normalCountdownSeconds > 0 else { return true }
            countdownCancelled = false
            countingDown = true
            defer { countingDown = false }
            let secs = String(format: "%.1f", cfg.normalCountdownSeconds)
            caption.show(L10n.s("▶︎ \(secs)s 后：\(summary)（Esc 取消）", "▶︎ In \(secs)s: \(summary) (Esc to cancel)"))
            do { try await Task.sleep(for: .seconds(cfg.normalCountdownSeconds)) } catch { return false }
            if countdownCancelled { caption.flash(L10n.s("已取消", "Cancelled")); return false }
            if !voiceReplyDone || inputBar.isVisible { caption.hide(animated: false) }
            return true
        }
    }

    // MARK: Share cards

    /// "🔊 听" on a card.
    func speakAloud(_ text: String) {
        speechMutedForReply = false
        voiceReplyDone = true
        speechOut.stop()
        speechOut.begin()
        speechOut.feed(fullText: ReplyParts(text).lead)
        speechOut.finish()
    }

    /// "聊聊" on a card: open the input bar and ask about it (the card then lives in the conversation).
    func discuss(_ item: ShareItem) {
        if !inputBar.isVisible { inputBar.show() }
        askTyped(L10n.s("聊聊你发我的这个：《\(item.title)》\(item.url)\n（\(item.summary.prefix(200))）",
                        "Let's talk about what you shared: \"\(item.title)\" \(item.url)\n(\(item.summary.prefix(200)))"))
    }

    /// A cancelled answer gets no callback: clear what it left behind (a stuck "正在输入…", an animating face).
    private func resetInFlight() {
        thread.pending = nil
        if avatar.mood != .idle { avatar.mood = .idle }
    }

    /// Explicit "Stop generating" button from the chat window or input bar.
    func cancelGeneration() {
        replyID += 1
        let partial = thread.pending?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        confirmPanel.cancel()
        conversation.cancel()
        speechOut.stop()
        voiceReplyDone = true
        thread.pending = nil
        if !partial.isEmpty {
            thread.add(.her, .answer, text: partial)
        }
        if inputBar.isVisible {
            inputBar.finishReply(nil, error: L10n.s("已停止生成", "Generation stopped"))
        }
        avatar.mood = .idle
        if !isUserBusy { flushPendingRemark() }
    }

    /// First-run welcome after onboarding finishes: glance at the screen so the user sees SideRay come alive.
    func welcomeFirstLook() {
        guard !isUserBusy else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isUserBusy else { return }
                self.askVoice("", mode: .explain)
            }
        }
    }

    // MARK: Chat window

    /// A message typed in the chat window: answered into the thread (not the quick input bar).
    func sendFromThread(_ q: String) {
        resetInFlight()
        noteEngagement()
        thread.add(.me, .question, text: q)
        if let cmd = PaceCommand.parse(q), let reply = watcher?.applyPaceCommand(cmd) {
            thread.add(.her, .note, text: reply)
            return
        }
        if Review.isMuteCommand(q) { muteLastRemark(); thread.add(.her, .note, text: L10n.s("好。", "Got it.")); return }
        let speak = configStore.config.ui.speakAnswers
        replyID += 1
        let rid = replyID
        speechMutedForReply = false
        if speak {
            voiceReplyDone = false
            speechOut.begin()
        }
        thread.pending = ""
        avatar.mood = .thinking
        conversation.ask(q, mode: .typed, replyingTo: takeQuote(), handlers: .init(
            onDelta: { [weak self] full in
                guard let self, self.replyID == rid else { return }
                self.thread.pending = full
                self.avatar.mood = .speaking
                if speak && !self.speechMutedForReply {
                    self.speechOut.feed(fullText: ReplyParts(full, streaming: true).lead)
                }
            },
            onFinish: { [weak self] full in
                guard let self, self.replyID == rid else { return }
                self.thread.pending = nil
                self.thread.add(.her, .answer, text: full)
                self.voiceReplyDone = true
                if speak && !self.speechMutedForReply {
                    self.speechOut.finish()
                } else {
                    self.avatar.mood = .idle
                    if !self.isUserBusy { self.flushPendingRemark() }
                }
            },
            onError: { [weak self] err in
                guard let self, self.replyID == rid else { return }
                self.voiceReplyDone = true
                self.thread.pending = nil
                self.avatar.mood = .idle
                self.thread.add(.her, .note, text: "⚠︎ \(err)")
            },
            onTool: { [weak self] line in
                guard let self, self.replyID == rid else { return }
                self.thread.pending = line
                self.avatar.mood = .thinking
            },
            approve: { [weak self] risk, summary in await self?.approve(risk, summary) ?? false }
        ))
    }

    // MARK: Typed

    private func askTyped(_ q: String) {
        resetInFlight()
        noteEngagement()
        if let cmd = PaceCommand.parse(q), let reply = watcher?.applyPaceCommand(cmd) {
            thread.add(.me, .question, text: q)
            thread.add(.her, .note, text: reply)
            inputBar.close()
            caption.flash(reply, duration: 2.5)
            return
        }
        if Review.isMuteCommand(q) { muteLastRemark(); inputBar.close(); return }
        let speak = configStore.config.ui.speakAnswers
        replyID += 1
        let rid = replyID
        speechMutedForReply = false
        if speak {
            voiceReplyDone = false
            speechOut.begin()
        }
        inputBar.beginReply(question: q)
        thread.add(.me, .question, text: q)
        avatar.mood = .thinking
        conversation.ask(q, mode: .typed, replyingTo: takeQuote(), handlers: .init(
            onDelta: { [weak self] full in
                guard let self, self.replyID == rid else { return }
                self.inputBar.updateReply(full)
                if !self.speechMutedForReply {
                    self.avatar.mood = .speaking
                    if speak { self.speechOut.feed(fullText: ReplyParts(full, streaming: true).lead) }
                } else if self.inputBar.isVisible {
                    self.avatar.mood = .speaking
                }
            },
            onFinish: { [weak self] full in
                guard let self, self.replyID == rid else { return }
                self.thread.add(.her, .answer, text: full)
                self.inputBar.finishReply(full)
                self.voiceReplyDone = true
                if speak && !self.speechMutedForReply {
                    self.speechOut.finish()
                } else {
                    self.avatar.mood = .idle
                    if !self.isUserBusy { self.flushPendingRemark() }
                }
                self.onTypedReplyFinished?(full)
            },
            onError: { [weak self] err in
                guard let self, self.replyID == rid else { return }
                self.voiceReplyDone = true
                self.avatar.mood = .idle
                self.inputBar.finishReply(nil, error: err)
                self.onTypedReplyFinished?("ERROR: " + err)
            },
            onTool: { [weak self] line in
                guard let self, self.replyID == rid else { return }
                self.inputBar.noteStatus(line)
                self.avatar.mood = .thinking
            },
            approve: { [weak self] risk, summary in await self?.approve(risk, summary) ?? false }
        ))
    }

    private func muteLastRemark() {
        guard let a = activeRemark, Date().timeIntervalSince(a.shownAt) < 600 else {
            caption.flash(L10n.s("好", "OK"))
            return
        }
        if a.reacted {
            // Already counted (e.g. as accepted because they started talking) → upgrade to muted.
            watcher?.recordReaction(logID: a.remark.logID, topic: a.remark.decision.topic, .muted,
                                    chat: a.remark.isChat, tip: a.remark.isTip)
        } else {
            react(.muted)
        }
        caption.flash(a.remark.isChat
                      ? L10n.s("好，今天不闲聊了", "Got it, no more small talk today")
                      : L10n.s("好，「\(a.remark.decision.topic)」今天不再提", "Got it, won't mention \"\(a.remark.decision.topic)\" today"))
    }

    // MARK: Voice

    private func beginListening() {
        captionDismissed = false
        speechMutedForReply = false
        speechOut.stop()
        confirmPanel.cancel()
        conversation.cancel()
        resetInFlight()
        avatar.mood = .listening
        caption.show(L10n.s("🎙 在听…", "🎙 Listening…"))
        Task {
            do {
                try await speechIn.start(locale: configStore.config.voice.resolvedLocale)
            } catch {
                if self.avatar.mood == .listening { self.avatar.mood = .idle }
                caption.show("⚠︎ \(error)")
                caption.scheduleHide(after: 3)
            }
        }
    }

    private func endListening() {
        Task {
            let text = await speechIn.stop()
            guard !text.isEmpty else { avatar.mood = .idle; caption.flash(L10n.s("没听清", "Didn't catch that")); return }
            if let cmd = PaceCommand.parse(text), let reply = watcher?.applyPaceCommand(cmd) {
                thread.add(.me, .question, text: text)
                thread.add(.her, .note, text: reply)
                avatar.mood = .idle
                caption.flash(reply, duration: 2.5)
                return
            }
            if Review.isMuteCommand(text) { avatar.mood = .idle; muteLastRemark(); return }
            noteEngagement()
            askVoice(text, mode: .voice)
        }
    }

    private func askVoice(_ q: String, mode: ReplyMode) {
        resetInFlight()
        let quote = mode == .explain ? nil : takeQuote()
        replyID += 1
        let rid = replyID
        speechMutedForReply = false
        captionDismissed = false
        speechOut.begin()
        voiceReplyDone = false
        activeRemark = nil
        caption.show(mode == .explain ? L10n.s("👀 看一下…", "👀 Taking a look…") : "💭 " + q)
        thread.add(.me, .question, text: mode == .explain ? L10n.s("👀 帮我看一眼屏幕", "👀 Take a look at my screen") : q)
        avatar.mood = .thinking
        conversation.ask(q, mode: mode, replyingTo: quote, handlers: .init(
            onDelta: { [weak self] full in
                guard let self, self.replyID == rid else { return }
                let lead = ReplyParts(full, streaming: true).lead
                guard !lead.isEmpty else { return }
                if !self.speechMutedForReply {
                    self.avatar.mood = .speaking
                    self.speechOut.feed(fullText: lead)
                }
                if !self.captionDismissed { self.caption.show(lead) }
            },
            onFinish: { [weak self] full in
                guard let self, self.replyID == rid else { return }
                self.thread.add(.her, .answer, text: full)
                let parts = ReplyParts(full)
                if !self.captionDismissed {
                    // The caption can't be clicked: the details wait in the chat window.
                    self.caption.show(parts.details == nil ? parts.lead
                                      : parts.lead + L10n.s("（详情在聊天窗口）", " (details in the chat window)"))
                }
                self.voiceReplyDone = true
                if !self.speechMutedForReply {
                    self.speechOut.finish()   // onIdle schedules the fade once speech ends
                } else {
                    self.avatar.mood = .idle
                    if self.caption.isVisible {
                        self.caption.scheduleHide(after: self.configStore.config.ui.captionLingerSeconds)
                    }
                    if !self.isUserBusy { self.flushPendingRemark() }
                }
            },
            onError: { [weak self] err in
                guard let self, self.replyID == rid else { return }
                self.avatar.mood = .idle
                self.voiceReplyDone = true
                self.speechOut.stop()
                if !self.captionDismissed {
                    self.caption.show("⚠︎ " + err)
                    self.caption.scheduleHide(after: 4)
                }
            },
            onTool: { [weak self] line in
                guard let self, self.replyID == rid else { return }
                if !self.captionDismissed { self.caption.show(line) }
                self.avatar.mood = .thinking
            },
            approve: { [weak self] risk, summary in await self?.approve(risk, summary) ?? false }
        ))
    }
}

enum DailyGoalStore {
    static var url: URL { Paths.memoryDir.appendingPathComponent("today.md") }
    static var writtenToday: Bool { DailyGoal.isFromToday(url) }

    static func write(_ text: String, now: Date = Date()) {
        let body = "# \(DailyGoal.dayKey(now))\n- \(text.trimmingCharacters(in: .whitespacesAndNewlines))\n"
        try? Data(body.utf8).write(to: url, options: .atomic)
    }
}
