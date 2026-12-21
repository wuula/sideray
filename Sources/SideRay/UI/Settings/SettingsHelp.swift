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

    static var webAccess: SettingsHelp {
        SettingsHelp(
            title: L10n.s("联网是什么", "What is Web Access?"),
            text: L10n.s("""
            开启后，你问到最新的事（新闻、版本、价格、天气）、发给她一个链接，或者她对某个事实拿不准时，她会自己上网查完再回答。只在你主动提问时才会联网，主动提醒和闲聊不会。

            怎么搜：默认用免费的 Exa 搜索，不用注册也不用 Key。免费额度按网络出口 IP 计算，如果你的代理节点是很多人共用的，可能会被限流。这时可以填一个 Exa Key（在 exa.ai 免费注册），或者在下面配置一个“联网模型”当备用。

            读网页：直接从你的 Mac 打开网页、提取正文，不经过第三方；只有网站拒绝访问时，才改用 Exa 代为读取。

            费用：免费搜索不花钱。搜到的内容会作为文字交给对话模型，所以那一轮会多用一些 token。

            隐私：搜索词（模型根据你的问题写的一句话）会发给 Exa；读不到的网页，其地址会发给 Exa。截图、屏幕内容和记忆都不会发出去。本机和局域网地址一律不读。
            """, """
            When on, she looks things up before answering when you ask about something recent (news, versions, prices, weather), send her a link, or she isn't sure of a fact. Only for questions you ask — proactive remarks and small talk never go online.

            Searching: free Exa search by default — no sign-up, no key. The free quota is per network exit IP, so a proxy node shared by many people can get rate-limited. If that happens, add an Exa key (free sign-up at exa.ai) or set up a "web-capable model" below as a backup.

            Reading pages: fetched directly from your Mac and reduced to text, no third party involved; only when a site refuses does Exa read it instead.

            Cost: free search costs nothing. Results are passed to the chat model as text, so that turn uses more tokens.

            Privacy: the search query (one sentence the model writes from your question) goes to Exa; the address of a page that couldn't be read directly goes to Exa. Screenshots, screen contents and memories are never sent. Local and LAN addresses are never fetched.
            """))
    }

    static var webModel: SettingsHelp {
        SettingsHelp(
            title: L10n.s("联网模型是什么", "What is a Web-Capable Model?"),
            text: L10n.s("""
            有些模型自带联网搜索，比如 OpenAI 的 GPT 系列（通过 Responses 接口的 web_search 工具）。打开后，搜索就交给这个模型：它自己上网查，整理成带来源的结论，再交给对话模型来回答你。对话模型不用换。

            什么时候用：免费搜索经常被限流，或者你想要更好的搜索质量。只填好、不打开时，它是免费搜索被限流时的备用。

            需要：支持 OpenAI Responses 接口（POST /responses）和 web_search 工具的服务。OpenAI 官方支持；中转要看它会不会转发这个工具。点“测试”就能知道，模型没有真的去搜会直接提示。DeepSeek 经中转一般不支持。

            费用：每次搜索调用一次这个模型，按它的价格计费，可能还另有搜索费；也更慢，通常要 5–15 秒。

            隐私：搜索词会发给这个服务。
            """, """
            Some models can search the web themselves, e.g. OpenAI's GPT models via the Responses API's web_search tool. When on, searches go to that model: it looks things up and returns a sourced summary, which your chat model then answers from. Your chat model stays the same.

            When to use it: free search keeps getting rate-limited, or you want better results. Filled in but switched off, it's the backup when free search is rate-limited.

            Requires: a service supporting the OpenAI Responses API (POST /responses) with the web_search tool. OpenAI does; a relay may or may not pass the tool through — "Test" tells you, and says so if the model didn't actually search. DeepSeek through a relay usually doesn't.

            Cost: one call to this model per search at its price, possibly plus a search fee; slower too, usually 5–15 seconds.

            Privacy: search queries go to this service.
            """))
    }

    static var mcp: SettingsHelp {
        SettingsHelp(
            title: L10n.s("MCP 是什么", "What is MCP?"),
            text: L10n.s("""
            MCP（Model Context Protocol）是给 AI 接外部工具的通用标准。很多软件和社区都提供现成的 MCP 服务，比如读写日历、查 GitHub、操作 Notion、搜文档。接上之后，你让她做相关的事时，她就能用这些工具。

            推荐的 Context7（编程文档）和 DeepWiki（GitHub 仓库问答）免费、不用 Key，点“加上”就行。

            添加别的：点“添加…”，粘贴以下任意一种：
            · Claude Desktop、Cursor 等配置里的 JSON（{"mcpServers": {…}}）
            · 一个服务地址（https://…）
            · 一条启动命令，例如 npx -y @modelcontextprotocol/server-filesystem ~/Documents
            本机命令需要先装好对应的运行环境（npx 要 Node.js，uvx 要 uv）。

            权限：
            · 只读：只用标明只读的工具，直接执行
            · 每次询问：每次调用都要你确认
            · 自动：按工具自己声明的风险处理，普通操作倒计时后执行，危险操作要你确认
            “只读”的服务在关掉“允许操作电脑”时也能用。

            轻量：平时不连接任何服务，她第一次用到某个服务时才连，闲置 10 分钟自动断开（本机命令的进程也会关掉）。工具很多时（超过 15 个），她先按关键词找工具再调用，不会每次提问都带上全部工具说明。

            搜索：服务里有搜索工具（例如 Tavily、Brave 的 MCP）时，可以在上面“搜索方式”里选“MCP 服务”，让她用它代替免费 Exa。

            费用：SideRay 不收费，但服务本身可能需要它自己的 Key 或者付费。

            隐私：她调用工具时，参数（可能含有你的问题或屏幕上的文字）会发给这个服务。本机命令以你的身份运行，能访问你能访问的所有文件，所以只添加你信任的服务。
            """, """
            MCP (Model Context Protocol) is the common standard for plugging tools into AI. Many apps and communities ship ready-made MCP servers — calendars, GitHub, Notion, doc search and more. Once connected, she can use those tools when you ask her to do something related.

            The suggested Context7 (library docs) and DeepWiki (GitHub repo Q&A) are free and need no key — just click Add.

            Others: click "Add…" and paste any of:
            · the JSON from Claude Desktop, Cursor, etc. ({"mcpServers": {…}})
            · a server address (https://…)
            · a launch command, e.g. npx -y @modelcontextprotocol/server-filesystem ~/Documents
            Local commands need their runtime installed (Node.js for npx, uv for uvx).

            Permissions:
            · Read-only: only tools marked read-only, run directly
            · Ask every time: every call needs your confirmation
            · Automatic: follows each tool's declared risk — normal actions run after a countdown, dangerous ones need confirmation
            Read-only servers work even with "Allow actions" off.

            Lightweight: no server is connected until she first uses it, and each disconnects after 10 idle minutes (local processes are closed too). With many tools (over 15) she looks tools up by keyword before calling one, instead of every question carrying all their descriptions.

            Search: if a server has a search tool (e.g. Tavily's or Brave's MCP), pick "MCP server" under "Search with" above to use it instead of free Exa.

            Cost: free in SideRay; a server may need its own key or subscription.

            Privacy: when she calls a tool, its arguments (which may include your question or text on screen) go to that server. Local commands run as you and can reach every file you can — only add servers you trust.
            """))
    }

    static var avatar: SettingsHelp {
        SettingsHelp(
            title: L10n.s("形象", "Avatar"),
            text: L10n.s("""
            和她互动：点一下聊天，拖动换位置，右键更多。鼠标放上去她会看你，在她身上来回蹭 = 摸摸头。

            加一套形象：点“添加…”选图片，或者直接把图片拖到形象列表里、拖到桌面上的她身上。透明背景的 PNG 最好看，不透明的图会裁成圆形。去背景：访达里右键图片 →“快速操作”→“移除背景”。

            切换：在这里点一下，或者右键桌面上的她 →“换个形象”。可以存很多套，随时换回来；右键某一套可以删除（移到废纸篓）。

            不同状态的样子：选中一套自己的形象后，下面每个状态一格，点一下或把图拖进格子。空着的状态用“平时”那张，GIF 等动图会在对应状态下循环播放。也可以拖进一个文件夹，里面的图按文件名对应状态：
            idle 平时 · listening 在听 · thinking 在想 · speaking 在说
            sharing 分享 · sleeping 暂停 · happy 被摸头

            每套形象是 ~/.sideray/avatars/ 下的一个文件夹，在访达里改过之后点“…”→“重新载入”。建议正方形、256–512px。图片只在本机使用。
            """, """
            Interacting: click to chat, drag to move, right-click for more. She looks at your pointer; rub it back and forth over her to pet her.

            Add a look: click "Add…" and pick pictures, or drop pictures onto the list or onto her on the desktop. Transparent PNGs look best; opaque images are cropped to a circle. To remove a background: right-click the image in Finder → Quick Actions → Remove Background.

            Switch: click a look here, or right-click her on the desktop → "Change Avatar". Keep as many as you like; right-click one to move it to the Trash.

            Per-mood pictures: with one of your looks selected, each mood has a slot below — click it or drop a picture on it. Empty moods use Idle; animated GIFs loop during their mood. You can also drop a folder whose pictures are named by mood:
            idle · listening · thinking · speaking
            sharing · sleeping (paused) · happy (petted)

            Each look is a folder in ~/.sideray/avatars/; after editing it in Finder use "…" → "Reload". Square, 256–512px works best. Images stay on your Mac.
            """))
    }

    static var avatarIdleMotion: SettingsHelp {
        SettingsHelp(
            title: L10n.s("平时偶尔动一下", "Move a little when idle"),
            text: L10n.s("""
            打开（动态）：桌面上的她每隔 4–10 秒在原地做个小动作：内置形象眨眼、瞄一眼、呼吸、蹦一下；自己的形象播一遍 idle 动图（GIF / APNG，最长 4 秒）。自己的形象只有静态图时不动——想让她动，把“平时”那格换成动图。她不会离开原位，也不会出声。

            关闭（静态）：平时完全静止，只在听、想、说的时候，或者鼠标碰到她时才动。

            什么时候不动：她被挡住、在别的桌面空间、暂停观察、正在说话，或者鼠标在她身上的时候。

            开销：大约多占单核 0.5% 左右的 CPU，内存基本不变；关掉后不留任何定时器。
            """, """
            On (lively): every 4–10 seconds she does a small gesture in place — the built-in character blinks, glances, breathes or hops; your own look plays its idle animation once (GIF / APNG, up to 4 s). A look with only still pictures stays still — make the Idle slot an animated picture to bring her to life. She never leaves her spot or makes a sound.

            Off (still): completely still until she's listening, thinking or speaking, or your pointer touches her.

            Skipped while she's covered, on another space, paused, talking, or under the pointer.

            Cost: roughly 0.5% of one CPU core, no extra memory to speak of; when off, no timer runs at all.
            """))
    }

    static var tips: SettingsHelp {
        SettingsHelp(
            title: L10n.s("技术建议是什么", "What are Technical Tips?"),
            text: L10n.s("""
            看到你经常写代码（一周里有好几天在用编辑器、终端），这一项会自己打开；你手动开关过就按你的来。打开后，SideRay 除了提醒报错和风险，还会像坐在你旁边的技术高手一样主动给建议：能直接替换的更好写法、命令或工具，代码和配置里还没报错的隐患，你在查资料或反复试错时直接推荐一个方案，屏幕上看得出漏了某一步（比如改了表结构却没迁移）时点出来。

            什么时候：你在写代码、敲命令时停下手十几秒（在看或在想），或者在编辑器和搜索、文档、AI 对话之间来回切了好几次（像是卡住了）。它会先判断有没有具体、靠谱的建议，没有就不说；空泛的话（加注释、写测试、注意安全）一律不说。

            频率：不用设置。每条建议都会被打一个价值分，刚说过、或者你最近按过 Esc，门槛就自动提高；你接了话或照着做了，门槛就降低。按 Esc 的那个话题一天内不再提。和提醒一样按“主动提醒时朗读”的设置朗读（开会时只显示字幕）。

            接话：字幕出现后直接回“展开”就详细讲；回“帮我改”可以让它动手（普通风险的操作仍然要你确认）。

            费用：每个时机调用一次主动开口用的模型（带一张截图）。忙的时候大约每小时几次到十几次。

            隐私：和主动开口一样，只用当前屏幕和最近活动；被隐私规则挡住的画面不会发送；聊天、邮件窗口里不会给建议。
            """, """
            Turns itself on once she sees you write code (an editor or terminal on several days a week); once you flip it yourself, your choice sticks. With this on, SideRay doesn't just flag errors and risks — she offers suggestions like an expert sitting next to you: a better API, command, or tool you can drop in; pitfalls in code or config that haven't failed yet; a concrete recommendation when you're researching or trial-and-erroring; a step you visibly skipped (say, a schema change with no migration).

            When: you pause for a dozen seconds while coding or in the terminal (reading or thinking), or you bounce between the editor and search, docs, or AI chat several times (looking stuck). She only speaks when she has something concrete and reliable — never generic advice like "add comments" or "write tests".

            Frequency: no setting. Each tip gets a value score; the bar rises right after a tip or when you've pressed Esc recently, and drops when you reply or act on one. A topic you Esc stays quiet for a day. Read aloud like reminders when "speak proactive remarks" is on (captions only during meetings).

            Follow-ups: reply "go on" for details, or "fix it" to let her act (normal-risk steps still need your confirmation).

            Cost: one watcher model call (with a screenshot) per moment. A few to a dozen or so per busy hour.

            Privacy: same rules as watching — blocked apps, sensitive sites, and private windows are never sent; no tips in chat or mail windows.
            """))
    }

    static var companion: SettingsHelp {
        SettingsHelp(
            title: L10n.s("朋友模式是什么", "What is Friend Mode?"),
            text: L10n.s("""
            默认打开。除了在有用的时候提醒你（报错、跑偏、发送前的错字），她还会在合适的空档随口和你聊一句，不一定和工作有关：接着之前聊过的事问问后来怎么样了，对你刚做完、正在看的东西说句看法，快到节日节气时顺口提一句，或者猜猜你此刻在想什么（只用问句）。

            什么时候：你离开一会儿刚回来、连续忙了很久刚歇下来，以及平均每 45 分钟一次的随机时机。它会先判断值不值得说，大多数时候会选择不说。开会、全屏、打字时不闲聊；你连续专心工作 20 分钟以上也不随机搭话——但如果你忙的时候也常接她的话，她就知道你不介意，不再刻意回避（你按 Esc 就又会收着）。深夜（按你自己的作息算，不是固定时间）照样陪你，只是只显示字幕、不出声，也聊得少一些。

            分寸：频率和安静时段都不用设置，跟着你的反应走。起步是两次闲聊至少隔 30 分钟、每天最多 6 次；你接了话，它就聊得勤一些（间隔最短到 10 分钟，当天次数也会多几次）；没回话不要紧，不会因此疏远你；按 Esc 它就隔得更久；说“闭嘴”就当天不再闲聊。它不会说“在忙什么呢”这类空话，不会评判你，也不会让你内疚。

            接话：它说完 3 分钟内你回话（打字或语音），它知道你在回哪一句。

            费用：每个闲聊时机调用一次主动开口用的模型（带一张截图），每小时大约 1–3 次，和平时看屏幕的费用相当。

            隐私：和主动开口一样，只用当前屏幕和最近活动；被隐私规则挡住的画面不会发送。
            """, """
            On by default. Besides speaking up when something is useful (errors, goal drift, typos before sending), she drops an occasional casual remark at natural pauses — not necessarily about work: following up on earlier chats, reacting to something you just finished, mentioning a festival or season coming up, or tossing out a light question.

            When: returning after being away, taking a break after long focus, or an occasional ambient moment (~45 min mean). She decides whether anything is actually worth saying and stays quiet most of the time. Never chats during meetings, fullscreen, or typing; after 20+ min of steady focus she doesn't start small talk either — unless you often reply to her while busy, in which case she stops holding back (an Esc puts it back). Late at night (by your own rhythm, not a fixed time) she still keeps you company, captions only and less often.

            Restraint: no pace or quiet-hours setting — it follows your reactions. She starts at 30 min apart and up to 6 a day; when you reply she chats more often (down to 10 min apart, a few more a day). Not replying is fine — she won't drift away; Esc makes her back off; saying "shut up" mutes small talk for the rest of the day. No hollow check-ins, no judging, no guilt trips.

            Follow-ups: reply by typing or voice within 3 minutes and she knows which remark you're answering.

            Cost: one watcher model call (with a screenshot) per candidate moment (~1–3/hour), similar to normal watching.

            Privacy: same rules as watching — blocked apps, sensitive sites, and private windows are never sent.
            """))
    }

    static var memory: SettingsHelp {
        SettingsHelp(
            title: L10n.s("长期记忆是什么", "What is Long-Term Memory?"),
            text: L10n.s("""
            默认打开（只存在本机）。SideRay 会把关于你的事记下来：在做的项目、近期计划和截止日期、你提到的人、兴趣和偏好、你自己说过的心情。以后聊天和闲聊时，它会带上和当前话题最相关的几条，能接着问“那个方案后来过了吗？”。

            什么时候记：一段对话结束（安静 10 分钟）后整理一次；打开“从浏览记录中学习”后，每天第一次用电脑时，根据前一天的窗口标题推断兴趣和在做的事。计划默认 30 天后忘掉（有日期的到期就忘），心情 3 天后忘掉。

            不会记：密码、账号、证件号、银行卡、具体金额、健康和疾病、性取向、宗教、政治立场、地址电话、别人的隐私。

            随时可以在这一页看到它记了什么，逐条删除、手动添加，或者全部清除。

            费用：每段对话结束后调用一次对话模型，浏览记录每天一次。

            隐私：记忆只保存在本机 ~/.sideray/memory/facts.json。整理时，那段对话（或前一天去掉无痕和被排除内容后的窗口标题）会发给你配置的对话模型；平时每次只把几条相关的记忆随提问一起发出。
            """, """
            On by default (stored only on your Mac). SideRay remembers things about you: ongoing projects, upcoming plans and deadlines, people you mention, interests, preferences, and moods you explicitly shared. Future chats and casual remarks pull in only the most relevant facts.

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

            呈现方式：有合适的内容时，会像随口闲聊一样弹出气泡、说一句摘要并附上一张可点击详情卡片，同时存入聊天记录和收件箱（在聊天窗口右上角菜单打开“SideRay 给你留的…”也能回看）。开会或深夜时只显示字幕不出声，你正在忙时则静默存入聊天记录。每张卡片都写着为什么发给你；视频可以直接在卡片里播放，“🔊 听”会读给你听，“聊聊”会把它带进对话。

            分寸：每天最多 2 条，两条至少隔 4 小时；安静时段（默认 23:00–09:00）不发。2 天没打开、或者点了 👎，就隔得更久；点了 👎 的话题以后会避开。卡片 3 天没送出就作废，收件箱只保留 14 天，不会越攒越多。

            内容从哪来：先让模型根据你的兴趣想几个搜索词，再去维基百科和 Hacker News 搜，由模型从真实的搜索结果里挑一条；链接都会实际打开验证，打不开的不会给你。

            需要：打开朋友模式和长期记忆。

            费用：大约每 6 小时准备一次，每次调用两次对话模型。

            隐私：发给维基百科和 Hacker News 的只有通用关键词（例如“围棋 死活题”），程序会拦下包含网址、邮箱、长数字的搜索词；你的记忆、浏览记录和屏幕内容不会发给它们。打开卡片里的视频或图片时，会像浏览器一样访问对应的网站。
            """, """
            When enabled, SideRay occasionally finds an article or video related to your remembered interests and leaves it in a quiet inbox — like a friend dropping a link.

            How it appears: when something fits, SideRay pops up a one-line summary with a clickable detail card (spoken aloud unless you're in a meeting or late at night, and saved silently to the thread if you're busy). You can also revisit cards via the chat window's "Shared by SideRay…" menu. Every card explains why it's for you; videos play inline, "🔊 Listen" reads it aloud, and "Discuss" brings it into chat.

            Restraint: at most 2 per day, at least 4 hours apart, never during quiet hours (default 23:00–09:00). Leaving cards unopened for 2 days or clicking 👎 slows delivery; disliked topics are avoided. Undelivered cards expire in 3 days and the inbox only keeps 14 days.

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
            开启后，朋友模式的闲聊偶尔会带一张图：聊到你的兴趣时给你看一张好照片；如果在“模型”页配置了 AI 画图，它也可能画一张小图逗你。图出现在字幕下方，点一下用“预览”打开大图，按 Esc 和字幕一起收起；同时会存进聊天记录与收件箱，错过了也能找到。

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
