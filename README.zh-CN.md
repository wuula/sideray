<p align="center"><img src="docs/icon.png" width="128" alt="SideRay"></p>

<h1 align="center">SideRay</h1>

<p align="center"><b>开源的 macOS 主动式 AI 伙伴。</b><br>
一直看着你的屏幕，该说的时候先开口；你开口让她做，她就动手。<br>
像<i>贾维斯</i>，又像一个会在你点“发送”<i>之前</i>提醒你漏加附件的朋友。</p>

<p align="center"><a href="README.md">English</a> · <b>简体中文</b></p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B_(Apple_Silicon)-111827?style=flat-square&logo=apple&logoColor=white" alt="macOS 15+ Apple Silicon">
  <img src="https://img.shields.io/badge/Swift_6-零第三方依赖-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6 零第三方依赖">
  <img src="https://img.shields.io/badge/空闲占用-~20_MB_%2F_0%25_CPU-0F766E?style=flat-square" alt="空闲占用 ~20 MB / 0% CPU">
  <a href="https://github.com/wuula/sideray/releases"><img src="https://img.shields.io/github/v/release/wuula/sideray?style=flat-square&color=2563EB" alt="Latest Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-4B5563?style=flat-square" alt="MIT License"></a>
</p>

<p align="center"><b>41 秒真机实录（带语音）</b><br><sub>终端报错提醒 · 邮件漏附件拦截 · 语音清理高危确认 · 实时热切动图形象 · 脱屏闲聊与兴趣卡片 · 统一聊天记录</sub></p>

https://github.com/user-attachments/assets/07eaaae5-0e56-4347-ae45-ba2133106240

<details>
<summary><b>更多脚本演示动图</b></summary>
<br>
<p align="center"><b>当助手</b><br><sub>发现 npm 依赖冲突、忘加的附件、偏离今天的目标 · 先问后做，帮你清理下载文件夹</sub></p>
<p align="center"><img src="docs/media/demo-zh.gif" width="840" alt="SideRay 助手模式演示"></p>
<p align="center"><b>当搭子</b><br><sub>忙完的空当闲聊一句 · 照你的兴趣找来的分享 · 按住右 ⌥ 直接问屏幕上的内容</sub></p>
<p align="center"><img src="docs/media/demo-friend-zh.gif" width="840" alt="SideRay 朋友模式演示"></p>
</details>

---

## 为什么做 SideRay

2026 年 12 月，OpenAI 发布了 **Skydive**：模型能看到整个桌面，并实时操控你的 Mac。它的核心是“替你做事”。

SideRay 做的是这个想法的另一半：一个**一直在看、会主动开口、敢纠正你**的伙伴。用一句话、出声说完就安静下来。她也能替你动手，但只在你要求的时候。

| | SideRay | 常见 Electron AI 应用 | 传统网页/侧边栏聊天 |
|---|---|---|---|
| **资源占用** | 原生 Swift 6 · 零依赖 · 空闲约 20 MB | 400–800 MB 内存 · Chromium | 浏览器标签页 |
| **交互方式** | 该开口时主动出声提醒，说完不打扰 | 等你手动发指令 | 等你复制粘贴截图 |
| **操控 Mac** | 脚本优先（Shell / AppleScript / AX）+ 分级风险确认 | 慢吞吞的看图-点击循环 | 无 |
| **隐私与成本** | 自带 Key / 本地 Ollama & MLX · 每日预算上限 · 无服务器 | 云端订阅 / 遥测 | 云端账号 |

### 核心能力

- 🖥️ **看得见你在做什么**：事件驱动地读取屏幕和辅助功能信息（不是一直推视频流）；密码管理器、无痕窗口、敏感网站一律不截图。
- 🗣️ **主动说，只说一句**：终端报错、偏离今天的目标、要发出去的消息漏加附件或有错字。默认开启高频主动模式——觉得话密时随时对她说一句「少说点」或「写代码时别闲聊」就能收紧节奏。
- 📅 **每天的节奏**：早上问你今天最重要的一件事（“偏离目标”就是拿它来比），傍晚给你写一份今日小结。
- 🎙️ **随时问**：`⌥Space` 打字提问，按住右 `⌥` 说话，双击右 `⌥` 让她“看一眼”屏幕。
- 🛠️ **需要时替你动手**：Shell、AppleScript、快捷键、辅助功能点击，优先用脚本，不搞慢吞吞的“看图-点击”循环。加固的风险策略会拦截删除、内联解释器（`python -c`、`node -e`）、子 Shell、外发上传等高危操作并等你确认；微信、QQ 等默认只读，只帮你写草稿。
- 💬 **朋友模式（可选）**：脱屏随口闲聊和兴趣分享统一为“弹出气泡 + 语音摘要 + 可点击详情卡片”。点开或接话会让节奏更热络；只有你主动说「少说点」才会降频，不会因为没点开或按 `Esc` 偷偷变冷淡。
- 🧠 **记得你（可选）**：记下你的计划、在做的项目、提到过的人，只存在你的 Mac 本机。
- 🫧 **桌面上的她**：屏幕边上的小形象，平时静止，只在听、想、说的时候动。**支持随时热切换自定义 PNG 或 GIF / APNG / 动态 WebP。**
- 🔌 **模型随你选**：内置 **OpenAI、Anthropic、Gemini、DeepSeek、OpenRouter、Ollama、LM Studio** 一键预设与自动拉取模型列表；看屏幕用快模型（关思考），对话用聪明模型。可选实时语音（OpenAI Realtime）和实时画面（Gemini Live）。
- 📊 **费用可控、过程透明**：内置每日调用量与 Token 统计 + 后台观察预算上限（超限自动暂停看屏，不影响你手动聊天）；设置里可查看**最近 30 条观察记录**（她看到了什么、为什么没说话）、聊天支持 Markdown / 一键复制代码 / `⌘F` 搜索 / 停止生成，以及自动脱敏的诊断报告导出。
- 🧩 **MCP**：MCP server 的配置格式和 Claude Desktop 一致（日历、文件……），现成的 server 直接能用。

## 截图

<table>
<tr>
<td width="38%" valign="top"><img src="docs/media/chat-zh.png" alt="聊天窗口：她主动说的话、你的提问和她做了什么，都在一条记录里"><br><sub><b>一条记录</b>：Markdown、一键复制代码、⌘F 搜索，提醒、分享与操作全在一起。</sub></td>
<td valign="top"><img src="docs/media/settings-zh.png" alt="设置：模型页"><br><sub><b>模型随你选</b>：一键预设、自动拉取模型、今日用量与每日预算上限。</sub><br><br><img src="docs/media/confirm-zh.png" alt="高风险命令的确认面板"><br><sub><b>危险操作等你点头</b>：删除、子 Shell、发送一律先问你。</sub></td>
</tr>
</table>

> 顶部演示视频为 SideRay 真机离线实录，不含任何真实个人屏幕内容；上方截图与折叠的脚本演示由 `scripts/make-demo.sh` 生成。

## 安装

需要 **macOS 15+** 和 **Apple 芯片**的 Mac。

1. 在 [Releases](../../releases) 下载最新的 `SideRay-x.y.z.dmg`，把 SideRay 拖进“应用程序”。
2. **第一次打开会被 macOS 拦下**：SideRay 没有经过 Apple 公证（公证需要每年付费的开发者账号）。放行方法：
   - 双击打开，看到“无法验证开发者”时点“完成”；
   - 打开 **系统设置 → 隐私与安全性**，拉到最下面，点 SideRay 旁边的 **仍要打开**，输入密码确认。
   - 只需要一次。所有版本都用同一张证书签名，**以后更新不用重新授权**。
3. 跟着 **2 步引导**完成配置：先授权 **屏幕录制** 和 **辅助功能**（语音提问另需麦克风和语音识别），再选择服务商预设、填入 API Key（或本地 Ollama 地址）、拉取模型并一键测试连通性。

> 想确认下载的文件没被动过：`shasum -a 256 -c SideRay-x.y.z.dmg.sha256`；确认它确实由本仓库的 GitHub Actions 构建：`gh attestation verify SideRay-x.y.z.dmg --repo wuula/sideray`。

界面语言自动跟随 macOS（**简体中文**和 **English**），也可以随时在 **设置 → 通用 → 语言** 里切换，并支持自动检查 GitHub 新版本。

## 快捷键

| 按键 | 作用 |
|---|---|
| `⌥Space` | 打字提问 |
| 按住右 `⌥` | 说话 |
| 双击右 `⌥` | 让她“看一眼”屏幕 |
| `⌃⌥P` | 暂停 / 恢复观察 |
| `⌃⌥S` | 立即打断当前朗读 / 结束实时语音 |
| `⌃⌥Space` | 实时语音通话（开启后才有） |
| `⌘F`（聊天窗内） | 搜索历史对话 |
| `Esc` | 关掉当前气泡（不会偷偷降频） |

快捷键都可以在设置里改。每个可选功能旁边都有 **?**，写清楚是什么、需要什么、花多少钱、哪些数据会离开你的 Mac。

## 费用

SideRay 本身免费，模型费用用你自己的 Key 直接付给模型服务商（接本地 Ollama / LM Studio / MLX 则是 0 费用）。

- **看屏幕**：每看一次就是调用一次“主动开口”用的模型，带一张缩小的截图（技术建议和闲聊会在兼容视觉时优先升级给更聪明的对话模型）。时机是切换 App、终端报错、发送消息前，以及你在用电脑时每 10 分钟一次。常规看屏至少隔 10 秒，离开 2 分钟后停止；默认偏活跃，随时可说「少说点」降频。
- **每日预算防跑飞**：内置本机用量统计（`~/.sideray/usage.json`），可为后台看屏设置每日调用次数与 Token 上限（默认 400 次 / 200 万 Token，填 0 为不限制）；达到上限后自动暂停后台看屏，**永远不会拦截你自己的手动提问**。
- 看屏幕建议用**便宜、快的视觉模型**（关掉思考），聪明的模型留给对话。
- 可选功能有各自的费用说明（写在各自的 **?** 里）。实时语音和实时画面是持续计费的，比常规看屏贵得多。

## 隐私

SideRay 会看你的屏幕，所以这一节请认真看：

- **发给谁**：截图和屏幕上的文字只发给**你自己配置的模型服务**（用你的 API Key），不经过任何 SideRay 的服务器，SideRay 根本没有服务器。
- **不截什么**：设置 → 隐私里可以列出不截图的 App（密码管理器默认已排除）、敏感网站和无痕窗口关键词；命中时这一帧在发送前就被丢弃。
- **存在哪**：所有数据都在本机 `~/.sideray/`（配置、聊天记录、活动时间线、记忆、用量统计）。API Key 存在 `~/.sideray/keys.json`（权限 `0600`）。截图从不落盘。
- **透明可控**：在 **设置 → 主动开口** 底部可随时查看最近的看屏决策；排障时支持导出自动脱敏的诊断报告（Key、Header、URL 凭据自动隐藏）；按 `⌃⌥P` 随时暂停观察（暂停时菜单栏小圆脸会闭上眼睛）。

## 换形象

设置 → 通用 → 形象 → **添加…**（或直接把图片拖到桌面形象上），字幕、聊天窗口和桌面上的形象会一起换。透明背景的正方形 PNG 效果最好。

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

## 社区（Community）

- [LINUX DO](https://linux.do/)
- [Reddit (r/SideProject)](https://www.reddit.com/r/SideProject/)
- [GitHub Issues](https://github.com/wuula/sideray/issues)

<details>
<summary><b>发布（维护者）</b></summary>

1. 一次性：`scripts/create-release-cert.sh` 生成固定的发布证书（私钥放在仓库外的 `~/.sideray-release/`，**务必备份**，换证书会让所有用户重新授权一次），按提示把它加到仓库的 Actions secrets：`MACOS_CERT_P12`、`MACOS_CERT_PASSWORD`。
2. 每次发布：`git tag v0.3.0 && git push origin v0.3.0`。GitHub Actions 会测试、构建、签名、打 DMG、生成构建来源证明，然后直接发布 Release。
3. 本地也可以打包：`SIDERAY_SIGN_IDENTITY="SideRay Release" SIDERAY_VERSION=0.3.0 scripts/build-app.sh && scripts/make-dmg.sh`。

</details>

## 参考与致敬

SideRay 学习了这些产品里大家最喜欢的能力，也记住了大家讨厌的地方：

| 参考 | SideRay 学到了什么 |
|---|---|
| **贾维斯 JARVIS**（钢铁侠） | 最初的愿景：一直在身边、懂上下文、像人一样跟你说话的助手。 |
| **OpenAI Skydive** | 模型看得见桌面、能操控 Mac。SideRay 的不同：主动建议优先，加上屏幕遮挡区，以及脚本优先、分风险等级确认的工具调用。 |
| **Tolan**、**微软 Copilot 的 Mico** | 用非人类、简洁、有表情的形象，而不是拟真的人像；由伙伴主动带话题，而不只是回答问题。 |
| **Nomi** / **Replika** | 陪伴类产品用户最看重的是“被记住”和稳定的性格 → 长期记忆、固定人设、能接着上次的话聊。 |
| **ChatGPT Pulse** | 提前准备好的卡片，可以一键带进对话（“聊聊这个”），并按你的互动动态调整节奏。 |
| **Claude Desktop** | MCP server 的配置格式。 |
| **OpenAI Realtime** / **Gemini Live** | 可选的低延迟语音对话和实时画面。 |
| **Clippy 曲别针** 📎 | 反面教材：没人叫就跳出来。SideRay 的桌面形象不会无故打扰，每一句主动的话都要过“打断预算”。 |

> SideRay 是独立的开源项目，与上述公司和产品没有关联，也未获得其认可。所有商标归各自所有者。

## 许可证

[MIT](LICENSE)
