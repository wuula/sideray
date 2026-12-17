import Foundation

/// Text behind the "?" buttons: what a setting does, what it needs, what it costs, what leaves the machine.
struct SettingsHelp: Equatable {
    let title: String
    let text: String

    static var realtimeVoice: SettingsHelp {
        SettingsHelp(
            title: L10n.s("实时语音是什么", "What is Realtime Voice?"),
            text: L10n.s("""
            开启后，按快捷键（默认 ⌃⌥Space）开始一段像打电话一样的对话，再按一次结束。

            和默认方式的区别：默认是“按住说话 → 本机转文字 → 模型回答 → 合成语音”，大约 3 秒才开始回答。实时语音把你的声音直接送进模型，它边听边想、直接用声音回答，通常不到 1 秒就开口；你说话时它会立刻停下来听你说。

            需要：支持 Realtime 接口的 OpenAI 官方 API Key（或兼容的服务），模型例如 gpt-realtime。普通的文字中转一般不支持。

            费用：按音频时长计费，比文字对话贵得多；对话开着就一直在计费，用完记得再按一次快捷键结束。

            隐私：对话期间麦克风的声音会实时上传；你开始说话时会附上当前屏幕的一帧（被隐私规则挡住的画面不会发）。

            关闭时不会占用这个快捷键。
            """, """
            When enabled, press the shortcut (default ⌃⌥Space) to start a live phone-call-style conversation; press it again to hang up.

            How it differs from default voice: default is push-to-talk → on-device STT → LLM reply → TTS (~3s latency). Realtime streams your audio straight to the model so it responds in under 1 second and stops immediately when you interrupt.

            Requires: an OpenAI API key (or compatible service) supporting the Realtime API, e.g. gpt-realtime. Plain text proxies usually don't support it.

            Cost: billed by audio duration, significantly more expensive than text chat. Billing runs for the entire call — remember to press the shortcut again to end it.

            Privacy: microphone audio streams continuously during a call; a frame of your current screen is attached when you start speaking (blocked screens are never sent).

            When turned off, this shortcut is not registered.
            """))
    }

    static var avatar: SettingsHelp {
        SettingsHelp(
            title: L10n.s("换形象", "Custom Avatar"),
            text: L10n.s("""
            字幕旁、聊天窗口和桌面上的小形象都会一起换成你选的图。

            最简单：点“选择图片…”选一张图。透明背景的 PNG 效果最好；普通照片会自动裁成圆形。图片会复制到 ~/.sideray/avatar/，原图删掉也没关系。

            想让她不同状态长得不一样：点“…”→“打开形象文件夹”，按状态放图片，文件名是
            idle（平时）、listening（在听）、thinking（在想）、speaking（在说）、sharing（给你看东西）、sleeping（暂停观察时）
            扩展名可以是 png / jpg / gif / heic / webp。只有 idle 是必须的，缺的状态用 idle 那张，再加上统一的动效（在听时有光环、在想时轻轻摇、在说时跟着起伏）。放好后点“…”→“重新载入”。

            会动的图（GIF、APNG、动态 WebP）在对应状态下循环播放，比如 speaking.gif 做一个张嘴的循环。为了不占 CPU，平时她是静止的：idle 动图只在鼠标停在桌面形象上时播放。
            建议：正方形、透明背景、256–512px、1–3 秒的无缝循环。图片只在本机使用，不会上传。
            """, """
            Replaces the figure shown next to captions, in the chat window, and on your desktop.

            Quickest way: click "Choose Image…" to pick a picture. Transparent PNGs work best; regular photos are automatically cropped to a circle. The file is copied to ~/.sideray/avatar/, so you can delete the original.

            Per-mood artwork: click "…" → "Open Avatar Folder" and place images named:
            idle, listening, thinking, speaking, sharing, sleeping
            Supported extensions: png, jpg, gif, heic, webp. Only idle is required; missing moods fall back to idle with subtle built-in motion. Click "…" → "Reload" once files are in place.

            Animated images (GIF, APNG, animated WebP) loop during their mood (e.g. speaking.gif). To keep idle CPU near zero, she stays still when idle — an animated idle image only plays while hovered.
            Tip: square, transparent background, 256–512px, 1–3s seamless loop. Images stay local and are never uploaded.
            """))
    }

    static var companion: SettingsHelp {
        SettingsHelp(
            title: L10n.s("朋友模式是什么", "What is Friend Mode?"),
            text: L10n.s("""
            平时 SideRay 只在有用的时候开口（报错、跑偏、发送前的错字）。打开朋友模式后，它还会在合适的空档随口和你聊一句：接着之前聊过的事问问后来怎么样了，对你刚做完、正在看的东西说句看法，或者猜猜你此刻在想什么（只用问句）。

            什么时候：你离开一会儿刚回来、连续忙了很久刚歇下来，以及平均每 45 分钟一次的随机时机。它会先判断值不值得说，大多数时候会选择不说。开会、全屏、打字时，以及 23:00–09:00，都不闲聊。

            分寸：每次闲聊至少隔 30 分钟，每天最多 6 次（可以在“闲聊频率”里调）；你没理它，下次就隔得更久；按 Esc 隔得更久；说“闭嘴”就当天不再闲聊。它不会说“在忙什么呢”这类空话，不会评判你，也不会让你内疚。

            接话：它说完 3 分钟内你回话（打字或语音），它知道你在回哪一句。

            费用：每个闲聊时机调用一次主动开口用的模型（带一张截图），每小时大约 1–3 次，和平时看屏幕的费用相当。

            隐私：和主动开口一样，只用当前屏幕和最近活动；被隐私规则挡住的画面不会发送。
            """, """
            Normally SideRay only speaks when something is useful (errors, goal drift, typos before sending). With Friend Mode on, she also drops an occasional casual remark at natural pauses — following up on earlier chats, reacting to something you just finished, or tossing out a light question.

            When: returning after being away, taking a break after long focus, or an occasional ambient moment (~45 min mean). She decides whether anything is actually worth saying and stays quiet most of the time. Never chats during deep focus (20+ min), meetings, fullscreen, typing, or 23:00–09:00.

            Restraint: at least 30 min apart and up to 6 times a day by default (adjustable). Ignored remarks back off automatically; Esc backs off faster; saying "shut up" mutes small talk for the rest of the day. No hollow check-ins, no judging, no guilt trips.

            Follow-ups: reply by typing or voice within 3 minutes and she knows which remark you're answering.

            Cost: one watcher model call (with a screenshot) per candidate moment (~1–3/hour), similar to normal watching.

            Privacy: same rules as watching — blocked apps, sensitive sites, and private windows are never sent.
            """))
    }

    static var memory: SettingsHelp {
        SettingsHelp(
            title: L10n.s("长期记忆是什么", "What is Long-Term Memory?"),
            text: L10n.s("""
            开启后，SideRay 会把关于你的事记下来：在做的项目、近期计划和截止日期、你提到的人、兴趣和偏好、你自己说过的心情。以后聊天和闲聊时，它会带上和当前话题最相关的几条，能接着问“那个方案后来过了吗？”。

            什么时候记：一段对话结束（安静 10 分钟）后整理一次；打开“从浏览记录中学习”后，每天第一次用电脑时，根据前一天的窗口标题推断兴趣和在做的事。计划默认 30 天后忘掉（有日期的到期就忘），心情 3 天后忘掉。

            不会记：密码、账号、证件号、银行卡、具体金额、健康和疾病、性取向、宗教、政治立场、地址电话、别人的隐私。

            随时可以在这一页看到它记了什么，逐条删除、手动添加，或者全部清除。

            费用：每段对话结束后调用一次对话模型，浏览记录每天一次。

            隐私：记忆只保存在本机 ~/.sideray/memory/facts.json。整理时，那段对话（或前一天去掉无痕和被排除内容后的窗口标题）会发给你配置的对话模型；平时每次只把几条相关的记忆随提问一起发出。
            """, """
            When enabled, SideRay remembers things about you: ongoing projects, upcoming plans and deadlines, people you mention, interests, preferences, and moods you explicitly shared. Future chats and casual remarks pull in only the most relevant facts.

            When it updates: once after a conversation ends (10 min quiet); and, if "Learn from browsing" is on, once a day from yesterday's non-private window titles. Plans expire after 30 days by default (or on their due date); moods expire after 3 days.

            Never stored: passwords, accounts, IDs, bank cards, exact finances, health/medical info, sexual orientation, religion, politics, addresses/phones, or other people's private details.

            You can inspect, add, delete individual items, or clear everything on this page anytime.

            Cost: one chat-model call per finished conversation, plus one per day for browsing summary.

            Privacy: stored only on your Mac at ~/.sideray/memory/facts.json. During extraction, the conversation (or sanitized window titles) is sent to your configured chat model; later turns only include a few relevant facts.
            """))
    }

    static var shares: SettingsHelp {
        SettingsHelp(
            title: L10n.s("分享有意思的东西是什么", "What is Share Interesting Finds?"),
            text: L10n.s("""
            开启后，SideRay 偶尔会根据它记得的你的兴趣（长期记忆），找一篇文章或一个视频留给你，像朋友随手发来一个链接。

            不打扰：不会弹出来，只在菜单栏图标上加一个小圆点；点菜单里的“SideRay 给你留的…”查看。每张卡片都写着为什么发给你；视频可以直接在卡片里播放，“🔊 听”会读给你听，“聊聊”会把它带进对话。

            分寸：每天最多 2 条，两条至少隔 4 小时；23:00–09:00 不发。2 天没打开、或者点了 👎，就隔得更久；点了 👎 的话题以后会避开。卡片 3 天没送出就作废，收件箱只保留 14 天，不会越攒越多。

            内容从哪来：先让模型根据你的兴趣想几个搜索词，再去维基百科和 Hacker News 搜，由模型从真实的搜索结果里挑一条；链接都会实际打开验证，打不开的不会给你。

            需要：打开朋友模式和长期记忆。

            费用：大约每 6 小时准备一次，每次调用两次对话模型。

            隐私：发给维基百科和 Hacker News 的只有通用关键词（例如“围棋 死活题”），程序会拦下包含网址、邮箱、长数字的搜索词；你的记忆、浏览记录和屏幕内容不会发给它们。打开卡片里的视频或图片时，会像浏览器一样访问对应的网站。
            """, """
            When enabled, SideRay occasionally finds an article or video related to your remembered interests and leaves it in a quiet inbox — like a friend dropping a link.

            Unintrusive: no popups, just a small dot on the menu bar icon. Open "Shared by SideRay…" to see cards. Every card explains why it's for you; videos play inline, "🔊 Listen" reads it aloud, and "Discuss" brings it into chat.

            Restraint: at most 2 per day, at least 4 hours apart, never during 23:00–09:00. Leaving cards unopened for 2 days or clicking 👎 slows delivery; disliked topics are avoided. Undelivered cards expire in 3 days and the inbox only keeps 14 days.

            Where links come from: your model generates generic search terms, SideRay searches Wikipedia and Hacker News, your model picks from real hits, and SideRay fetches each URL to verify it loads before showing it.

            Requires: Friend Mode and Long-Term Memory.

            Cost: curates roughly every 6 hours (two chat-model calls per run).

            Privacy: only short generic keywords are sent to Wikipedia and Hacker News (URLs, emails, and long numbers are filtered out). Your memory, browsing history, and screen never leave for search engines. Opening a card loads that site like a browser.
            """))
    }

    static var chatImages: SettingsHelp {
        SettingsHelp(
            title: L10n.s("闲聊时发图片是什么", "What is Pictures in Small Talk?"),
            text: L10n.s("""
            开启后，朋友模式的闲聊偶尔会带一张图：聊到你的兴趣时给你看一张好照片；如果在“模型”页配置了 AI 画图，它也可能画一张小图逗你。图出现在字幕下方，点一下用“预览”打开大图，按 Esc 和字幕一起收起；同时会存进菜单栏的“SideRay 给你留的”，错过了也能找到。

            分寸：大多数闲聊不带图，每天最多 3 张。它不会画你本人、真实存在的人，也不会发自己的“自拍”。

            网络照片从哪来：维基共享资源（Wikimedia Commons），图下方会标出作者和许可证。找到后会先让模型看一眼，确认和它想发的内容一致才用；找不到或者对不上，就只说那句话。

            费用：网络照片多一次很小的看图判断；AI 画图按你的画图服务计费（通常每张几分到几毛钱）。

            隐私：发给维基共享资源的只有通用的英文关键词；发给画图服务的只有画面描述，不含你的屏幕、记忆和浏览记录。图片保存在本机 ~/.sideray/images/，14 天后自动删除。
            """, """
            When enabled, Friend Mode remarks can occasionally include a picture — a real photo related to your interests, or an AI drawing if you configured Image Generation under Models. Pictures appear under the caption (click to open in Preview, Esc to dismiss) and are also saved in "Shared by SideRay".

            Restraint: most remarks have no picture; capped at 3 per day. Never generates images of you, real people, or "selfies".

            Where web photos come from: Wikimedia Commons, with author and license attribution. Every photo is verified by the vision model first; if it doesn't match, only the text line is shown.

            Cost: web photos add one small vision check; AI drawings are billed by your image provider.

            Privacy: only generic English keywords go to Wikimedia Commons, and only the scene prompt goes to the image provider — never your screen, memory, or browsing history. Stored locally at ~/.sideray/images/ and pruned after 14 days.
            """))
    }

    static var imageGen: SettingsHelp {
        SettingsHelp(
            title: L10n.s("AI 画图是什么", "What is AI Image Generation?"),
            text: L10n.s("""
            给“闲聊时发图片”加上“自己画一张”的能力。打开后填写画图服务，闲聊时它偶尔会把想到的画面画出来发给你。

            需要：一个兼容 OpenAI 图片接口（POST /images/generations）的服务，例如 OpenAI（模型 gpt-image-1）或者支持这个接口的中转、国内服务（填它们的 Base URL 和模型 ID）。尺寸默认 1024x1024，有的服务需要别的写法，按服务的文档填。返回 base64 或图片链接都可以。

            点“测试”会真的画一张咖啡的小图，显示耗时和预览，用来确认配置正确（会产生一次画图费用）。

            费用：按画图服务计费，通常每张几分到几毛钱；每天最多 3 张。

            隐私：只把画面描述发给画图服务。Key 和其他服务一样保存在本机 ~/.sideray/keys.json。
            """, """
            Lets "Pictures in small talk" generate custom drawings when a scene fits the remark.

            Requires: an OpenAI-compatible image endpoint (POST /images/generations), such as OpenAI (gpt-image-1) or a compatible relay. Default size is 1024x1024; adjust if your provider expects another format. Both base64 and URL responses work.

            Clicking "Test" generates a small sample coffee illustration to verify your setup (incurs one image-generation charge).

            Cost: billed by your image provider; capped at 3 pictures per day.

            Privacy: only the scene description is sent to the image provider. API keys are stored locally in ~/.sideray/keys.json.
            """))
    }

    static var liveScreen: SettingsHelp {
        SettingsHelp(
            title: L10n.s("实时画面是什么", "What is Live Vision?"),
            text: L10n.s("""
            开启后，SideRay 和 Gemini 之间保持一条长连接。屏幕每次发生明显变化，就把那一帧推进去；要判断“该不该开口”时，只发一句很短的话。

            好处：模型手里已经有最近的几帧画面，不用每次重新上传提示词和截图，所以判断更快；它还能看出前后变化（比如你刚关掉了什么、刚改了哪里）。

            什么时候发：只在画面变化时推送，画面不动就什么都不发；空闲 2 分钟后连接会自动断开，下次画面变化时自动续上。

            出问题怎么办：连不上、超时、或者这个模型不支持文字回答，都会自动退回默认方式，不影响主动开口。可以先点“测试”确认能用。

            需要：Google AI Studio 的 Gemini API Key。

            费用：每推送一帧都按图片计费，画面变化越频繁越多，比默认方式贵。

            隐私：画面会持续上传到 Google；“不截图的 App”、敏感网站、无痕窗口、暂停观察时都不会推送。
            """, """
            When enabled, SideRay maintains a persistent connection to Gemini Live. Whenever the screen changes significantly, the new frame is pushed into the session; deciding whether to speak then takes just a tiny text prompt.

            Benefits: the model already holds recent frames, so decisions are faster and can spot before/after changes (e.g. you just closed a dialog or fixed a line).

            When frames are sent: only on significant screen changes (nothing sent while idle); the connection closes automatically after 2 minutes idle and reconnects on the next change.

            Fallback: if it disconnects, times out, or fails, SideRay automatically falls back to the standard watcher without interrupting proactive advice. Use "Test" to verify.

            Requires: a Gemini API key from Google AI Studio.

            Cost: billed per pushed frame — more active screens cost more than the default watcher.

            Privacy: frames stream to Google; excluded apps, sensitive sites, private windows, and paused mode are never pushed.
            """))
    }
}
