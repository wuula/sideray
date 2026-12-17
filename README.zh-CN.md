<p align="center"><img src="docs/icon.png" width="128" alt="SideRay"></p>

<h1 align="center">SideRay</h1>

<p align="center"><b>开源的 macOS 主动式 AI 伙伴。</b><br>
一直看着你的屏幕，该说的时候先开口；你开口让她做，她就动手。<br>
像<i>贾维斯</i>，又像一个会在你点“发送”<i>之前</i>提醒你有错字的朋友。</p>

<p align="center"><a href="README.md">English</a> · <b>简体中文</b></p>

<p align="center">原生 Swift · 零第三方依赖 · 空闲时 CPU ≈0%、内存约 20MB · 模型随你选</p>

<p align="center">🚧 <b>Alpha 阶段</b>：日常可以用，但难免有粗糙的地方，版本之间设置也可能变化。非常欢迎<a href="https://github.com/wuula/sideray/issues">反馈问题</a>。</p>

<p align="center"><b>当助手</b><br><sub>发现报错、忘加的附件、偏离今天的目标 · 先问后做，帮你清理文件</sub></p>
<p align="center"><img src="docs/media/demo-zh.gif" width="880" alt="SideRay 发现 npm 依赖冲突、邮件忘加附件、偏离今天的目标，再先问后做地清理下载文件夹"></p>

<p align="center"><b>当搭子</b><br><sub>忙完的空当带张图闲聊一句 · 照你的兴趣找来的东西，安静地放在聊天里 · 按住右 ⌥ 直接问屏幕上的内容</sub></p>
<p align="center"><img src="docs/media/demo-friend-zh.gif" width="880" alt="朋友模式：忙完后带图闲聊一句、聊天里放着给你找的分享、按住右 ⌥ 问屏幕上的图表"></p>

---

## 为什么做 SideRay

2026 年 12 月，OpenAI 发布了 **Skydive**：模型能看到整个桌面，并实时操控你的 Mac。它的核心是“替你做事”。

SideRay 做的是这个想法的另一半：一个**一直在看、会主动开口、敢纠正你**的伙伴。用一句话、出声说完就安静下来。她也能替你动手，但只在你要求的时候。

- 🖥️ **看得见你在做什么**：事件驱动地读取屏幕和辅助功能信息（不是一直推视频流）；密码管理器、无痕窗口、敏感网站一律不截图。
- 🗣️ **主动说，只说一句**：终端报错、偏离今天的目标、要发出去的消息里有错字。内置“打断预算”，大多数时候她选择不说话；按 Esc，她就知道这类话要少说。
- 📅 **每天的节奏**：早上问你今天最重要的一件事（“偏离目标”就是拿它来比），傍晚给你写一份今日小结。
- 🎙️ **随时问**：`⌥Space` 打字提问，按住右 `⌥` 说话，双击右 `⌥` 让她“看一眼”屏幕。
- 🛠️ **需要时替你动手**：Shell、AppleScript、快捷键、辅助功能点击，优先用脚本，不搞慢吞吞的“看图-点击”循环。删除、发送这类操作要你确认；微信、QQ 等默认只读，只帮你写草稿。
- 💬 **朋友模式（可选）**：在合适的空档随口聊一句、分享她觉得你会感兴趣的东西；你专注工作时不打扰。
- 🧠 **记得你（可选）**：记下你的计划、在做的项目、提到过的人，只存在你的 Mac 上。
- 🫧 **桌面上的她**：屏幕边上的小形象，平时静止，只在听、想、说的时候动。**可以换成你自己的图片或动图。**
- 🔌 **模型随你选**：Claude、OpenAI、Gemini，以及任何 OpenAI 兼容接口（DeepSeek、OpenRouter、本地 Ollama / MLX）。看屏幕用快模型，对话用聪明的模型。可选实时语音（OpenAI Realtime）和实时画面（Gemini Live）。
- 🧩 **MCP**：MCP server 的配置格式和 Claude Desktop 一致（日历、文件……），现成的 server 直接能用。

## 截图

<table>
<tr>
<td width="38%" valign="top"><img src="docs/media/chat-zh.png" alt="聊天窗口：她主动说的话、你的提问和她做了什么，都在一条记录里"><br><sub><b>一条记录</b>：她发现了什么、你问了什么、她做了什么。</sub></td>
<td valign="top"><img src="docs/media/settings-zh.png" alt="设置：模型页"><br><sub><b>模型随你选</b>：任何服务都能接，看屏幕用快的，对话用聪明的。</sub><br><br><img src="docs/media/confirm-zh.png" alt="高风险命令的确认面板"><br><sub><b>危险操作等你点头</b>：删除、发送一律先问你。</sub></td>
</tr>
</table>

> 演示动图和截图由 `scripts/make-demo.sh` 生成：在一个用代码画出来的 Mac 桌面上，用 SideRay 的真实界面按剧本演示，不含任何真实屏幕内容。

## 安装

需要 **macOS 26** 和 **Apple 芯片**的 Mac。

1. 在 [Releases](../../releases) 下载最新的 `SideRay-x.y.z.dmg`，把 SideRay 拖进“应用程序”。
2. **第一次打开会被 macOS 拦下**：SideRay 没有经过 Apple 公证（公证需要每年付费的开发者账号）。放行方法：
   - 双击打开，看到“无法验证开发者”时点“完成”；
   - 打开 **系统设置 → 隐私与安全性**，拉到最下面，点 SideRay 旁边的 **仍要打开**，输入密码确认。
   - 只需要一次。所有版本都用同一张证书签名，**以后更新不用重新授权**。
3. 按引导授权 **屏幕录制**、**辅助功能**（语音提问还需要麦克风和语音识别）。
4. 点菜单栏的小圆脸 → **设置… → 模型**，选服务并填 API Key。

> 想确认下载的文件没被动过：`shasum -a 256 -c SideRay-x.y.z.dmg.sha256`；确认它确实由本仓库的 GitHub Actions 构建：`gh attestation verify SideRay-x.y.z.dmg --repo wuula/sideray`。

界面语言自动跟随 macOS（**简体中文**和 **English**），也可以随时在 **设置 → 通用 → 语言** 里切换。

## 快捷键

| 按键 | 作用 |
|---|---|
| `⌥Space` | 打字提问 |
| 按住右 `⌥` | 说话 |
| 双击右 `⌥` | 让她“看一眼”屏幕 |
| `⌃⌥P` | 暂停 / 恢复观察 |
| `⌃⌥Space` | 实时语音通话（开启后才有） |
| `Esc` | 关掉她刚说的话，这类话以后少说 |

快捷键都可以在设置里改。其他功能也都在设置里，每个可选功能旁边都有 **?**，写清楚是什么、需要什么、花多少钱、哪些数据会离开你的 Mac。最好的了解方式就是打开它到处看看。

## 费用

SideRay 本身免费，模型费用用你自己的 Key 直接付给模型服务商。

- **看屏幕**：每看一次就是调用一次“主动开口”用的模型，带一张缩小的截图。时机是切换 App、终端报错、发送消息前，以及你在用电脑时每 10 分钟一次。两次之间至少隔 10 秒，离开 2 分钟后就停止；主动说的话每小时最多 4 句。
- 看屏幕建议用**便宜、快的视觉模型**（关掉思考），聪明的模型留给对话。
- 可选功能有各自的费用（写在各自的 **?** 里）。实时语音和实时画面是持续计费的，比其他所有功能都贵得多。

## 隐私

SideRay 会看你的屏幕，所以这一节请认真看：

- **发给谁**：截图和屏幕上的文字只发给**你自己配置的模型服务**（用你的 API Key），不经过任何 SideRay 的服务器，SideRay 根本没有服务器。
- **不截什么**：设置 → 隐私里可以列出不截图的 App（密码管理器默认已排除）、敏感网站和无痕窗口关键词；命中时这一帧在发送前就被丢弃。
- **存在哪**：所有数据都在本机 `~/.sideray/`（配置、聊天记录、活动时间线、记忆）。API Key 存在 `~/.sideray/keys.json`（权限 0600）。文字时间线按你设置的天数自动清理；截图从不落盘。
- **不想被看**：`⌃⌥P` 随时暂停观察；暂停时菜单栏的小圆脸会闭上眼睛。

## 换形象

设置 → 通用 → 形象 → **选择图片…**，字幕、聊天窗口和桌面上的形象会一起换。透明背景的正方形 PNG 效果最好。

还可以给每个状态（在听、在想、在说……）放不同的图，支持 **GIF、APNG、动态 WebP** 动图。文件怎么命名、有什么建议，点形象设置旁边的 **?** 查看。

## 卸载

1. 从菜单栏小圆脸退出 SideRay，把它从“应用程序”拖进废纸篓。
2. 删除数据：`rm -rf ~/.sideray`
3. 如果想收回权限：`tccutil reset ScreenCapture com.sideray.app && tccutil reset Accessibility com.sideray.app`（或者在 系统设置 → 隐私与安全性 里删掉 SideRay）。

## 从源码构建

只需要 Command Line Tools（Swift 6.2+），不需要 Xcode。

```bash
git clone https://github.com/wuula/sideray.git && cd sideray
scripts/create-dev-cert.sh      # 一次性：本机自签名证书，重新构建后权限不丢
scripts/build-app.sh            # → build/SideRay.app
open build/SideRay.app
```

- 测试：`scripts/test.sh`
- 改图标：编辑 `scripts/make-icon.swift`，运行 `scripts/make-icon.sh`。

## 参与贡献

欢迎提 Issue 和 PR。开发环境、工具链的坑、不用 GUI 的自检命令和项目约定见 [CONTRIBUTING.md](CONTRIBUTING.md)（英文）。

<details>
<summary><b>发布（维护者）</b></summary>

1. 一次性：`scripts/create-release-cert.sh` 生成固定的发布证书（私钥放在仓库外的 `~/.sideray-release/`，**务必备份**，换证书会让所有用户重新授权一次），按提示把它加到仓库的 Actions secrets：`MACOS_CERT_P12`、`MACOS_CERT_PASSWORD`。
2. 每次发布：`git tag v0.2.0 && git push origin v0.2.0`。GitHub Actions 会测试、构建、签名、打 DMG、生成构建来源证明，并创建一个**草稿** Release，检查后点 Publish。
3. 本地也可以打包：`SIDERAY_SIGN_IDENTITY="SideRay Release" SIDERAY_VERSION=0.2.0 scripts/build-app.sh && scripts/make-dmg.sh`。

</details>

## 参考与致敬

SideRay 学习了这些产品里大家最喜欢的能力，也记住了大家讨厌的地方：

| 参考 | SideRay 学到了什么 |
|---|---|
| **贾维斯 JARVIS**（钢铁侠） | 最初的愿景：一直在身边、懂上下文、像人一样跟你说话的助手。 |
| **OpenAI Skydive** | 模型看得见桌面、能操控 Mac。SideRay 的不同：主动建议优先，加上屏幕遮挡区，以及脚本优先、分风险等级确认的工具调用。 |
| **Tolan**、**微软 Copilot 的 Mico** | 用非人类、简洁、有表情的形象，而不是拟真的人像；由伙伴主动带话题，而不只是回答问题。 |
| **Nomi** / **Replika** | 陪伴类产品用户最看重的是“被记住”和稳定的性格 → 长期记忆、固定人设、能接着上次的话聊。 |
| **ChatGPT Pulse** | 提前准备好的卡片，可以一键带进对话（“聊聊这个”），并根据你的反应自动减少。 |
| **Claude Desktop** | MCP server 的配置格式。 |
| **OpenAI Realtime** / **Gemini Live** | 可选的低延迟语音对话和实时画面。 |
| **Clippy 曲别针** 📎 | 反面教材：没人叫就跳出来。SideRay 的桌面形象从不自己移动或说话，每一句主动的话都要过“打断预算”。 |

> SideRay 是独立的开源项目，与上述公司和产品没有关联，也未获得其认可。所有商标归各自所有者。

## 许可证

[MIT](LICENSE)
