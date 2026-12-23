# TimeChime iOS 版（准点报时）· 构建与移植说明

对应 Android 正式版 **v5.1.0（vc143）** 的 iOS 移植工程。SwiftUI 编写，纯本地应用，无网络权限、无第三方依赖。

> **验证状态（2026-12-23 更新，云端 macOS 真模拟器已全绿）**：
> ① **纯逻辑层已真实编译并通过全部单测**——在 Linux 官方 Swift 6.0.3 容器中 `swift test` 执行 **163 项用例 0 失败**（Core 层 16 个文件 + 14 个测试文件完整参与编译；用例数随四阶段实施手册逐阶段增长：初验 33 → P0 后 94 → P1 后 141 → 最终 163）。首验阶段抓出并修复 4 个问题：`Int/Double` 除法编译错误（ChimeSettings.formatSpeechRate）、**WAV 解码负采样必崩的 `Int16(65535)` trap**（PcmKit.decodeSample，`Int16(bitPattern:)` 修复）、**提前响铃「秒」减到「分钟」上的 60 倍误差**（NotificationScheduler，改为秒域换算）、以及 2 处测试时间锚点错误（`1_797_876_000_000` 实为 02:00 CST 而非注释所写 10:00）。
> ② **UI / 通知 / 音频渲染三层已在 Apple 平台真实编译并通过测试**——GitHub Actions 云端 macOS 15（arm64）+ iPhone 16 Pro 模拟器执行 `xcodebuild test`：**168 项（163 容器项 + 5 渲染集成项）0 失败**；`xcodebuild archive` 亦成功产出未签名 IPA（见 ④）。
> ③ **AlarmKit 为技术验证骨架**：代码已就位（可用性守卫/失败分类/双通道解析），但手册 §10.2 十二项清单**全部待真机验证**——验证完成前用户选择「闹钟级报时」仍自动按普通通知执行并如实提示，绝不伪造成功。
> ④ **云端验证记录（commit `91bc5c1`，2026-12-23）**：`iOS Tests (Simulator)` 168 项 0 失败（40.063s）；`iOS Build (unsigned IPA)` 成功产出 `TimeChime-unsigned.ipa`（499,577 字节，SHA-256 `9d4a4c6e9a9b2f19147bc5ca5cae41cfdb7f9ae7d350e94eb595a96abbc69a72`）。首次云测暴露并修复 1 个真实缺陷：冷启动首次 TTS 合成在云端模拟器上超过单次 12s 超时（预热后同链路仅 0.5～7s）→ `SpeechRenderer` 首次超时后自动以全新会话重试一次（取消/失败不重试，最坏 24s），重跑全绿。

---

## 一、iOS 版本适配口径

| 项 | 取值 | 说明 |
|---|---|---|
| 部署目标 | **iOS 18.0** | 覆盖 iPhone 8s/X 起的全部可升级机型 |
| 构建环境 | **Xcode 27.3（iOS 27.3.1 SDK）** | 2026-12 时点最新正式版 |
| iOS 27 / 28 | **向前兼容** | 以最新 SDK 构建的应用默认可在后续系统版本运行；iOS 28 预计 2027 年发布，发布后建议按本文「回归清单」复测一次，无需先行改代码 |
| iOS 26+ 增强 | **AlarmKit（技术验证骨架已就位）** | iOS 26 起系统提供真正的闹钟 API（可穿透专注/静音、带系统响铃 UI）。本版已内置 `AlarmKitScheduler` 技术验证骨架与「报时通道」设置项（默认普通通知；选择闹钟级在验证完成前自动回退普通通知并如实提示）；§10.2 十二项清单待真机验证后接入真实实现 |

> 说明：用户要求的「适配 iOS 18 到最新的 28」中，**iOS 28 截至目前（2026-12）尚不存在**（苹果最新正式版为 iOS 27.3.1）。本工程落地为「部署目标 18.0 + 最新 SDK 构建 + 向前兼容 27/28」，即 iOS 18.0～当前最新全版本可安装运行，iOS 28 发布后天然兼容。

## 二、平台差异与设计决策（Android → iOS）

iOS 没有 `AlarmManager` + 前台服务，也没有第三方可用的系统闹钟通道，报时改用**本地通知**承载，几处关键差异：

| 能力 | Android 实现 | iOS 实现 | 用户可见差异 |
|---|---|---|---|
| 定点触发 | AlarmManager 精确闹钟 + 前台服务播报 | 每条报时项按启用日生成**每周重复**的 `UNCalendarNotificationTrigger`（每星期几一个请求） | 无感；且重启后由系统接管，无需 BOOT 广播/每日自愈 |
| 播报声音 | 到点现场 TTS 合成播报 | **排程时离线渲染** TTS 为 WAV，作为自定义 `UNNotificationSound`（写入 `Library/Sounds`） | 触发瞬间即出声（零合成延迟）；代价是改设置后需重新渲染 |
| 语音长度 | 无上限 | 系统上限 30 秒，本工程按 **29 秒安全阈值**（严格小于）收紧：超限**整遍移除**重复段，绝不截断单句；单遍完整语音仍超限则明确报错拒绝生成 | 默认播 2 遍 + 叮咚通常 12～20s，正常设置不会触顶；触顶时提示调快语速/缩短文本 |
| 提前提示音 | 提前 N 秒响铃循环叮咚至整点 | 提前 N 秒发第二条通知，**叮咚响一次（1.75s）** | iOS 单次不循环（通知声音无循环机制） |
| 静默时段 | 到点时进程判定跳过 | **调度时判定**：落静默区间的时刻直接不排通知 | 行为一致 |
| 响度增强 | `LoudnessEnhancer` 播放时叠加 | **渲染时**对 PCM 叠加增益（+3/+6dB，饱和钳制） | 效果一致 |
| 自动最大音量/播后恢复音量 | 播报时拉满音量再还原 | 无对应（通知音量随系统铃声通道） | iOS 无此功能；建议保持「自动最大音量」关闭的习惯即可 |
| 漏报处理 | 重排前捕获 + 漏报对话框 | App 前台时审计漏报（≤20 条记录）+ 对话框 | 一致 |
| 重复播报/语速/前缀/12 小时制/大字号 | 支持 | 支持（默认值与 Android 完全一致） | 无差异 |
| 时区感知 | 支持（跨时区换算） | 支持 | 无差异 |

**星期口径换算**：Android 位掩码 bit0=周一…bit6=周日；iOS `weekday` 1=周日…7=周六。`ChimeItem`/`ChimeTimeMath` 内部已做双向换算，存储格式与 Android 逐字节一致（同一条目数据语义可对照）。

## 三、工程结构

```
TimeChime-iOS/
├── TimeChime.xcodeproj/          # Xcode 工程（objectVersion 77 文件系统同步格式）
├── TimeChime/
│   ├── App/TimeChimeApp.swift    # @main 入口、通知前台展示代理、生命周期驱动重排
│   ├── Core/                     # 纯逻辑（可单测，与 Android 同名模块一一对应）
│   │   ├── ChimeItem.swift       # 数据模型/星期掩码/展示文案
│   │   ├── ChimeTexts.swift      # 播报文案模板/时段词/时区名/整句拆分（强调分段）
│   │   ├── ChimeTimeMath.swift   # 下次触发计算/DST 兜底/静默区间/漏报判定/批量生成
│   │   ├── ChimeSettings.swift   # UserDefaults 存取（键名与 Android 对齐）
│   │   ├── PcmKit.swift          # 裁静音/拼接/重复遍/循环叮咚/增益/重采样/WAV 编解码/峰值·RMS·削波统计
│   │   ├── ChimeAudioAssembler.swift # 重复遍组装 + 29 秒安全阈值（超限整遍移除，绝不截断单句）
│   │   ├── SoundLifecycle.swift      # 声音命名空间（chime-/test-/preview-）+ 内容哈希版本化 + 清理判定
│   │   ├── MissedAudit.swift         # 漏报审计三态（确定/可能/未知）+ 送达证据窗口 + 调度证据存储
│   │   ├── NotificationAuth.swift    # 通知授权四态评估（provisional/声音关不宣称完整授权）
│   │   ├── AlarmKitScheduler.swift   # AlarmKit 技术验证骨架（可用性守卫/失败分类/双通道解析）
│   │   ├── ChimeStore.swift      # 条目存取/重复检测（JSON→UserDefaults）
│   │   ├── DiagLog.swift         # 500 条环形诊断日志
│   │   └── MissedChimeStore.swift# 漏报记录（≤20 条，确认/可能分级）
│   ├── Audio/
│   │   ├── SpeechRenderer.swift  # AVSpeechSynthesizer 离线合成 → PCM 后处理 → Library/Sounds
│   │   └── ChimeDing.swift       # 叮咚音（16000Hz/1750ms，随包内置）
│   ├── Schedule/
│   │   ├── NotificationScheduler.swift  # 通知请求构建（主报时/提前提示音/测试）
│   │   └── ScheduleCoordinator.swift    # 调度编排：渲染→排通知→清理/漏报审计/去抖
│   ├── UI/                       # SwiftUI 六件：主页/编辑/批量/设置/滚轮/主题
│   └── Resources/                # chime_ding.wav + Assets.xcassets
├── TimeChimeTests/               # 163 项单元测试（容器实测：调度计划 28/漏报审计 21/通知对账 17/语音缓冲收集 14/PCM 编解码 10+统计 12/语音组装 8/声音生命周期 9/通知授权 9/AlarmKit 10/播报文案 11/时间数学 8/条目计划 6；另有渲染集成 5 项仅 Apple 平台运行，Mac 上共 168）
├── Package.swift                 # Linux 逻辑校验包（swift test 用，不参与 Xcode 构建）
├── .github/workflows/ios-tests.yml # GitHub Actions：云端 macOS + 真 iOS 模拟器跑测试
└── Docs/README-iOS.md            # 本文件
```

## 四、在 Mac 上构建（首次）

1. **环境**：macOS 15+ / Xcode 27.3（或 ≥16.2 的任意新版 Xcode，工程用 Swift 5 语言模式）。
2. **打开**：双击 `TimeChime.xcodeproj`。工程采用文件系统同步格式（Xcode 16+），源码目录自动入组，无需手动添加文件。
3. **签名**：选中 TimeChime target → Signing & Capabilities → 勾选 Automatically manage signing，选择你的 Apple ID 团队。真机调试用免费个人证书即可（7 天有效期，重装续期）；Bundle ID `com.timechime.app` 如被占用改成自己的即可。
4. **运行**：选真机或模拟器，`Cmd+R`。首次启动请**允许通知**（弹窗会自动请求）。
5. **单测**：`Cmd+U` 运行全部单元测试（容器实测 163 项 + Apple 平台专属渲染集成 5 项 = 168 项，无需设备权限）。
6. **通知技巧**：模拟器上验证整点报时可把系统时间快进到目标分钟前 1～2 分钟，或用「设置 → 通用 → 日期与时间」手动调整。

### 首次构建验证清单

按顺序确认（每项对应 Android 版已验证的行为）：

- [ ] 编译零错误（如有零星编译错误多为 API 细节，按提示修正即可）
- [ ] `Cmd+U` 168 项单测全绿（163 容器项 + 5 渲染集成项）
- [ ] 首启请求通知权限 → 主页权限卡变绿
- [ ] 添加一条 2 分钟后的报时 → 锁屏等待 → 通知弹出且**播放合成语音**（非默认三全音）
- [ ] 「测试报时」按钮：预约 ≥2 分钟后的一次性报时，可取消
- [ ] 编辑条目改文案/语速 → 重新渲染生效
- [ ] 静默时段覆盖该时刻 → 该条不排通知（主页下次报时联动变化）
- [ ] 提前提示音开启 → 整点前 N 秒先响一声叮咚
- [ ] 重启设备 → 通知照常触发（系统接管，无需打开 App）
- [ ] 删除条目/关闭总开关 → 通知与音频文件同步清理

### 没有 Mac？三种远程路径（测试 / 云端模拟器 / 出安装包）

1. **Linux 容器逻辑校验（已在本工程执行通过）**：任何装有 Docker 的机器上
   `docker run --rm -v "$PWD":/work -w /work swift:6.0-jammy swift test`
   即可编译 Core 层并跑完 163 项单测（UI/音频渲染/通知调度层不参与，属 Apple 平台专属）。
2. **GitHub Actions 云端 iOS 模拟器（推荐，真模拟器）**：把本目录内容推到 GitHub 仓库根目录（`.github/workflows/ios-tests.yml` 会随之就位），push 即自动在 GitHub 免费提供的 macOS 云机器人上**启动 iPhone 模拟器**执行 `xcodebuild test`——与本地 Mac 的 `Cmd+U` 等价，公开仓库免费。工作流会自动挑选可用机型、输出测试摘要，失败即红叉。
3. **GitHub Actions 云端出安装包（无需 Mac 生成 IPA）**：推到 GitHub 公开仓库后，`.github/workflows/ios-build.yml` 会在 macOS 云机器人上执行 `xcodebuild archive`（Release 配置）并打包出 **未签名 IPA**，在该次运行页面底部 Artifacts 下载 `TimeChime-unsigned-ipa`（保留 30 天）。

### 未签名 IPA 侧载安装指引（免费 Apple ID 即可）

云上没有你的开发者证书，产出的是未签名包；用以下任一工具在你自己的电脑（Windows/macOS 均可）上签名安装：

| 工具 | 平台 | 说明 |
|---|---|---|
| **Sideloadly**（推荐，最简单） | Windows / macOS | 数据线连接 iPhone → 拖入 IPA → 输入你的 Apple ID → 自动签名安装。免费 Apple ID 有效期 7 天，到期重签即可 |
| **AltStore / SideStore** | 需常驻电脑或自签 | 7 天自动续签体验更好，首次需电脑配合安装 |
| **爱思助手** | Windows / macOS | 中文界面，同样支持 IPA 侧载签名 |
| **Xcode（任何一台 Mac）** | macOS | 把工程拖进去直接 `Cmd+R` 装到真机 |

限制说明（Apple 官方政策，与本项目无关）：免费 Apple ID 侧载的应用 **7 天后失效需重签**、同设备最多 3 个侧载应用；99 美元/年的 Apple Developer 账号可签发 1 年有效期，也可用 TestFlight 分发。

> 注：`ios-build.yml` 归档时已显式 `CODE_SIGNING_ALLOWED=NO`，流程会自检产物（主二进制/Assets.car/Info.plist 版本号）后才打包 IPA；因 iOS 26 系统尚未在云端实测，**首次安装后请按第 13 节真机矩阵逐项验证**。

## 五、数据与设置项（与 Android 对齐）

- 报时条目：时间/自定义文本/标签/星期几启用/启用开关；存储于 `UserDefaults`（键名与 Android 同名对齐，便于行为对照）。
- 设置项全部一致：语速（0.5×–1.5×，默认 0.85×）、重复遍数（默认 2）、播报前缀、强调停顿（默认关）、提示音模式（默认开）、响度（0/+3/+6dB，默认 0）、静默时段（默认 21:00–06:00）、时区覆盖、12 小时制（默认 12h 文案与 Android v3.1.20+ 一致）、大字号。
- iOS 特有设置：**报时通道**（普通通知[默认]/闹钟级 AlarmKit——闹钟级需 iOS 26+ 且真机验证清单完成后才真正生效，当前选择会自动回退普通通知并提示）。
- `nextFire_<id>` 审计键在 iOS 侧同样写入，便于核对排程。

## 六、常见问题（iOS 特有）

- **通知不响/只振动**：检查 系统设置 → 通知 → 准点报时 → 允许通知 + 声音；「专注模式」会按规则拦截（报时已标为**时效性通知**，多数专注模式默认放行时效性通知，可在专注设置里确认）。
- **改了设置没立刻生效**：iOS 方案在设置变化后重新渲染并重排（内部有 1 秒去抖），主页「下次报时」卡片更新即表示完成。
- **声音文件在哪里**：`Library/Sounds/`（应用沙盒内）。命名带内容哈希版本化：正式报时 `chime-<条目ID>-<内容哈希>.wav`、已预约测试音 `test-<内容哈希>.wav`、试听临时 `preview-<内容哈希>.wav`、提前提示音 `chime-ding-prelude.wav`；删除条目/取消测试/试听结束后自动清理未被引用的文件，且不会覆盖仍被系统通知引用的旧版本。
- **最短可约时间**：测试报时约在 ≥2 分钟后（对齐整分），与 Android 一致。
- **iPad**：支持（竖屏），同一套 UI 自适应。

## 七、iOS 26+ AlarmKit 技术验证骨架（已就位，待真机验证）

当前用通知承载的已知边界：通知声最长 30 秒、不能像闹钟那样循环响铃、被专注模式规则拦截的极端情况需要用户放行。iOS 26 起的 **AlarmKit** 可以消除这些边界（真闹钟语义、系统响铃 UI、可穿透静音）。

本版已按「先技术验证、不整体替换」原则内置骨架（`TimeChime/Core/AlarmKitScheduler.swift`）：

- **双通道**：设置页「报时通道」可选 普通通知（默认）/ 闹钟级（AlarmKit，iOS 26+）；`resolveChannel` 解析——仅当 用户选闹钟级 + SDK/系统支持 + 真机验证清单全部通过 才启用 AlarmKit，其余一律回退普通通知并给出原因（不崩溃、不静默）。
- **可用性守卫**：`#if canImport(AlarmKit)` 编译期探测 + `#available(iOS 26.0, *)` 运行时判定 + 验证清单门闸；部署目标保持 18.0，18.0–25.x 走通知路径。
- **失败分类**：`ScheduleError` 含 `capacityExceeded`（系统容量）、`notAuthorized`（授权撤销，与通知授权分开管理）、`verificationPending` 等；预约失败如实显示，不显示成功。
- **预生成音频**：闹钟级复用已渲染 WAV（触发时不运行 App 实时 TTS；App Intent 只处理系统支持的用户操作）。
- **待真机验证十二项**（手册 §10.2）：SDK 可用性 / 授权流程 / 中文 WAV 生成 / 声音保存位置格式 / 短延迟测试闹钟锁屏声音 / 强制退出后保留 / 重启后保留 / BFU 读取声音 / 取消·修改·重排 / `maximumLimitReached` 容量 / 授权撤销 / 静音·专注行为记录——清单常量已编码进 `AlarmKitVerificationChecklist`（12 项全 `待真机验证`），有单测防跳步启用。

## 八、版本与发布

- **当前版本口径（开发版）**：`MARKETING_VERSION = 1.0.0`、`CURRENT_PROJECT_VERSION = 1`（工程内 Debug/Release 与测试 target 已统一）；显示名「准点报时」，Bundle `com.timechime.app`，部署目标 iOS 18.0。
- **iOS 版本号独立规划**：不沿用 Android 的 versionCode 143 作为 iOS build number；首次上架建议 `CFBundleShortVersionString = 1.0.0 (1)` 起步（或按需改为 5.1.0 对齐语义版本，build number 从 1 递增）。
- 分发：TestFlight 或自签安装均可；App Store 上架需另行处理审核（本地通知类应用通常顺利）。
- 图标：`Assets.xcassets/AppIcon.appiconset/AppIcon1024.png`（1024×1024 已内置真实图像：深蓝底 + 白色时钟 10:00 + 金色报时声波）；主屏/设置/通知/系统闹钟场景的显示效果**待真机确认**。
