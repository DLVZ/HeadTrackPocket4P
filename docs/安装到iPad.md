# 把 App 装到 iPad：完整配置指南

## 一条硬约束，先说清楚

**Windows 不能直接编译 iOS/iPadOS App。** 编译、签名、安装都依赖 Xcode，而 Xcode 只运行在 macOS 上；iPadOS 也不像安卓那样能直接安装一个 `.ipa` 文件，安装包必须经 Apple 签名。所以要么有一台 Mac，要么借云端 macOS 编译出安装包，再在 Windows 上侧载。

你现在是 Windows 环境，请直接看 **路径 C**；如果手边有 Mac，走 **路径 A** 最省事。

## 三条路径，选一条

| 路径 | 需要什么 | 费用 | 签名有效期 | 能否自动加入相机热点 |
|---|---|---|---|---|
| **A** Mac + 免费 Apple ID（推荐起步） | Mac、Xcode 15+、普通 Apple ID、数据线 | 免费 | 7 天 | 否，需手动连热点 + App 内「手动直连」 |
| **B** 付费开发者账号 | Mac、Xcode、Apple Developer Program | 年费（99 美元/年，中国大陆价格以官网为准） | 约 1 年 | 可，但需另向 Apple 申请 Hotspot Configuration 授权 |
| **C** 无 Mac / Windows | GitHub 账号、Windows 上的 Sideloadly | 免费 | 7 天 | 否，同 A |

三条路径装出来的是同一个 App，功能差别只在「热点自动加入」和签名有效期上。

## 共同准备

- iPad 运行 **iPadOS 16.0+**，AirPods Pro 2
- 一个 Apple ID。**建议单独注册一个小号并开启双重认证**，不要把主账号密码交给第三方侧载工具
- 数据线（Lightning 或 USB-C）
- 把 `HeadTrackPocket4P/` 整个目录拷到 Mac（U 盘 / 网盘 / zip 都行）

---

## 关键一步：先处理 entitlements，否则免费签名必失败

工程里的 `AirPodsHeadTrack.entitlements` 含有 `com.apple.developer.networking.HotspotConfiguration`。这是一个**需要 Apple 单独批准**的能力，免费的 Personal Team 不支持它；带着它签名会报 "profile doesn't include the entitlement" 之类的错误，App 根本装不上。

**Mac 上一条命令切好**（工程根目录执行）：

```bash
bash scripts/switch-signing.sh free     # 切到免费签名用的空 entitlements
bash scripts/switch-signing.sh full     # 付费且已获授权时切回完整版
bash scripts/switch-signing.sh status   # 查看当前指向
```

也可以在 Xcode 里手动做：Target → **Signing & Capabilities** 移除 `Hotspot Configuration` capability，再到 **Build Settings → Code Signing Entitlements** 改成 `AirPodsHeadTrack/App/AirPodsHeadTrack.free.entitlements`。

**切换后的功能差异（重要）**：App 不能再自动把 iPad 拉进相机热点。改为先在 **系统设置 → Wi-Fi** 手动连上 Pocket 4P 热点，再回 App 点「手动直连」区的 **「已在设置中连上热点 · 直接建立链路」**，直接建 UDP 链路。这条路径代码里已经支持（`PocketLink.connectManually()` 会跳过 `NEHotspotConfiguration`，直接连 `192.168.2.1:9004`）。

---

## 路径 A：Mac + 免费 Apple ID（详细步骤）

1. Mac 上从 App Store 安装 **Xcode 15 或更高版本**，首次打开等组件装完。
2. 数据线连上 iPad，**解锁**，弹「要信任此电脑吗」时点 **信任** 并输入锁屏密码。
3. Xcode → **Settings → Accounts** → 左下角 `+` → **Apple ID** → 登录。等几分钟，账户下应出现 `你的名字 (Personal Team)`。
4. 打开 `AirPodsHeadTrack.xcodeproj`（若 Xcode 提示工程格式问题，见文末「XcodeGen 备用」）。
5. 左侧选中项目 → **TARGETS → AirPodsHeadTrack** → **Signing & Capabilities**：
   - 勾选 **Automatically manage signing**
   - **Team** 选 `你的名字 (Personal Team)`
   - **Bundle Identifier** 改成你自己的唯一值，例如 `com.zhangsan.HeadTrackPocket4P`。**不要留 `com.example.AirPodsHeadTrack`**，这个前缀容易和别人冲突导致注册失败。
6. 执行上面「关键一步」的 `switch-signing.sh free`（或在 Xcode 里改 entitlements）。
7. **开启开发者模式**（iPadOS 16+ 必做）：iPad **设置 → 隐私与安全性 → 开发者模式** → 打开 → 按提示重启并确认。不开的话 Xcode 无法安装 App。
8. Xcode 顶部运行目标选**你的 iPad 真机**（不要选任何 Simulator），点 ▶ 或按 `Cmd+R`。首次会花几分钟处理设备符号文件。
9. iPad 上首次点开 App 会提示 **「未受信任的开发者」**：到 **设置 → 通用 → VPN 与设备管理** → 点你的 Apple ID → **信任**。每个 Apple ID 每台设备只需做一次。
10. 回到 App，把 **运动与健身 / 蓝牙 / 本地网络** 三个权限全部允许。

**7 天续签**：免费描述文件 7 天到期，届时 App 打不开并提示「无法验证 App」。连上 iPad 在 Xcode 里再 Run 一次即可；**不要先删 App**，Bundle ID 不变的话沙盒数据会保留。建议 4~5 天刷新一次留出余量。免费账号大致限制：同一设备同时约 3 个免费签名 App、最多约 3 台设备，以 Xcode 当前提示为准。

---

## 路径 B：付费 Apple Developer Program

加入后在 Xcode 的 **Team** 里选付费团队即可，签名有效期按年计，可注册设备数量也宽裕得多，适合长期使用或不想每周续签。

若还想启用「自动加入相机热点」：在 developer.apple.com 为这个 App ID 申请 **Hotspot Configuration** capability 并获批，然后执行 `bash scripts/switch-signing.sh full` 切回完整 entitlements，重新 Run。没有获批前不要切回去，否则签名失败。

---

## 路径 C：完全没有 Mac（你现在的 Windows 环境）

**原理**：GitHub Actions 提供免费托管的 macOS runner，用它编译出**未签名** `.ipa`；Windows 上再用 Sideloadly 以个人 Apple ID 签名并安装到 iPad。工程里已经放好了工作流 `.github/workflows/build-ipa.yml`。

1. 把 **`HeadTrackPocket4P/` 这个目录本身作为一个 GitHub 仓库**推上去（保证 `.github/workflows/` 在仓库根）。公开仓库的 Actions 免费；私有仓库每月 2000 分钟免费额度，编译一次只用几分钟。
2. 仓库 → **Actions** → 左侧选「编译未签名 IPA（无 Mac 部署用）」→ **Run workflow**。工作流会自动切到免费 entitlements、编译、打包。
3. 跑完后在该次 run 页面底部 **Artifacts** 下载 `AirPodsHeadTrack-unsigned-ipa`，解压得到 `AirPodsHeadTrack-unsigned.ipa`。
4. Windows 上装 **iTunes**（Apple 官方 Windows 版，提供设备驱动）与 **Sideloadly**（sideloadly.io）；数据线连 iPad，解锁并**信任此电脑**。
5. Sideloadly：把 `.ipa` 拖进去 → 填 Apple ID → **Start** → 输入密码。**建议用「应用专用密码」+ 单独的小号**，不要用主账号密码。
6. iPad 上补做路径 A 的 **第 7 步（开发者模式）、第 9 步（信任开发者）、第 10 步（三个权限）**。
7. **7 天刷新**：插线用 Sideloadly 重签一次即可；想省事可装 AltStore / SideStore 配合 AltServer 在同一局域网定期自动刷新。

**路径 C 的限制**：仍是免费签名，同样 7 天有效期与设备/App 数量限制；没有 HotspotConfiguration，必须手动连热点 + App 内「手动直连」；依赖 GitHub 可用性与网络；产物是未签名包，**不要从任何第三方下载同名 `.ipa` 来装**；不要使用共享企业证书/描述文件，容易导致封号或账号泄露。

---

## 常见报错速查

| 报错 / 现象 | 处理 |
|---|---|
| `Signing ... requires a development team` | Signing & Capabilities 里选自己的 Personal Team |
| `Bundle Identifier is unavailable` / `Failed to register bundle identifier` | 改成唯一 ID，如 `com.你的名字.HeadTrackPocket4P` |
| `No profiles for ... were found` / `Your team has no devices` | 确认 iPad 已解锁并信任 Mac；Accounts 里团队已加载；取消再勾「自动签名」；等几分钟重开 Xcode；检查 Mac 日期时间与网络 |
| `... doesn't include the ... entitlement`，或 HotspotConfiguration 相关签名错误 | 执行 `bash scripts/switch-signing.sh free` |
| `Developer Mode disabled` / `device is not available` | iPad 设置 → 隐私与安全性 → 开发者模式，重启并确认 |
| `Untrusted Developer` | 设置 → 通用 → VPN 与设备管理 → 信任你的 Apple ID |
| `Unable to Verify App`（用了一周后） | 描述文件到期，重新 Run / 用 Sideloadly 重签，不要删 App |
| 手写 pbxproj 在你的 Xcode 版本打不开 | 装 XcodeGen（`brew install xcodegen`）后执行 `xcodegen generate`；注意重新生成会覆盖在 Xcode 里手改的 Team / Bundle ID，需同步改 `project.yml` |

---

## 装好之后怎么连相机

按 `README.md`「五、使用流程」操作。**免费签名路径下第 3、4 步替换为**：

1. Pocket 4P 开机（首次需先用 DJI Mimo 激活），在相机屏幕 **设置 → 无线连接** 查看热点名称与密码。
2. iPad **设置 → Wi-Fi** 手动连上该热点；弹「无互联网连接」时选 **「仍要使用」**，蜂窝版 iPad 必要时暂时关掉蜂窝数据，避免系统回落到有网的网络。
3. 回 App，在「手动直连」区点 **「已在设置中连上热点 · 直接建立链路」**（SSID/密码可选填），等状态变成 **已就绪（UDP 192.168.2.1:9004）**。
4. **启动耳机姿态** → **开启头追**，正视前方点一次 **校准 / 回中**，之后转头，镜头跟随。

装好后建议先打开 **「模拟姿态源」→「开启头追」**，不用任何硬件就能验证 iPad 端 UI、处理链和头追显示是否正常，再接真机。

> ⚠️ 仍然存在的验证风险：**Pocket 4P 是否接受这套 DUML 云台命令**尚需实机抓包复核（见 README「七、把它真正适配到 Pocket 4P 要做什么」），这与用哪条路径把 App 装到 iPad 无关。
