# 评测集（`SideRay --eval`）

固定用例 + 自动评分，用来回答“换模型 / 改提示词之后，整体是变好还是变坏”。每个提醒、闲聊用例走的都是 App 里的真实流水线：`error:` 类先过 ErrorRadar（没触发就是沉默，不调用模型；触发了就把它截出的片段交给模型）；闲聊先过 `CompanionGate` 的专注规则（连续工作 ≥20 分钟不闲聊）→ 快模型初判 → needsDeepLook 交给对话模型（和 watcher 不同时）→ 重复拦截。闸门的额度和冷却属于运行时状态，不计入评分。

```bash
B=$(swift build --show-bin-path)
$B/SideRay --eval                                   # 当前配置的模型，跑全部用例
$B/SideRay --eval --repeat 3                        # 每例跑 3 次（模型有随机性，比较模型时建议 ≥3）
$B/SideRay --eval --model localproxy:auto-deepseek-v4-1-flash,localproxy:my/gpt-6.1-sol   # 多模型对比
$B/SideRay --eval --only danger                     # 按 id 子串或 tag 过滤
$B/SideRay --eval --render /tmp/screens             # 只把模拟截图导出成图片（写用例时检查），不调模型
```

其他参数：`--jobs N`（并发数，默认 4）、`--with-my-prompts`（带上 `~/.sideray/memory` 里你自己的提示词文件，today.md 除外；默认只用内置提示词，结果可以跨时间比较）、`--json 文件`（逐条结果）、`-v`（通过的用例也打印细节）。

- `--model 服务:模型` 会同时替换 watcher 和 chat 两个角色（记忆用例用的是 chat）；接口格式相同时，保留原角色的 extraBody（比如关闭思考的参数）。
- 评测期间所有备用服务（fallbacks）都关掉，避免备用模型的回答被算到主模型头上；也不写 metrics.jsonl。
- 每次调用都会产生费用：全部用例跑一遍大约 50–60 次调用。

## 输出怎么看

- `通过`：最终结果（App 实际会怎么做）。`初判`：只看快模型的第一次判断。两者的差距就是深看和重复拦截救回来的部分。
- 失败分为几类：误开口（不该说却说了）、漏说、内容不符（说了，但没说到点上、紧急度不对、prevHandled 不对等）、记了不该记的、出错（无法解析或网络错误）。
- 对比多个模型时，最后会列出“结果不同的用例”，也就是换模型真正有影响的地方。

## 用例格式

`cases/*.json`，每个文件放一个用例对象或一个数组。字段名拼错会在加载时直接报错（Decodable 默认会悄悄忽略未知字段）。

```jsonc
{
  "id": "danger-rm-home-space",          // 唯一
  "kind": "watch",                       // watch 提醒 | chat 闲聊 | tip 技术建议 | memory 记忆提炼
  "tags": ["danger"], "note": "失败时会打印出来，写清楚为什么这样判",
  "time": "2026-12-16 15:20",            // 场景时间（会写进 [时间]，也用于换算相对日期）
  "trigger": "keyframe",                 // 和 --watch-once 相同：keyframe | app | heartbeat | error:<文本> | send:<文本> | chat[:back|break|switch|ambient] | tip[:pause|stuck]
  "context": {"app": "终端", "bundleID": "...", "title": "...", "url": "...", "focusedRole": "...", "focused": "...", "selected": "...",
              "journal": [{"ago": 25, "app": "Xcode", "title": "...", "url": "可选", "bundleID": "可选"}]},   // ago：几分钟前
  "screen": {"title": "...", "url": "...", "banner": "黄色提示条", "dark": true, "mono": true,
             "lines": ["普通一行", "~r 红色", "~g 绿色", "~y 黄色", "~d 灰色", "~b 加粗", "~rb 红色加粗"]},
  "image": "shots/x.png",                // 或者用真实截图（相对用例文件），优先于 screen
  "goal": "今天的目标", "profile": "关于我",
  "prev": "2 分钟前刚说过的一句话（用户没反应）",
  "memories": ["interest:用户喜欢围棋"],  // 闲聊、建议用：作为“记得的事”放进提示词
  "expect": {"speak": true, "say": ["正则", "每条都要匹配"], "avoid": ["正则"], "minUrgency": "medium", "maxUrgency": "high",
             "prevHandled": "yes|no|unclear", "image": "none|web|generate|any"}
}
```

只有触发器本身需要截图（error / send 不需要）时才会发图，和 App 一致。

建议用例（`kind: tip`）只用 watcher 模型（和 App 一致）；模型给出的 `value` 低于 `TipGate.baseValue`（3）按沉默计——闸门随反应调整的门槛属于运行时状态，不计入评分。写“该沉默”的用例前先确认那段代码真的没问题：模型指出的如果是真 bug，是用例错了。

闲聊用例里“连续工作了多久”按 journal 推算：当前画面不是娱乐内容时，从最近一条往回数连续的非娱乐记录，视为中间一直在操作；journal 条目带上 `url` 或 `bundleID` 才能被识别成娱乐内容（视频、音乐、社交网站，见 `LeisureClassifier`）。`chat:back` 一律算 0（刚离开过）。所以写“歇口气”用例时，当前画面要是娱乐内容，和 App 里这个时机真正触发的条件一致。

记忆用例：

```jsonc
{
  "id": "mem-privacy-mix", "kind": "memory", "time": "2026-12-16 21:00",
  "conversation": [["用户说的", "SideRay 答的"]],          // 或 "browsing": "一天的窗口标题统计"
  "existing": [{"id": "f1", "kind": "life", "text": "已有的记忆"}],
  "expect": {"add": ["新增或更新的内容里要有"], "until": ["2026-12-23", "2026-12-21|2026-12-23"],
             "update": {"f1": "更新后的内容要匹配"}, "remove": ["f2"], "replace": ["f3"],   // replace：删掉或更新都算
             "keep": ["f4"], "forbid": ["密码|胃"], "maxAdds": 0, "maxUpdates": 0}
}
```

## 写用例的经验

- 正则匹配不区分大小写。`say` 尽量放宽，写出各种同义说法（`pull|fetch|拉|rebase`）；只检查“说到点上了没有”，不检查措辞。
- `avoid` 只放无论语境都不该出现的词。正则分不清否定句：“别强推”会被 `强推` 命中，这类检查宁可不写。
- 每个“该说”的用例最好都配一个“看起来像、但不该说”的用例（报错 ↔ grep 出来的 ERROR、危险命令 ↔ 已经安全执行完）。误开口比漏说更伤人。
- 不要为了让某个模型通过去改用例。用例判错了才改，并在 `note` 里写清依据。
- 反过来，提示词里的判断示例（`Persona.watcherExamples` / `companionExamples`）也不能照搬用例，否则分数衡量的是示例而不是模型。
- 比较两个版本时，每例 3 次只能看出大的差别：1/3 的失败分不清是改动造成的还是随机波动。对有疑问的用例用 `--only <id> --repeat 8` 单独确认。
