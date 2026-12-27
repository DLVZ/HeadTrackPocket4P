# 头追 · Pocket 4P（iOS / iPadOS）

用 **AirPods Pro 2 的头部姿态**驱动 **DJI Osmo Pocket 4P 三轴云台**，并在 iPhone / iPad 上实时显示头追状态与云台角度的 **SwiftUI 原生 App**。

> 这是第三方实验性软件，不是 DJI 官方产品，与 DJI 无关联、未获其认可或背书。



---

## 一、先说清楚可行性（很重要）

| 环节                                   | 结论              | 依据                                                                                                                                                                                  |
| ------------------------------------ | --------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| AirPods Pro 2 → iPhone / iPad 拿到头部姿态 | ✅ 官方可行          | Apple `CMHeadphoneMotionManager`（iOS / iPadOS 14+ / macOS 14+），返回 `CMDeviceMotion`（四元数、欧拉角、角速度）。Info.plist 必须写 `NSMotionUsageDescription`，否则启动更新会崩溃。                                |
| iPhone → Pocket 4P 控制云台              | ⚠️ **没有官方 SDK** | DJI Mobile SDK V5 支持列表只有无人机（Matrice / Mavic / Mini 系列），不含 Osmo Pocket 4/4P。DJI 官方在论坛明确回复：**Osmo Pocket 4 不支持 AirPods 控制云台进行头部追踪**，建议使用智能跟随。                                         |
| 替代路径                                 | ✅ 有公开逆向成果       | 社区已逆向 DJI 私有 **DUML** 协议：BLE `FFF0/FFF4/FFF5` 完成发现与配对，取到相机 Wi-Fi 凭据后走 `192.168.2.1:9004` 的 UDP 通道发云台命令。开源参考：`Kaze for DJI`（含 iOS 头追实验）、`Pocket3Direct-iOS`、`lib-osmo-ble-protocol`。 |
| 是否已有同类产品                             | ✅ 有先例           | dev.to 上有用 `CMHeadphoneMotionManager` 四元数 + 死区 + BLE 限速驱动 Osmo Pocket 云台的完整工程文章；App Store 有 Zpocket 宣称支持 Pocket 3/4/4 Pro 的头追控制器。                                                   |
| **Pocket 4P 的兼容性**                   | ❗**需实机验证**      | 上述逆向协议都在 **Pocket 3** 上验证。4P 是 2026-06 发布的双摄新机（BLE 5.4 / Wi-Fi 6），官方规格给出云台可控范围：平移 −235°~58°、俯仰 −125°~58°、横滚 −45°~45°，最大控制转速 180°/s。DUML 命令集**大概率沿用同代**，但本项目没有 4P 抓包数据，不承诺开箱即控。      |

**所以这个软件的定位是**：一个完整的、可编译的 iOS 头追控制框架 —— 苹果侧链路是官方稳定 API，DJI 侧链路是可插拔的 DUML 实现，并内置「模拟姿态源」让没有硬件时也能完整演示头追显示。把它适配到 Pocket 4P 的最后一步是抓包比对（见文末）。

---

## 二、已实现的功能

**头部姿态采集**

- `CMHeadphoneMotionManager` 采集 AirPods Pro 2 的四元数 / 角速度
- 四元数相对姿态计算（`reference⁻¹ × current`），避开 `yaw` ±π 跳变和横滚耦合
- 带迟滞的死区、陀螺漂移偏置消除、一阶低通平滑、增益/反向、安全窗口限位

**云台控制**

- DUML 帧构造/解析，CRC8(poly 0x8C, init 0x77) / CRC16(poly 0x8408, init 0x3692) 反射实现（与真机验证实现一致）
- **完整 UDP 传输层**（`UDPDatalink.swift`）：TCP/7001 poke → 40 字节 UDP 握手 → 注册订阅（`00/81`、`00/88`、`03/DA`）→ `04/50` 心跳确认 → 8 字节传输头 + 12 字节路由头封装 → 序号/ACK 窗口 → 1 Hz 心跳/保活泵
- 云台控制用真机验证的 **`04/01` 摇杆 PWM 连续流**（中位 1024，363…1685，20 Hz）；`04/4C FE08` 回中；其余 `04/0A`/`04/0C`/`04/14` 保留为备选构造
- `04/05` 姿态遥测解析（~20 Hz），UI 上显示云台**实际**角度
- BLE 扫描/配对（`07/45`、`07/46`）→ `NEHotspotConfiguration` 加入相机热点 → UDP 会话；免费签名时走手动直连
- `NWParameters.requiredInterfaceType = .wifi`，避免蜂窝版 iPad 把包发到蜂窝网
- 双保险限位：先用按人体工学标定的满量程角（默认偏航 ±32°、俯仰 ±18°），再按 4P 物理范围二次 clamp
- 指令频率上限（默认 30 Hz），控制泵 20 Hz 连续流

**头追显示（"显示"部分）**

- 头追可视化画布：网格、中心十字、头部朝向指针、镜头目标点、HOLD/LIVE 状态
- 三轴姿态条：原始姿态 / 处理后输出 / 云台实际回传 / 目标指令对照
- 实时读数：头部偏航/俯仰、云台实际 yaw/pitch、指令频率
- 连接状态面板：AirPods、蓝牙/热点、DUML 链路三个状态灯 + 事件日志

**控制**

- 开启/关闭头追、校准/回中、模拟姿态源、临时锁定 Hold、反转偏航/俯仰
- 角度跟随 / 速度跟随两种模式
- 灵敏度、死区、平滑、平移/俯仰窗口、指令频率全部实时可调

---

## 三、编译与运行

> **完整部署步骤见 [`docs/安装到iPad.md`](docs/安装到iPad.md)** —— 含「Mac + 免费 Apple ID」「付费开发者账号」「Windows 无 Mac：GitHub Actions 云编译 + Sideloadly 侧载」三条路径，以及常见签名报错速查表。

需要 **macOS + Xcode 15 以上 + iOS / iPadOS 16 以上真机**（模拟器没有 CoreBluetooth / 耳机运动能力）；**Windows 不能直接编译 iOS App**。

1. 用 Xcode 打开 `AirPodsHeadTrack.xcodeproj`
2. Target → Signing & Capabilities：选择自己的 **Team**，把 `PRODUCT_BUNDLE_IDENTIFIER`（当前 `com.example.AirPodsHeadTrack`）改成你账号下唯一的 ID
3. 免费 Apple ID（Personal Team）**没有** `com.apple.developer.networking.HotspotConfiguration` 授权，必须先切换，否则签名失败、App 装不上：
   - 在 Mac 工程根目录执行 `bash scripts/switch-signing.sh free`，或在 Xcode 里移除 `Hotspot Configuration` capability 并把 **Code Signing Entitlements** 指向 `AirPodsHeadTrack/App/AirPodsHeadTrack.free.entitlements`；
   - 之后相机热点在 **系统设置 → Wi-Fi** 手动加入，再在 App 内点「已在设置中连上热点 · 直接建立链路」（代码会跳过 `NEHotspotConfiguration`，直接建 UDP 链路）；
   - 已获 Apple 批准的付费账号可执行 `bash scripts/switch-signing.sh full` 切回自动加入热点。
4. 真机运行。首次会请求 **运动与健身**、**蓝牙**、**本地网络** 权限，全部允许；iPadOS 16+ 还需在 **设置 → 隐私与安全性 → 开发者模式** 打开开发者模式，并在 **设置 → 通用 → VPN 与设备管理** 信任自己的 Apple ID。免费签名 **7 天**到期后重新 Run 一次续签即可。

> 若 Xcode 报 `@MainActor init()` 与 `App` 协议要求不匹配，删掉 `HeadTrackApp.swift` 里 `init()` 上方的 `@MainActor` 即可（Swift 5 语言模式下只是警告）。

**没有硬件也想看效果**：App 内打开「模拟姿态源」→「开启头追」，会用正弦头部摆动走完整处理链，头追显示、姿态条、目标角度、指令频率全部实时更新（只是不发云台命令）。

---

## 四、iPadOS 特别说明

**结论：可以用，工程本身已经按 iPad 配置好了，不需要另建工程。**

| 项                            | 状态                                                                  |
| ---------------------------- | ------------------------------------------------------------------- |
| `TARGETED_DEVICE_FAMILY`     | `"1,2"`（iPhone + iPad），工程/Release 两套配置都是                            |
| `IPHONEOS_DEPLOYMENT_TARGET` | `16.0` → 需要 **iPadOS 16.0 或更高**                                     |
| `CMHeadphoneMotionManager`   | Apple 官方标注 **iPadOS 14.0+** 可用，本工程要求 16+ 已覆盖                        |
| 屏幕方向                         | Info.plist 有 `UISupportedInterfaceOrientations~ipad`，四个方向全支持        |
| 界面                           | SwiftUI 自适应布局，`ContentView` 已加 `maxWidth: 780` 居中，横屏/分屏/台前调度都不会拉伸破版 |
| 热点能力                         | `NEHotspotConfiguration` 在 iPadOS 上可用，entitlement 无需改动              |

**机型要求**：AirPods Pro 2 的系统需求明确包含「搭载最新版本 iPadOS 的 iPad」；支持空间音频/头部追踪的 iPad 包括 iPad（第 5 代及后续）、iPad mini（第 5 代及后续）、iPad Air（第 3 代及后续）、10.5 英寸 iPad Pro、全部 11 英寸 iPad Pro、12.9 英寸 iPad Pro（第 2 代及后续）。App 启动时会用 `isDeviceMotionAvailable` 自检，状态面板第一个灯 + 日志会直接给出结论。

**编译到 iPad 的操作**：Xcode 打开工程 → 顶部运行目标选你的 iPad（而不是模拟器）→ Signing 选 Team、改 Bundle ID → 直接 Run。其余与 iPhone 完全一致。

**iPad 上特有的四个注意点**：

1. **相机热点「无互联网」**：Pocket 4P 的热点没有外网，蜂窝版 iPad（或之前连着家里 Wi-Fi）加入时系统可能弹「无互联网连接」并自动回落到有网的网络，导致 UDP `192.168.2.1` 不通。遇到就点 **「仍要使用」**，并暂时关闭蜂窝数据 / 忽略其他已知 Wi-Fi；看到状态变成「已就绪（UDP 192.168.2.1:9004）」才算连上。没有 HotspotConfiguration 授权时，走第三节的「手动直连」：先在 **设置 → Wi-Fi** 连上相机热点，再回 App 点「已在设置中连上热点 · 直接建立链路」。
2. **保持 App 前台全屏**：iPadOS 的分屏 / Slide Over / 台前调度会把非活跃 App 挂起，CoreBluetooth、耳机运动和 UDP 都会中断。正式使用时让 App 全屏前台、不要锁屏，必要时先关掉台前调度。
3. **权限在左侧栏里找**：iPadOS 的「设置」是左右分栏，权限入口在左侧 **隐私与安全性 → 运动与健身 / 蓝牙 / 本地网络**，首次启动三个弹窗全部允许。若误点了拒绝，到对应条目里把本 App 打开。
4. **个性化空间音频档案**：iPad 没有原深感测摄像头，不能**创建**个性化空间音频档案（需 iPhone），但可通过同一 Apple 账户 iCloud 同步过来；`CMHeadphoneMotionManager` 输出的原始四元数/角速度**不依赖**该档案，所以不影响头追。

**没有硬件也能在 iPad 上验证**：打开「模拟姿态源」→「开启头追」，头追画布、姿态条、目标角度、指令频率会全部实时刷新，只是不发云台命令。这可以先确认 iPad 端 UI 与处理链正常，再接真机。

> ⚠️ 唯一的未验证点：公开逆向案例（Kaze for DJI、Pocket3Direct-iOS 等）都在 **iPhone** 上实测，没有 iPad 实机报告。iPadOS 上 `CMHeadphoneMotionManager` 与 `NEHotspotConfiguration` 是官方支持 API，风险主要在「Pocket 4P 的 DUML 命令是否被接受」，这与用 iPhone 还是 iPad 无关，仍需按第七节抓包复核。App 内的三盏状态灯和事件日志就是为此准备的排查入口。

---

## 五、使用流程

1. Pocket 4P 开机，先按官方流程用 DJI Mimo 完成激活（首次使用必须）
2. 戴上 AirPods Pro 2 并连接到 iPhone / iPad
3. App 里点 **扫描相机** → 选中设备 → 首次配对时在相机屏幕上点「接受」
4. 等待状态变成 **已就绪（UDP 192.168.2.1:9004）**
5. 点 **启动耳机姿态** → **开启头追**
6. 正视前方点一次 **校准 / 回中**，之后转头，镜头跟随
7. 想临时停下用 **Hold**；结束点 **关闭头追**（把 `04/01` 流拉回中位 1024）

⚠️ **云台会物理转动**：测试时让相机周围保持空旷，别对着人脸/易碎物，别握死云台轴臂。

> 使用免费 Apple ID 签名（无 HotspotConfiguration 授权）时，把上面第 3、4 步替换为：先在 **设置 → Wi-Fi** 手动连上相机热点（弹「无互联网连接」选「仍要使用」），再回 App 点「已在设置中连上热点 · 直接建立链路」，等状态变成「已就绪」后继续第 5 步。详见 `docs/安装到iPad.md`。

---

## 六、目录结构

```
AirPodsHeadTrack.xcodeproj/         Xcode 工程（可直接打开）
AirPodsHeadTrack/
  App/            HeadTrackApp.swift / Info.plist / .entitlements / .free.entitlements
  HeadTracking/   HeadMotionManager.swift   CMHeadphoneMotionManager 封装
                  HeadPoseProcessor.swift   四元数→角度 + 死区/漂移/平滑
                  QuaternionMath.swift     四元数与欧拉角
  Control/        HeadTrackEngine.swift    头姿 → DUML 指令的主控
                  SettingsStore.swift      实时可调参数
  DJI/            DUML.swift               帧构造、CRC、流式解析
                  DUMLCommands.swift       云台/Wi-Fi 命令与遥测解码
                  DeviceProfile.swift      4P 规格与限位常量
                  BLELink.swift            CoreBluetooth 通道
                  HotspotJoiner.swift      NEHotspotConfiguration
                  UDPDatalink.swift        Network.framework UDP 通道
                  PocketLink.swift         连接编排/状态机
                  LogBus.swift             全局日志
  UI/             ContentView / StatusPanel / HeadPoseView /
                  AttitudeBars / ControlPanel / LogView
scripts/switch-signing.sh            免费签名 ↔ 完整 entitlements 切换
.github/workflows/build-ipa.yml     无 Mac 时云编译未签名 .ipa
docs/安装到iPad.md                   完整部署与签名指南
docs/协议与实现说明.md                协议细节与待验证项
Preview/HeadTrackPreview.html           浏览器可直接打开的交互演示页
```

---

## 七、把它真正适配到 Pocket 4P 要做什么

1. **抓包比对**：在 iPhone 上用 DJI Mimo 连 4P 并拨动云台摇杆，同时抓 BLE（`FFF4/FFF5`）与相机热点内 UDP 9004 的流量，用 Wireshark / DUML dissector 解帧。
2. 核对 `DeviceProfile.swift` 里的 UUID、目标地址、端口、`0x07/0x47` 的载荷格式，以及 `GimbalCommand` 里各命令的字节序与使能位。
3. ~~补齐 UDP 层的 camera-session 注册、keepalive、序号/ACK 窗口~~ —— **已实现**（2026-12-27 实机排查后按 Pocket3Direct-iOS / OpenPocketCine 的完整传输层重写 `UDPDatalink.swift`）。此前只发裸 DUML 帧，相机静默丢弃，这是首轮「大疆没动」的根因。
4. 若 4P 要求先开启 Wi-Fi 图传才接受云台命令（Pocket 3 上 BLE 单独发云台命令会被静默忽略），确认 `UDPDatalink` 建立后再发控制帧；本项目已经按这个顺序编排。
5. 可选：接入 `pktType 0x02` 的 H.264 图传做取景画面（当前只做头追状态显示，不做视频解码）。

---

## 八、风险与免责

- DJI 私有协议逆向属于第三方行为，固件升级可能改变协议；可能触发兼容性问题或厂商保修/条款争议。
- 官方明确表示 Pocket 4 不支持 AirPods 头追，本软件不能作为官方功能承诺。
- 云台控制指令会让机械结构实际转动，使用前请确认环境安全；作者/本项目不承担设备损坏责任。
- 项目不含任何 DJI 专有代码、SDK 或凭据；协议常量来自公开逆向工程资料，仅用于个人学习与研究。

---

## 九、参考资料

- Apple: [CMHeadphoneMotionManager](https://developer.apple.com/documentation/coremotion/cmheadphonemotionmanager) / [CMHeadphoneMotionManagerDelegate](https://developer.apple.com/documentation/coremotion/cmheadphonemotionmanagerdelegate)
- DJI: [Osmo Pocket 4P 技术参数](https://www.dji.com/cn/osmo-pocket-4p/specs)、[Mobile SDK V5](https://developer.dji.com/mobile-sdk)
- 社区: [Kaze for DJI](https://github.com/brianmerchant/Kaze-for-DJI)、[Pocket3Direct-iOS](https://github.com/brianmerchant/Pocket3Direct-iOS)、[lib-osmo-ble-protocol](https://github.com/yigitkonur/dji-osmo-ble-protocol)
- 工程文章: [Steering a Physical Camera Gimbal with AirPods Head-Tracking](https://dev.to/johnny_elon_cdb4568f17281/steering-a-physical-camera-gimbal-with-airpods-head-tracking-cmheadphonemotionmanager-quaternions-1dao)
