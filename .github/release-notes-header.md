## 安装 / Install

1. 下载下面的 `SideRay-x.y.z.dmg`，把 SideRay 拖进“应用程序”。
2. **第一次打开会被 macOS 拦下**（SideRay 没有经过 Apple 公证，公证需要付费的开发者账号）：打开“系统设置 → 隐私与安全性”，拉到最下面，点 SideRay 旁边的“仍要打开”。只需要一次。
3. 按提示授权屏幕录制和辅助功能，然后在“设置 → 模型”里填 API Key。

需要 macOS 15+ 和 Apple 芯片的 Mac。所有版本都用同一张证书签名，**更新后不用重新授权**。

校验：`shasum -a 256 -c SideRay-x.y.z.dmg.sha256`；构建来源可以用 `gh attestation verify SideRay-x.y.z.dmg --repo wuula/sideray` 验证（证明这个 DMG 是 GitHub Actions 从本仓库的源码构建出来的）。

---

1. Download `SideRay-x.y.z.dmg` below and drag SideRay into Applications.
2. **macOS blocks the first launch** (the app isn't notarized; that needs a paid Apple developer account): open System Settings → Privacy & Security, scroll down, click **Open Anyway** next to SideRay. Only once.
3. Grant Screen Recording and Accessibility when asked, then add an API key in Settings → Models.

Requires macOS 15+ on Apple silicon. Every release is signed with the same certificate, so **updates keep your permissions**.

