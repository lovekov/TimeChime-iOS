# TimeChime iOS 版（准点报时）· 构建与移植说明

对应 Android 正式版 **v5.1.0（vc143）** 的 iOS 移植工程。SwiftUI 编写，纯本地应用，无网络权限、无第三方依赖。

> **验证状态（2026-12-23 更新，云端 macOS 真模拟器已全绿）**：
> ① **纯逻辑层已真实编译并通过全部单测**——在 Linux 官方 Swift 6.0.3 容器中 `swift test` 执行 **212 项用例 0 失败**（Core 层 18 个文件 + 16 个测试文件完整参与编译；用例数随实施手册逐阶段增长：初验 33 → P0 后 94 → P1 后 141 → 四阶段终版 163 → 复审一轮 166 → 复审二轮 183 → 复审三轮 206 → **收尾轮 212**）。首验阶段抓出并修复 4 个问题：`Int/Double` 除法编译错误（ChimeSettings.formatSpeechRate）、**WAV 解码负采样必崩的 `Int16(65535)` trap**（PcmKit.decodeSample，`Int16(bitPattern:)` 修复）、**提前响铃「秒」减到「分钟」上的 60 倍误差**（NotificationScheduler，改为秒域换算）、以及 2 处测试时间锚点错误（`1_797_876_000_000` 实为 02:00 CST 而非注释所写 10:00）。**该 Linux 容器结果仅覆盖纯逻辑层（Core），不等于完整 iOS App 已通过 Xcode 构建**（Apple 平台编译与测试见 ②，真机见 §六/回归清单）。
> ② **UI / 通知 / 音频渲染三层已在 Apple 平台真实编译并通过测试**——GitHub Actions 云端**双工具链**（`macos-15` Xcode 16.4 + `xcode-27` Xcode 27.1，均为 arm64）各自执行 `xcodebuild test`：**各 217 项（212 容器项 + 5 渲染集成项）0 失败**；两套工具链的 `xcodebuild archive` 亦均成功产出未签名 IPA（见 ④）。
> ③ **AlarmKit 为技术验证骨架**：代码已就位（可用性守卫/失败分类/双通道解析），但手册 §10.2 十二项清单**全部待真机验证**——验证完成前用户选择「闹钟级报时」仍自动按普通通知执行并如实提示，绝不伪造成功。
> ④ **云端验证记录（最新：commit `c258cd7` 定版冻结轮，2026-12-23）**：`iOS Tests (Simulator)` run `51319634262` **5 个 job 全绿（attempt 3）**——`Swift Package tests (Linux container)`（`ubuntu-26.04` + Swift 6.0 容器，按手册 §6 命令 `swift test --jobs 1`，**212 项 0 失败**）、`iOS Tests (Simulator · Xcode 16.4)`（`macos-15`/Xcode 16.4 16F6/iOS 18.5 SDK，iPhone 16 Pro 模拟器，**217 项 0 失败** 56.0s）、`iOS Tests (Simulator · Xcode 27)`（`xcode-27` 官方镜像/macOS 27.0.1 arm64/Xcode 27.1 27A9275/iOS 27.1 SDK，iPhone 18 Pro 模拟器，**217 项 0 失败** 80.4s；job 内另含 `swift package resolve` 与 `swift build --target TimeChime` 编译核验）、`App launch smoke (Xcode 16.4)`（iPhone SE：构建 ✅ → 启动 12s 存活 pid 6599 → 诊断日志含「授权刷新」→ 无崩溃报告）、`App launch smoke (Xcode 27)`（iPhone 18 Pro（iOS 27.2 运行时）：构建 ✅ → 启动 12s 存活 pid 5336 → 无崩溃报告，截图 711,603 B 成功；诊断日志检查为 ⚠️ 异步窗口未命中，非判定项）；两个测试 job 均已实际执行本户新增守卫：`xcodebuild -list`（输出 `Schemes: TimeChime`）与工具链版本断言（期望 `Xcode 16.x` / `Xcode 27.x`，Runner 镜像变更须显式失败不得静默）；两套测试日志均 0 条编译警告。`iOS Build (unsigned IPA)` run `51319634254` 双 job ✅（attempt 3，均 `ARCHIVE SUCCEEDED`、均通过工具链版本守卫，各仅 1 条既有界面方向提示）：`Archive (Xcode 16.4)` → `TimeChime-unsigned.ipa`（517,109 字节，SHA-256 `b4b8b18f62d0e19ea56311dd65516f2904e4cbd816c20e923492f632d307e60a`）、`Archive (Xcode 27)` → `TimeChime-unsigned-xcode27.ipa`（519,886 字节，SHA-256 `02d67d4b19e034cfe5c6ee9498df897eeeccc0b2c7ba0394de97b798fab74ba6`）；两 IPA 均经 Verify archive 断言（`com.timechime.app` / 准点报时 / 1.0.0(1) / minOS 18.0 / arm64 / 含 Assets.car 与 chime_ding.wav）。过程如实记录：本轮 macOS job 多次被 GitHub 侧排队取消（基础设施异常，经 rerun-failed-jobs 重试至全绿，非代码失败——Build run attempt 1/2 中 `Archive (Xcode 27)` 两度被取消、attempt 3 全绿；Tests run attempt 1/2 中 4 个 macOS job 两度被取消、attempt 3 全绿）。历史：commit `3f1e009` 收尾轮 run `51288830933` attempt 6 五 job 全绿（212/217/217 + 双 smoke；build `51277514010` 双 IPA 516,611 B `7e19eed3…` / 519,886 B `5917f545…`）；commit `8b7fd9e` 复审三轮 run `51241899348` 211 项 0 失败 + smoke ✅、build `51247622557` IPA 516,863 B `d2d7544c…`；commit `c3206c9`（原 `9babe3e` 重写作者）复审一轮 171 项（IPA 501,516 B、`3ce30c75…`）；commit `a614e95`（原 `46b92ad`）复审二轮 188 项（IPA 503,930 B）；commit `91bc5c1` 首轮云测 168 项全绿。**以上均为 macOS 模拟器 / Linux 容器结果，不是 iPhone 真机验证**。

---

## 一、iOS 版本适配口径

| 项 | 取值 | 说明 |
|---|---|---|
| 部署目标 | **iOS 18.0** | 支持能够升级到 iOS 18.0 及以上系统的 Apple 官方兼容设备；具体机型范围以 Apple 官方列表为准 |
| 构建环境 | **Xcode ≥ 16.2（工程格式要求）；双工具链云端实测：Xcode 16.4（`macos-15`，iOS 18 SDK）与 Xcode 27（`xcode-27`，iOS 27 SDK）** | GitHub Actions `macos-15`（Xcode 16.4）+ `xcode-27`（GitHub 官方 Xcode 通用镜像，macOS 27 arm64）双轨分别编译、测试、归档；Linux Swift 6.0 容器 `swift test` 纯逻辑层；部署目标保持 `IPHONEOS_DEPLOYMENT_TARGET = 18.0`，不为通过新 Xcode 提高最低系统；iOS 27 专属说明文案仅按系统版本展示，不依赖不可用 API |
| iOS 27 / 28 | **向前兼容 + iOS 27 两类系统音量说明** | 以最新 SDK 构建的应用默认可在后续系统版本运行；iOS 27 在系统「设置 → 声音与触感」区分两类音量——「闹钟与计时器（Alarms and Timers）」与「提醒与系统声音（Alerts and System Sounds）」，本版在 **iOS 27+** 的设置页新增说明区块与「打开本 App 的系统设置」入口（仅说明：明确普通通知（UserNotifications）不能断定使用「闹钟与计时器」独立音量，建议检查提醒/通知声音设置并实际试听；不提供假滑块、不调用私有 API、不自动执行快捷指令、不保证突破静音/专注/系统音量限制）；普通通知与 AlarmKit 的音量关系均**待 iOS 27 真机验证**。iOS 28 预计 2027 年发布，发布后建议按本文「回归清单」复测一次 |
| iOS 26+ 增强 | **AlarmKit（技术验证骨架已就位）** | iOS 26 起系统提供真正的闹钟 API（可穿透专注/静音、带系统响铃 UI）。本版已内置 `AlarmKitScheduler` 技术验证骨架与「报时通道」设置项（默认普通通知；选择闹钟级在验证完成前自动回退普通通知并如实提示）；§10.2 十二项清单待真机验证后接入真实实现 |

> 说明：用户要求的「适配 iOS 18 到最新的 28」中，**iOS 28 截至目前（2026-12）尚不存在**（苹果最新正式版为 iOS 27.3.1）。本工程落地为「部署目标 18.0 + 最新 SDK 构建 + 向前兼容 27/28」，即 iOS 18.0～当前最新全版本可安装运行，iOS 28 发布后天然兼容。

## 二、平台差异与设计决策（Android → iOS）

iOS 没有 `AlarmManager` + 前台服务，也没有第三方可用的系统闹钟通道，报时改用**本地通知**承载，几处关键差异：

| 能力 | Android 实现 | iOS 实现 | 用户可见差异 |
|---|---|---|---|
| 定点触发 | AlarmManager 精确闹钟 + 前台服务播报 | `UNCalendarNotificationTrigger` 日历触发器：**每天启用压缩为 1 个每日重复请求**；非连续星期按启用日每周重复（每星期几一个请求）；提前提醒单独一条并**保留秒级触发时间** | 整体相近但**非完全等效**：触发由系统通知中心接管（无前台进程参与，受通知权限/专注模式影响，声音上限 30 秒）；重启后由系统接管，无需 BOOT 广播/每日自愈 |
| 播报声音 | 到点现场 TTS 合成播报 | **排程时离线渲染** TTS 为 WAV，作为自定义 `UNNotificationSound`（写入 `Library/Sounds`） | 触发瞬间即出声（零合成延迟）；代价是改设置后需重新渲染 |
| 语音长度 | 无上限 | 系统上限 30 秒，本工程按 **29 秒安全阈值**（严格小于）收紧：超限**整遍移除**重复段，绝不截断单句；单遍完整语音仍超限则明确报错拒绝生成 | 默认播 2 遍 + 叮咚通常 12～20s，正常设置不会触顶；触顶时提示调快语速/缩短文本 |
| 提前提示音 | 提前 N 秒响铃循环叮咚至整点 | 提前 N 秒发第二条通知，**叮咚响一次（1.75s）**；触发时间**保留秒级精度**（提前 10 秒即 xx:59:50、提前 30 秒即 xx:59:30，不再截断到分钟）；跨午夜自动换算星期（如周一 00:00 提前 30 秒 → 周日 23:59:30）；**独立应用静默时段**（主报时放行≠提前放行） | iOS 单次不循环（通知声音无循环机制） |
| 静默时段 | 到点时进程判定跳过 | **调度时判定**：主报时与提前叮咚**分别判断**，落静默区间的时刻直接不排通知（区间语义 [start, end)，支持跨午夜，含开始边界）；首页「下次报时」只显示静默时段外的有效计划，全部计划都在静默内时显示提示而非错误时间 | 行为一致 |
| 响度增强 | `LoudnessEnhancer` 播放时叠加 | **渲染时**对 PCM 叠加增益（+3/+6dB，饱和钳制） | 效果一致 |
| 自动最大音量/播后恢复音量 | 播报时拉满音量再还原 | 无对应（通知音量随系统通道）。iOS 27 起系统区分「闹钟与计时器」与「提醒与系统声音」两类音量（仅系统设置/快捷指令层面，**无第三方公开 API 可写**；`AVAudioSession.outputVolume` 仅只读）；本版仅在 iOS 27+ 设置页说明两类音量路径并提供打开本 App 系统设置入口；普通通知是否受「闹钟与计时器」独立音量影响**待真机验证** | App 内无法直接调节系统音量，需前往系统设置调整 |
| 漏报处理 | 重排前捕获 + 漏报对话框 | App 前台时审计漏报（≤20 条记录）+ 对话框 | 一致 |
| 重复播报/语速/前缀/12 小时制/大字号 | 支持 | 支持（默认值与 Android 完全一致） | 无差异 |
| 时区感知 | 支持（跨时区换算） | 支持 | 无差异 |

**星期口径换算**：Android 位掩码 bit0=周一…bit6=周日；iOS `weekday` 1=周日…7=周六。`ChimeItem`/`ChimeTimeMath` 内部已做双向换算，存储格式与 Android 逐字节一致（同一条目数据语义可对照）。

### 调度说明（iOS 通知排程口径）

- **每日重复压缩**：条目每天启用时压缩为 **1 个每日重复** `UNCalendarNotificationTrigger` 请求，由系统每日自动重排，不占用逐日请求额度。
- **非连续星期**：按启用日改为**每周重复**（每星期几一条请求），如仅周一/周三/周五启用 = 3 条每周重复请求。
- **秒级提前**：提前提醒是独立的一条请求，`DateComponents.second` 保留真实秒位；锚点是条目本身的时区口径（跟随系统时区或条目时区覆盖），跨午夜时星期自动回退一天。
- **时区**：条目启用「时区覆盖」时，`DateComponents` 显式指定 `calendar = Gregorian` 与目标 `TimeZone`（跨时区触发时刻恒定）；未启用时只给时分秒、跟随系统时区（用户跨时区后系统自动重算重复通知）。
- **静默时段独立过滤**：主报时与提前叮咚分别判断静默区间——例如静默 21:00–06:00 时，06:00 的主报时照常排（06:00 不在 [21:00, 06:00) 内）、其提前 30 秒（05:59:30）落在静默内被单独取消；21:00 的条目整条不排（区间含开始边界 21:00）。
- **调度证据实例粒度**：每次重排为每个目标请求记录一条实例级证据，键为「条目 ID + 通知类型（main/prelude）+ 该次触发绝对时刻 + 时区」——提前叮咚预约失败只记在 prelude 实例上，**不会污染主报时**；同一计划不同星期/日期的预约结果各自独立，某一天失败不会扩散到其他日期；条目级渲染失败（没有生成任何请求）记为该条目下次主报时实例的明确失败。旧版 v1 item 级记录仅作迁移期保守参考：**不用于判定确定漏报**，下次重排写入 v2 后自动清除。
- **容量与部分失败**：iOS 对待处理的本地通知数量存在系统资源限制，实际可用容量可能受系统版本、设备状态及其他应用通知影响。TimeChime 会读取系统实际待处理通知，核对目标预约，并在预约未被系统保留或创建失败时向用户报告。应用不会仅凭本地请求提交成功就宣称全部报时均已生效。调度写入时逐条 `add` 并核对系统回执：新增失败按系统错误分类；`add` 未报错但不在系统 pending 列表 → 判定系统容量受限（`.capacityLimit`）；应移除的旧请求移除失败 → 判定标识冲突。任何部分失败都会在主页状态卡显示「**有 N 条报时未成功安排系统通知**」的警告，不会静默丢失。
- **容量量级参考**：每 15 分钟节奏会批量生成全天 96 条待处理请求，实际可被系统保留的数量取决于上述系统资源限制、系统版本、设备状态及其他应用通知，可能出现部分失败并触发状态卡警告；每小时 24 条 + 提前翻倍后 48 条同样需关注系统实际保留结果。如需 15 分钟级联建议减少启用星期数或关闭提前提示音以压缩请求量。系统实际容量与送达行为**待真机验证**。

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
│   │   ├── MissedAudit.swift         # 漏报审计三态（确定/可能/未知）+ 送达证据窗口 + 实例级调度证据存储（v2/v1 迁移）
│   │   ├── ScheduleEvidenceBuilder.swift # 按实例构建调度证据（itemId+kind+触发时刻；prelude/日期互不污染）
│   │   ├── VolumeGuidance.swift      # iOS 27 两类系统音量（闹钟与计时器 / 提醒与系统声音）边界与引导文案（无公开 API 声明）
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
├── TimeChimeTests/               # 212 项单元测试（容器实测：调度计划 31/漏报审计 29/通知对账 17/调度证据 17/语音缓冲收集 14/PCM 编解码 10+统计 12/语音组装 8/声音生命周期 18/通知授权 9/AlarmKit 10/播报文案 11/时间数学 8/条目计划 6/iOS 27 音量引导 12；另有渲染集成 5 项仅 Apple 平台运行，Mac 上共 217）
├── Package.swift                 # Linux 逻辑校验包（swift test 用，不参与 Xcode 构建）
├── .gitignore                    # 忽略 SPM/Xcode 构建产物、归档/签名材料与本地 secrets（Package.resolved 不受影响）
├── .github/workflows/ios-tests.yml # GitHub Actions：云端 macOS + 真 iOS 模拟器跑测试（双工具链 + 版本守卫）
├── .github/workflows/ios-build.yml # GitHub Actions：双工具链出未签名 IPA（含归档断言与版本守卫）
├── Docs/README-iOS.md            # 本文件
└── Docs/AlarmKit-开发计划.md      # AlarmKit 单独实施开发计划（本轮只评估与计划，未接入）
```

## 四、在 Mac 上构建（首次）

1. **环境**：macOS 15+ / Xcode 16.4 及以上（云端实测 16.4；工程用 Swift 5 语言模式，≥16.2 即可打开，更高版本向后兼容）。
2. **打开**：双击 `TimeChime.xcodeproj`。工程采用文件系统同步格式（Xcode 16+），源码目录自动入组，无需手动添加文件。
3. **签名**：选中 TimeChime target → Signing & Capabilities → 勾选 Automatically manage signing，选择你的 Apple ID 团队。真机调试用免费个人证书即可（7 天有效期，重装续期）；Bundle ID `com.timechime.app` 如被占用改成自己的即可。
4. **运行**：选真机或模拟器，`Cmd+R`。首次启动请**允许通知**（弹窗会自动请求）。
5. **单测**：`Cmd+U` 运行全部单元测试（容器实测 212 项 + Apple 平台专属渲染集成 5 项 = 217 项，无需设备权限）。
6. **通知技巧**：模拟器上验证整点报时可把系统时间快进到目标分钟前 1～2 分钟，或用「设置 → 通用 → 日期与时间」手动调整。

### 首次构建验证清单

按顺序确认（每项对应 Android 版已验证的行为）：

- [ ] 编译零错误（如有零星编译错误多为 API 细节，按提示修正即可）
- [ ] `Cmd+U` 217 项单测全绿（212 容器项 + 5 渲染集成项）
- [ ] 首启请求通知权限 → 主页权限卡变绿
- [ ] 添加一条 2 分钟后的报时 → 锁屏等待 → 通知弹出且**播放合成语音**（非默认三全音）
- [ ] 「测试报时」按钮：预约 ≥2 分钟后的一次性报时，可取消
- [ ] 编辑条目改文案/语速 → 重新渲染生效
- [ ] 静默时段覆盖该时刻 → 该条不排通知（主页下次报时联动变化；提前叮咚同样被独立过滤）
- [ ] 提前提示音开启 → 整点前 N 秒先响一声叮咚（提前 10/30 秒按秒级精确触发，不截断到分钟）
- [ ] 重启设备 → 通知照常触发（系统接管，无需打开 App）
- [ ] 删除条目/关闭总开关 → 通知与音频文件同步清理

### 没有 Mac？三种远程路径（测试 / 云端模拟器 / 出安装包）

1. **Linux 容器逻辑校验（已在本工程执行通过）**：任何装有 Docker 的机器上
   `docker run --rm -v "$PWD":/work -w /work swift:6.0-jammy swift test`
   即可编译 Core 层并跑完 212 项单测（UI/音频渲染/通知调度层不参与，属 Apple 平台专属）。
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
- **声音文件在哪里**：`Library/Sounds/`（应用沙盒内）。命名带内容哈希版本化：正式报时 `chime-<条目ID>-<内容哈希>.wav`、已预约测试音 `test-<内容哈希>.wav`、试听临时 `preview-<内容哈希>.wav`、提前提示音 `chime-ding-prelude.wav`。清理策略（与漏报审计证据解耦）：**pending 通知引用的音频永久保留**；**已送达（delivered）通知引用的音频只在送达后 24 小时短期窗口内保留**，过期后可回收音频文件（通知元数据不删除，漏报审计证据不受影响）；当前计划目标与正在试听的预览文件保留；存在无法确认音频引用的通知时保守跳过本次删除。且不会覆盖仍被系统通知引用的旧版本（内容哈希版本化）。
- **漏报审计的送达证据口径**：只把「主报时（main）」通知作为主报时已送达的证据；提前叮咚（prelude）送达只证明提前提醒已送达，**不会冒充主报时成功**（否则提前提醒送达会掩盖真正的主报时漏报）。历史通知若无 `kind` 字段，按稳定标识前缀（`chime-main-` / `chime-pre-`）识别，无法识别类型的旧通知不计入 main 证据（保守走「可能漏报」，不产生虚假成功结论）。审计只读系统已送达通知元数据，不受音频文件清理影响。
- **重启后首次解锁前（BFU）能否播出预生成音频**：**未验证，不作承诺**。本工程未显式设置 `NSFileProtectionType`，`Library/Sounds/` 下的 WAV 采用系统文件保护策略（默认 `NSFileProtectionCompleteUntilFirstUserAuthentication`）。该保护级别在设备重启后、**首次解锁前不可读取**：通知请求虽仍由系统保留，但系统此时不保证能读到自定义 WAV，因此**不承诺 BFU 状态下自定义中文语音可播放**（可能静音或回退系统提示音，以真机实测为准）。首次解锁之后（AFU，含再次锁屏）的普通锁屏播放同样需真机单独验证。在目标 iPhone 完成 BFU 真机验证前，本工程不宣称 BFU 自定义语音已支持，也不为 BFU 擅自降低文件保护级别。写入采用 `.atomic` 原子写 + 内容哈希版本化文件名，旧版本文件在通知切换完成后才清理。
- **主页出现「有 N 条报时未成功安排系统通知」警告**：说明部分通知请求未被系统接受（iOS 对待处理的本地通知数量存在系统资源限制，实际可用容量可能受系统版本、设备状态及其他应用通知影响，例如每 15 分钟批量条目或多个整点条目叠加提前提醒）。减少启用星期数、关闭部分提前提示音或删除多余条目后重新进入主页即可重排；具体容量与送达行为以真机实测为准（**待真机验证**）。
- **最短可约时间**：测试报时约在 ≥2 分钟后（对齐整分），与 Android 一致。
- **iPad**：支持（竖屏），同一套 UI 自适应。
- **iOS 27 的两类系统音量（「闹钟与计时器」与「提醒与系统声音」）**：iOS 27 在系统「设置 → 声音与触感」区分两类音量——“闹钟与计时器（Alarms and Timers）”用于系统闹钟、计时器等声音，“提醒与系统声音（Alerts and System Sounds）”用于系统提醒及相关声音；快捷指令 `Set Volume` 也支持按类别设置。**这是系统设置/快捷指令层面的能力，不是 Apple 给第三方 App 的公开 API**：`AVAudioSession.outputVolume` 只是只读系统音量信息，不得伪装成可写接口；本 App 不编造 `setAlarmVolume()`、不使用私有 API、不模拟点击、不自动执行或创建快捷指令自动化；快捷指令音量操作不能描述为 App 内可直接调用的公开 API。当前本 App 使用普通通知（UserNotifications）报时，**不能断定普通通知使用“闹钟与计时器”独立音量**：建议在“设置 → 声音与触感 → 提醒与系统声音”及“设置 → 通知”中检查提醒/通知声音设置并实际试听；普通通知是否跟随“闹钟与计时器”独立音量尚无 iOS 27 真机验证，验证前不作承诺。闹钟级（AlarmKit）路径尚未实现，只有未来真正接入并经真机验证后才能说明其与“闹钟与计时器”音量的关系；实际音量以系统版本、用户授权与设备测试为准，不保证突破静音、专注模式或系统音量限制。iOS 27+ 设备上设置页会显示说明区块（仅文字说明 + 「打开本 App 的系统设置」入口，不提供无效的 App 内音量滑块，也不声称能直达「声音与触感」子页）。如需手动调整，可在快捷指令 App 中主动运行「设置音量」动作（本 App 不会代你运行）。
- **报时声音为什么在静音/低电量下变小**：普通通知声音走通知/提醒音量通道，受静音开关、专注模式、系统提醒音量与通知权限影响；App 内「播报响度 0/+3/+6dB」只作用于 App 自建音频轨（试听与提前合成验证），不会改变系统音量。

## 七、iOS 26+ AlarmKit 技术验证骨架（已就位，待真机验证）

当前用通知承载的已知边界：通知声最长 30 秒、不能像闹钟那样循环响铃、被专注模式规则拦截的极端情况需要用户放行。iOS 26 起的 **AlarmKit** 可以消除这些边界（真闹钟语义、系统响铃 UI、可穿透静音）。

本版已按「先技术验证、不整体替换」原则内置骨架（`TimeChime/Core/AlarmKitScheduler.swift`）：

- **双通道**：设置页「报时通道」可选 普通通知（默认）/ 闹钟级（AlarmKit，iOS 26+）；`resolveChannel` 解析——仅当 用户选闹钟级 + SDK/系统支持 + 真机验证清单全部通过 才启用 AlarmKit，其余一律回退普通通知并给出原因（不崩溃、不静默）。
- **可用性守卫**：`#if canImport(AlarmKit)` 编译期探测 + `#available(iOS 26.0, *)` 运行时判定 + 验证清单门闸；部署目标保持 18.0，18.0–25.x 走通知路径。
- **失败分类**：`ScheduleError` 含 `capacityExceeded`（系统容量）、`notAuthorized`（授权撤销，与通知授权分开管理）、`verificationPending` 等；预约失败如实显示，不显示成功。
- **预生成音频**：闹钟级复用已渲染 WAV（触发时不运行 App 实时 TTS；App Intent 只处理系统支持的用户操作）。
- **待真机验证十二项**（手册 §10.2）：SDK 可用性 / 授权流程 / 中文 WAV 生成 / 声音保存位置格式 / 短延迟测试闹钟锁屏声音 / 强制退出后保留 / 重启后保留 / BFU 读取声音 / 取消·修改·重排 / `maximumLimitReached` 容量 / 授权撤销 / 静音·专注行为记录——清单常量已编码进 `AlarmKitVerificationChecklist`（12 项全 `待真机验证`），有单测防跳步启用。
- **开发计划文档**：`Docs/AlarmKit-开发计划.md`（复审三轮新增，仅评估与计划，**未接入**）——含 iOS 26+ 编译分支现状、`NSAlarmKitUsageDescription` 当前未配置（接入时须补 `INFOPLIST_KEY_NSAlarmKitUsageDescription`）、授权/状态/监听设计、自定义声音格式与位置（现 `Library/Sounds` 为通知设计，AlarmKit 需 App 包或 App Group 可达位置，待实测）、每 15 分钟多闹钟容量风险（96 次/天/条，需滚动窗口或回退）、`maximumLimitReached` → `capacityExceeded` 映射、P0–P5 分阶段计划与门闸。**iOS 27 的「闹钟与计时器」独立音量对 AlarmKit 闹钟是否生效同样待真机验证，当前不作任何宣称。**

## 八、版本与发布

- **当前版本口径（开发版）**：`MARKETING_VERSION = 1.0.0`、`CURRENT_PROJECT_VERSION = 1`（工程内 Debug/Release 与测试 target 已统一）；显示名「准点报时」，Bundle `com.timechime.app`，部署目标 iOS 18.0。
- **iOS 版本号独立规划**：不沿用 Android 的 versionCode 143 作为 iOS build number；首次上架建议 `CFBundleShortVersionString = 1.0.0 (1)` 起步（或按需改为 5.1.0 对齐语义版本，build number 从 1 递增）。
- 分发：TestFlight 或自签安装均可；App Store 上架需另行处理审核（本地通知类应用通常顺利）。
- 图标：`Assets.xcassets/AppIcon.appiconset/AppIcon1024.png`（1024×1024 已内置真实图像：深蓝底 + 白色时钟 10:00 + 金色报时声波）；主屏/设置/通知/系统闹钟场景的显示效果**待真机确认**。
