# AlarmKit 开发计划（评估与方案，**尚未接入**）

> 状态：**规划文档，未接入真实 AlarmKit 实现。**
> `AlarmKitScheduler.schedule(_:)` 仍对所有输入返回 `.failure(.verificationPending)`；
> `AlarmKitVerificationChecklist` 十二项全部保持「待真机验证」；`resolveChannel` 永不返回 `.alarmKit`。
> 本轮（复审三轮）只做评估与计划，不改变上述状态；任何交付物不得把 AlarmKit 描述为已工作。
>
> 参考：Apple AlarmKit 文档 <https://developer.apple.com/documentation/AlarmKit>、
> WWDC25 session 230（AlarmKit 自定义声音）。具体类型名与签名以 Xcode 26 SDK 头文件为准，本文不臆造 API。

## 一、七项评估结论（手册 §8）

### 1. iOS 26+ 编译分支与 API availability —— 现状可用性守卫已就位，真实分支未实现

- 现状（`TimeChime/Core/AlarmKitScheduler.swift`）：
  - 编译期探测 `#if canImport(AlarmKit)` → `isSDKAvailable`；
  - 运行时判定 `if #available(iOS 26.0, *)` → `availability()` 返回 `.verificationPending`（SDK/系统满足但清单未过）；
  - 部署目标保持 `IPHONEOS_DEPLOYMENT_TARGET = 18.0`，iOS 18–25.x 一律走普通通知；`.osTooOld(minRequired: 26)` 与 `.sdkUnavailable` 均有独立分类。
- 当前云端 CI 使用 Xcode 16.4（iOS 18.5 SDK），`canImport(AlarmKit)` 为 false，故 CI 上 `availability()` 实测为 `.sdkUnavailable`，iOS 18.5/18.6 模拟器无法编译/运行 Android 无关的 AlarmKit 分支——这是预期行为，单测已覆盖三种回退路径。
- 待办：在具备 **Xcode 26 + iOS 26 SDK** 的 macOS 环境中确认 `canImport(AlarmKit)` 为 true、骨架在 `#if canImport(AlarmKit)` 分支内的真实类型引用能够编译（首项即验证清单第 1 项）。在此之前不要把 AlarmKit 相关代码写进 `#if` 之外，以免破坏 iOS 18 兼容构建。

### 2. `NSAlarmKitUsageDescription` 配置准备 —— **当前未配置，接入时必须补齐**

- 现状：工程使用 `GENERATE_INFOPLIST_FILE = YES`，`project.pbxproj` 仅配置了 `INFOPLIST_KEY_CFBundleDisplayName`、`INFOPLIST_KEY_UIApplicationSceneManifest_Generation`、`INFOPLIST_KEY_UIApplicationSupportsIndirectInputEvents`、`INFOPLIST_KEY_UILaunchScreen_Generation`、`INFOPLIST_KEY_UISupportedInterfaceOrientations(_iPad)`，**没有** `INFOPLIST_KEY_NSAlarmKitUsageDescription`，也没有独立 Info.plist。
- 结论：AlarmKit 未接入，当前无需该键；**一旦开始真实接入**，必须在 Debug/Release 两个 target 配置中补充
  `INFOPLIST_KEY_NSAlarmKitUsageDescription = "准点报时需要使用闹钟功能，在设定时间为你播报当前时间。"`（文案可再打磨），并在归档产物 Info.plist 中核对键存在。缺失会导致授权请求被系统拒绝或提交审核被拒。
- 本计划不提前写入该键：避免在未接入时向用户展示无意义的权限说明。

### 3. 授权请求、状态读取、授权变化监听 —— 设计已定义，骨架阶段不发起真实请求

- 现状：`requestAuthorization()` 为骨架，只写诊断日志并返回 `false`；`ScheduleError.notAuthorized` 已独立分类，与通知授权互不依赖（见 README §七）。
- 设计（接入时实现）：
  - **状态读取**：通过 AlarmKit 的 `AlarmManager`（以 SDK 为准）读取当前授权状态，映射为工程内枚举（未决定 / 已授权 / 已拒绝），不再使用 `Bool`。
  - **请求时机**：仅在用户于设置页**明确选择**「闹钟级报时（AlarmKit）」且系统满足 iOS 26+ 时请求；不得在首次启动时静默弹窗。
  - **变化监听**：订阅系统授权状态变化（SwiftUI 侧用 `@Observable`/通知或视图刷新触发重新解析通道）；授权被撤销（验证清单第 11 项）时，已提交的系统闹钟按系统行为处理，App 侧将设置页状态回退为「未授权」并提示，同时把后续计划回退到普通通知，不静默失败。
  - **与通知授权的关系**：两者独立存储、独立提示；AlarmKit 授权变化不修改通知授权状态，反之亦然。
- 验收：容器单测覆盖状态映射与回退分支；真机验证清单第 2、11 项给出实测记录。

### 4. 自定义声音文件格式与位置 —— 预生成 WAV 已具备，位置/格式须按 AlarmKit 要求实测

- 现状：报时语音由 `AVSpeechSynthesizer` 预渲染为 16-bit PCM WAV（`Library/Sounds/` 内，内容哈希命名，`< 30s`），主报时与提前提示音（`chime-ding-prelude.wav`）均为预生成文件；触发时不运行 App 实时 TTS。
- AlarmKit 要求（以 WWDC25 session 230 与 Xcode 26 SDK 为准）：自定义声音需为系统支持的音频格式/时长，并放在 **App 包资源或 App Group 共享容器**等系统可读取的位置——**不是**任意沙盒 `Library/Sounds` 路径就能直接使用。现有 `Library/Sounds` 位置是为 `UNNotificationSound` 设计的，接入 AlarmKit 时需评估：
  1. 将渲染产物同时写入 App Group 共享容器（或打包进 bundle 的短提示音），并保持内容哈希版本化与对账/清理逻辑一致；
  2. WAV 格式是否被 AlarmKit 接受、最大时长限制、音量/响度叠加（当前 `LoudnessEnhancer` 仅作用于 App 内自建 `AudioTrack`，对系统播放的预渲染文件不生效——需在渲染阶段做峰值归一化，或在接入时评估可行方案）；
  3. 验证清单第 4 项（声音保存位置/格式）与第 5 项（锁屏播放）给出真机结论前，不宣称自定义声音可用。
- 不做：不在 App Intent 中执行后台 TTS（系统不保证触发时运行 App；违背预生成原则）。

### 5. 每 15 分钟多个 AlarmKit 闹钟的资源限制评估 —— **高风险项，需滚动窗口或回退策略**

- 负荷测算：
  - 单个「每 15 分钟」条目 = 每天 96 次触发；若按星期选择（7 天全选）展开为 7×96 = 672 个独立触发实例；若同时存在提前 10/30/60 秒提示音，则再翻倍。
  - 系统闹钟（AlarmKit）数量存在上限，超出时系统返回 `maximumLimitReached` 一类容量错误（验证清单第 10 项）；上限具体数值官方未在文档中给出稳定承诺，必须真机实测。
- 评估结论：
  - **不建议**把 15 分钟级高频报时全量提交为 AlarmKit 闹钟；默认通道继续是普通通知（iOS 对待处理的本地通知数量同样存在系统资源限制，实际可用容量可能受系统版本、设备状态及其他应用通知影响；现有 `ScheduleEvidenceBuilder`/`NotificationScheduler` 会读取系统实际待处理通知、核对目标预约，并按 main/prelude 实例记录部分失败并提示）。
  - 若未来启用 AlarmKit：为每条条目只预约**最近 N 天 / 最近的若干个**闹钟实例（滚动窗口，例如仅当日或次日，App 被唤醒/打开时顺延补齐），并对「每 15 分钟」类条目设独立配额（如最多占 M 个系统闹钟），其余实例回退普通通知；主报时与提前提示音分别计入配额，可配置为仅主报时走 AlarmKit。
  - 窗口策略须在 App 不运行时仍能续排：优先使用 AlarmKit 支持的系统重复/相对时间能力（若 SDK 支持），否则需依赖用户打开 App 续排并在 UI 明示「闹钟级仅保证未来 N 次」——此取舍在真机验证前不下最终结论。

### 6. `maximumLimitReached` 等错误处理 —— 分类已就位，映射待接真实 API

- 现状：`AlarmKitScheduler.ScheduleError` 已含 `.sdkUnavailable` / `.osTooOld` / `.notAuthorized` / `.capacityExceeded` / `.verificationPending` / `.internalError(String)`；骨架阶段所有预约返回 `.verificationPending`，UI 如实显示失败原因并回退通知通道。
- 接入时映射（以 SDK 错误类型为准）：
  - 容量/数量上限错误（`maximumLimitReached` 或等效）→ `.capacityExceeded`，提示「闹钟级报时数量已达系统上限，请减少条目或等待窗口顺延」，**不**显示成功；
  - 授权拒绝/撤销 → `.notAuthorized`；
  - 系统不支持/版本过低 → `.sdkUnavailable` / `.osTooOld`；
  - 其他 → `.internalError(描述)` 并写诊断日志。
- 要求：预约结果逐条回传，部分失败必须计数并展示（与通知通道的「有 N 条报时未成功安排系统通知」一致口径），不得把部分失败汇总成整体成功。

### 7. 分阶段开发计划（可单独实施）

| 阶段 | 内容 | 退出条件（门闸） |
|---|---|---|
| **P0 环境与编译** | 在 macOS + Xcode 26 + iOS 26 SDK 确认 `canImport(AlarmKit)` 为 true；核对 API 形状；Debug/Release 增加 `INFOPLIST_KEY_NSAlarmKitUsageDescription`；展示名/部署目标不变 | 工程在 iOS 18 与 iOS 26 SDK 下均能构建；归档 Info.plist 含使用说明键；清单第 1 项通过 |
| **P1 授权与状态** | 实现授权状态读取/请求/变化监听；设置页展示真实状态；`resolveChannel` 仅在 `.ready` + 清单全过时返回 `.alarmKit` | 清单第 2、11 项真机实测记录；单测覆盖状态映射与回退 |
| **P2 单次短延迟闹钟** | 实现 `schedule`/`cancel` 真实调用（仅测试入口，默认通道不变）；自定义声音位置/格式按 §一.4 方案落位；短延迟（约 2 分钟）测试闹钟 | 清单第 3、4、5 项通过：锁屏播放自定义中文 WAV 有录音/录像证据 |
| **P3 生命周期与容量** | 强退/重启/BFU 行为测试；`capacityExceeded` 映射与部分失败 UI；15 分钟/多条目的滚动窗口与配额策略原型 | 清单第 6、7、8、9、10 项记录；容量策略有真机数据支撑 |
| **P4 双通道与灰度** | 默认仍为普通通知；用户主动选择「闹钟级」且清单 12 项全过才启用；回退路径回归 | 清单第 12 项（系统展示、静音、专注、停止/稍后行为）记录；全量回归 211+ 项单测不降覆盖 |
| **P5 iOS 27 音量矩阵** | 实现完成后按 README/报告中的 7 行真机矩阵测试 AlarmKit 路径（Match Ringtone Volume 开/关 × 闹钟音量低/高 + Shortcuts 设置） | 有真机记录前，文档仅写「待验证」，不宣称受「闹钟与计时器」独立音量控制 |

**当前所在阶段：P0 之前（仅骨架 + 本计划）。** 本轮不启动 P0–P5，等待具备 iOS 26/27 真机与 Xcode 26 环境后按阶段推进，每阶段完成即更新 `AlarmKitVerificationChecklist` 对应项状态与证据。

## 二、明确不做的事

- 不为 iOS 27 音量适配而仓促接入 AlarmKit；不把骨架或回退路径描述为 AlarmKit 已工作。
- 不使用私有 API、不改系统音量、不模拟点击、不自动执行快捷指令（见 README 中 iOS 27 音量边界说明）。
- 不把普通通知（UserNotifications）的送达/音量行为与 AlarmKit 混为一谈；两条路径分别验证、分别描述。
