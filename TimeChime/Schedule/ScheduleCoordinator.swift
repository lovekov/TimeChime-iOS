import Foundation
import SwiftUI
import UserNotifications

/// 应用总协调器：持有报时列表与设置状态，负责渲染 → 调度对账 → 漏报审计 → 音频生命周期清理的全链路
/// （对应 Android `MainActivity` + `ChimeService` + `ChimeScheduler` 的编排职责）。
@MainActor
final class ScheduleCoordinator: ObservableObject {

    // MARK: - 发布状态

    @Published var items: [ChimeItem] = ChimeStore.load() {
        didSet { ChimeStore.save(items) }
    }
    /// 触发界面刷新的设置版本号（设置改动 +1，驱动重排）。
    @Published var settingsVersion = 0
    @Published var masterEnabled: Bool = ChimeSettings.isMasterEnabled()
    @Published var authStatus: UNAuthorizationStatus = .notDetermined
    /// 授权 + 系统通知设置（声音/提醒/时间敏感）的完整评估结果（手册 §8）。
    @Published var authAssessment: NotificationAuthAssessment = NotificationAuthPolicy.assess(.unknown)
    @Published var pendingCount = 0
    @Published var testScheduledAt: Int64 = 0
    @Published var missedRecords: [MissedRecord] = MissedChimeStore.records()
    @Published var isRendering = false
    @Published var lastError: String?
    /// 最近一次调度对账报告（成功/失败数量、失败分类）。
    @Published var lastScheduleReport: ScheduleReport?
    /// 未能完整安排系统预约的报时条目（列表行/状态卡显示警告，不显示为已成功启用）。
    @Published var failedItemIds: Set<Int64> = []

    private let renderer = SpeechRenderer()
    private var refreshTask: Task<Void, Never>?
    /// 最近一次全量重排的目标计划引用的声音文件名（防止清理误删刚渲染的文件）。
    private var lastPlanSoundFiles: Set<String> = []

    // MARK: - 生命周期

    func onAppear() {
        Task {
            await refreshAuthStatus()
            await auditMissedAndReschedule(reason: "启动")
        }
    }

    /// 回到前台：权限/设置复查 + 漏报审计 + 全量重排（手册 §8.5：从系统设置返回后重新检查）。
    func onSceneActive() {
        Task {
            await refreshAuthStatus()
            await auditMissedAndReschedule(reason: "回前台")
        }
    }

    func refreshAuthStatus() async {
        let snapshot = await NotificationScheduler.authorizationSnapshot()
        authAssessment = NotificationAuthPolicy.assess(snapshot)
        switch snapshot.level {
        case .authorized: authStatus = .authorized
        case .denied: authStatus = .denied
        case .notDetermined: authStatus = .notDetermined
        case .provisional: authStatus = .provisional
        case .ephemeral: authStatus = .ephemeral
        case .unknown: break
        }
        pendingCount = await NotificationScheduler.pendingCount()
        DiagLog.log("通知授权刷新：\(authAssessment.capability.rawValue)（\(authAssessment.title)），声音=\(snapshot.soundEnabled)，时间敏感=\(snapshot.timeSensitiveEnabled)")
    }

    /// 用户明确启用后台报时时申请通知权限（手册 §8.4：notDetermined 仅在用户明确启用时才请求）。
    func requestNotificationPermission() async {
        let granted = await NotificationScheduler.requestAuthorization()
        DiagLog.log("通知授权请求结果：\(granted ? "已允许" : "未允许")")
        await refreshAuthStatus()
        await rescheduleAll(reason: "申请通知权限")
    }

    // MARK: - 全量重排

    /// 全量重排：先漏报审计（三态判定，结合系统送达证据），再渲染全部语音文件并按对账模型重排通知。
    func auditMissedAndReschedule(reason: String) async {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let zone = ChimeSettings.zone()
        let delivered = await NotificationScheduler.deliveredEvidence()
        let evidenceEntries = ScheduleEvidenceStore.load()
        let legacyEvidence = ScheduleEvidenceStore.loadLegacy()
        let quietEnabled = ChimeSettings.isQuietEnabled()
        let quietStart = ChimeSettings.quietStart()
        let quietEnd = ChimeSettings.quietEnd()

        var entries: [MissedAuditEntry] = []
        for item in items {
            let saved = ChimeSettings.nextFire(for: item.id)
            var inQuiet = false
            if saved > 0, quietEnabled {
                let minuteOfDay = ChimeTimeMath.minuteOfDay(nowMillis: saved, zone: zone)
                inQuiet = ChimeTimeMath.isInQuietPeriod(minuteOfDay, quietStartMinute: quietStart, quietEndMinute: quietEnd)
            }
            // 只取与该次主报时触发实例（itemId + main + expectedFireMillis）匹配的实例级证据；
            // 旧版 item 级记录仅在没有实例证据时作保守参考（不会用于判定确定漏报）。
            let mainEvidence = MissedAuditor.mainEvidence(forItem: item.id,
                                                          scheduledAtMillis: saved,
                                                          in: evidenceEntries)
            entries.append(MissedAuditEntry(itemId: item.id,
                                            summary: "\(item.displayTime)（\(item.daysDisplayText())）",
                                            expectedFireMillis: saved,
                                            scheduleEvidence: mainEvidence,
                                            inQuietPeriod: inQuiet,
                                            legacyScheduleEvidence: mainEvidence == nil ? legacyEvidence[item.id] : nil))
        }
        let outcomes = entries.map {
            MissedAuditor.audit(entry: $0, nowMillis: now, delivered: delivered, deliveredAvailable: true)
        }
        MissedChimeStore.apply(outcomes, nowMillis: now)
        // 清理已删除计划对应的无效审计记录与调度证据。
        let validIds = Set(items.map(\.id))
        MissedChimeStore.pruneKeeping(validItemIds: validIds)
        ScheduleEvidenceStore.pruneKeeping(validItemIds: validIds)
        for o in outcomes where o.shouldRecord {
            DiagLog.log("漏报审计：\(o.summary) 状态=\(o.status.displayName)（\(o.status.rawValue)）证据=\(o.evidence)")
        }
        missedRecords = MissedChimeStore.records()
        await rescheduleAll(reason: reason)
    }

    /// 渲染全部条目的提示音并按对账模型重排通知（幂等）。
    /// 流程：计算目标计划（desired）→ 与系统 pending 做差集 → 删除 stale/changed →
    /// 新增 missing/changed → 以系统实际 pending 复核 → 记录调度证据 → 输出 ScheduleReport →
    /// 清理未被任何 pending/delivered/计划/预览引用的音频文件。
    /// 任何渲染失败、添加失败、容量限制都会进入报告并反馈到界面，不静默显示为成功。
    func rescheduleAll(reason: String) async {
        guard masterEnabled, !items.isEmpty else {
            // 目标计划为空：对账会把本 App 所有旧的报时通知作为 stale 清除。
            let report = await NotificationScheduler.applyPlan(desired: [])
            ChimeSettings.defaults.removeObject(forKey: "missed_pending_marker")
            lastPlanSoundFiles = []
            if !masterEnabled {
                ScheduleEvidenceStore.clear()
                MissedChimeStore.clear()
                missedRecords = []
            }
            await cleanupUnreferencedSounds()
            lastScheduleReport = report
            failedItemIds = []
            pendingCount = await NotificationScheduler.pendingCount()
            DiagLog.log("总开关关闭或列表为空：已对账清除报时通知（reason=\(reason)）")
            return
        }
        guard authAssessment.canSchedule else {
            lastError = authAssessment.message
            let failures = items.map {
                ScheduleFailure(identifier: "", itemId: $0.id, kind: .notAuthorized,
                                detail: "「\($0.displayTime)」未安排：\(authAssessment.title)")
            }
            lastScheduleReport = ScheduleReport(desiredCount: 0, addedCount: 0, removedCount: 0,
                                                unchangedCount: 0, pendingAfter: pendingCount,
                                                failures: failures)
            failedItemIds = Set(items.map(\.id))
            DiagLog.log("通知未授权（\(authAssessment.capability.rawValue)），跳过重排（reason=\(reason)）")
            return
        }

        isRendering = true
        defer { isRendering = false }

        // 双通道解析（手册 §10.1/§10.4）：闹钟级模式仅在 AlarmKit 可用且 §10.2 真机验证
        // 清单全部通过后才启用；骨架阶段任何不可用路径都自动回退普通通知（§10.3.9），
        // 并把回退原因写入诊断日志与 lastError 如实告知用户——不静默、不伪造成功。
        let resolved = AlarmKitScheduler.resolveChannel(mode: ChimeSettings.channelMode(),
                                                        availability: AlarmKitScheduler.availability())
        if case .notificationsFallback(let reason) = resolved {
            DiagLog.log("闹钟级报时回退普通通知：\(reason)")
            lastError = "闹钟级报时当前不可用（\(reason)），本次仍按普通通知报时"
        }

        var keepSounds = Set<String>()
        var soundNames: [Int64: String] = [:]
        var failures: [ScheduleFailure] = []
        /// 本次为各条目写入的「下次触发时刻」（供调度证据定位主报时实例）。
        var nextFireByItem: [Int64: Int64] = [:]
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let zone = ChimeSettings.zone()
        let fixedZone = ChimeSettings.fixedZone()
        let zoneName = fixedZone == nil ? "" : ChimeTexts.zoneDisplayName(ChimeSettings.zoneIdText())

        for item in items {
            // 计算并记录下次触发时刻（卡片展示 + 漏报审计）。
            let next = ChimeTimeMath.nextTriggerMillis(hour: item.hour, minute: item.minute,
                                                       nowMillis: now, zone: zone,
                                                       daysMask: item.daysOfWeek)
            ChimeSettings.setNextFire(next, for: item.id)
            nextFireByItem[item.id] = next

            var settings = RenderSettings.current(zoneName: zoneName)
            settings.customText = item.label
            let outcome = await renderer.render(hour: item.hour, minute: item.minute,
                                                settings: settings, purpose: .item(item.id))
            switch outcome {
            case .success(let rendered):
                keepSounds.insert(rendered.soundFileName)
                soundNames[item.id] = rendered.soundFileName
            case .failure(let failure):
                DiagLog.log("条目 \(item.id) 语音渲染失败：\(failure.userMessage)")
                let kind: ScheduleFailureKind
                if case .singlePassTooLong = failure { kind = .soundTooLong } else { kind = .soundFileMissing }
                failures.append(ScheduleFailure(identifier: "", itemId: item.id, kind: kind,
                                                detail: "「\(item.displayTime)」\(failure.userMessage)"))
            }
        }

        // 提前提示音：模式为提前 N 秒时排第二组通知（叮咚音直接用打包资源）。
        var preludeFile: String? = nil
        if ChimeSettings.dingLeadSeconds() > 0, let ding = ChimeDing.samples() {
            let preludeName = SoundNaming.preludeFileName
            let url = SpeechRenderer.soundsDirectory()?.appendingPathComponent(preludeName)
            if let url, (try? PcmKit.encodeWav(ding.samples, sampleRate: ding.sampleRate)
                    .write(to: url, options: .atomic)) != nil {
                keepSounds.insert(preludeName)
                preludeFile = preludeName
            } else {
                DiagLog.log("提前提示音 \(preludeName) 生成失败，提前提醒将无法播放")
            }
        }

        let quiet = QuietConfig(enabled: ChimeSettings.isQuietEnabled(),
                                startMinute: ChimeSettings.quietStart(),
                                endMinute: ChimeSettings.quietEnd())
        let desired = ChimeNotificationPlanner.desiredRequests(items: items,
                                                               soundFileNames: soundNames,
                                                               preludeSoundFileName: preludeFile,
                                                               leadSeconds: ChimeSettings.dingLeadSeconds(),
                                                               quiet: quiet,
                                                               fixedZone: fixedZone)
        let report = await NotificationScheduler.applyPlan(desired: desired, extraFailures: failures)
        lastScheduleReport = report
        failedItemIds = report.failedItemIds

        // 记录本次调度的实例级证据（供下次漏报审计区分「确定错过」与「可能漏报」）：
        // 精确到 itemId + kind（main/prelude）+ 该实例触发时刻——prelude 失败不污染 main，
        // 某星期失败不扩散到其他日期（最新复审手册 §2/§3）。
        let evidenceAt = Int64(Date().timeIntervalSince1970 * 1000)
        let evidenceEntries = ScheduleEvidenceBuilder.build(desired: desired,
                                                            failures: report.failures,
                                                            itemNextFireMillis: nextFireByItem,
                                                            fixedZoneId: fixedZone?.identifier,
                                                            deviceZone: zone,
                                                            nowMillis: now,
                                                            recordedAtMillis: evidenceAt)
        ScheduleEvidenceStore.replaceAll(with: evidenceEntries)

        // 声音生命周期：仅在删除未被任何 pending/delivered/当前计划/正在试听预览引用的文件。
        lastPlanSoundFiles = keepSounds
        await cleanupUnreferencedSounds()
        pendingCount = await NotificationScheduler.pendingCount()
        if !report.failures.isEmpty {
            lastError = report.summaryText()
        }
        DiagLog.log("全量重排完成（reason=\(reason)）：\(items.count) 条，\(report.summaryText())")
    }

    /// 音频生命周期清理（手册 §6.2/§6.3/§6.4 + 复审 §3：与漏报审计证据解耦）：
    /// - 音频保留集合 = pending 引用的文件（永久） ∪ delivered 送达后短期窗口内的文件 ∪ 当前计划目标 ∪ 正在试听的预览；
    /// - delivered 通知超过保留窗口后音频可回收，但**不删除任何通知元数据**（漏报审计证据继续完整）；
    /// - 存在无法解析音频引用的 pending/窗口内 delivered 时保守跳过删除并记录诊断。
    func cleanupUnreferencedSounds() async {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let snapshot = await NotificationScheduler.soundReferenceSnapshot()
        let decision = SoundLifecycle.retentionDecision(snapshot: snapshot,
                                                        planSoundNames: lastPlanSoundFiles,
                                                        activePreviewNames: PreviewFileTracker.activeFiles(),
                                                        nowMillis: now)
        guard decision.safeToClean else {
            DiagLog.log("音频清理：存在 \(decision.unresolvedCount) 条无法确认音频引用的通知，保守跳过本次删除")
            return
        }
        let report = SpeechRenderer.cleanupSounds(keeping: decision.keep)
        if !report.missingReferenced.isEmpty || !report.failed.isEmpty {
            DiagLog.log("音频清理诊断：被引用但缺失 \(report.missingReferenced.count) 个，删除失败 \(report.failed.count) 个")
        }
    }

    // MARK: - 条目操作

    func add(_ item: ChimeItem) {
        guard !ChimeStore.containsTime(items, hour: item.hour, minute: item.minute) else {
            lastError = "已有 \(item.displayTime) 的报时，无需重复添加"
            return
        }
        items.append(item)
        items.sort { $0.minutesOfDay < $1.minutesOfDay }
        Task { await rescheduleAll(reason: "添加条目") }
    }

    func update(_ item: ChimeItem) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        let others = items.filter { $0.id != item.id }
        guard !ChimeStore.containsTime(others, hour: item.hour, minute: item.minute) else {
            lastError = "已有 \(item.displayTime) 的报时，无需重复添加"
            return
        }
        items[idx] = item
        items.sort { $0.minutesOfDay < $1.minutesOfDay }
        Task { await rescheduleAll(reason: "编辑条目") }
    }

    func remove(_ item: ChimeItem) {
        items.removeAll { $0.id == item.id }
        NotificationScheduler.cancel(itemId: item.id)
        ChimeSettings.removeNextFire(for: item.id)
        // 删除计划后清理对应审计记录与调度证据（手册 §5.2.5）。
        MissedChimeStore.removeRecords(forItem: item.id)
        ScheduleEvidenceStore.remove(itemId: item.id)
        missedRecords = MissedChimeStore.records()
        Task { await rescheduleAll(reason: "删除条目") }
    }

    func toggleMaster(_ enabled: Bool) {
        masterEnabled = enabled
        ChimeSettings.setMasterEnabled(enabled)
        // 对应 Android masterSwitchPlan：关闭即撤销全部通知并清漏报历史。
        if !enabled {
            NotificationScheduler.cancelTest()
            testScheduledAt = 0
            MissedChimeStore.clear()
            missedRecords = []
            ScheduleEvidenceStore.clear()
            items.forEach { ChimeSettings.removeNextFire(for: $0.id) }
        }
        Task {
            // 用户明确开启总开关时，若尚未询问过通知权限才申请（手册 §8.4）。
            if enabled, authAssessment.capability == .notDetermined {
                _ = await NotificationScheduler.requestAuthorization()
                await refreshAuthStatus()
            }
            await rescheduleAll(reason: enabled ? "总开关开启" : "总开关关闭")
        }
    }

    // MARK: - 测试报时

    /// 安排测试报时：渲染测试音（独立 `test-` 命名空间）并排一次性通知；返回触发时间戳（-1 = 失败）。
    func scheduleTestChime() async -> Int64 {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let triggerAt = ChimeTimeMath.nextTestTriggerMillis(nowMillis: now)
        let triggerDate = Date(timeIntervalSince1970: Double(triggerAt) / 1000)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = ChimeSettings.zone()
        let comps = cal.dateComponents([.hour, .minute], from: triggerDate)
        let hour = comps.hour ?? 0, minute = comps.minute ?? 0

        let zoneName = ChimeSettings.isFollowSystemTimezone() ? "" : ChimeTexts.zoneDisplayName(ChimeSettings.zoneIdText())
        var settings = RenderSettings.current(zoneName: zoneName)
        // 测试报时与 Android 一致：固定先叮咚再语音。
        settings.customText = ""
        let outcome = await renderer.render(hour: hour, minute: minute,
                                            settings: settings, purpose: .scheduledTest)
        guard case .success(let rendered) = outcome else {
            if case .failure(let failure) = outcome {
                lastError = "测试报时：\(failure.userMessage)"
            } else {
                lastError = "测试报时语音渲染失败"
            }
            return -1
        }
        let text = ChimeTexts.defaultText(hour: hour, minute: minute, zoneName: zoneName)
        let result = await NotificationScheduler.scheduleTest(soundFileName: rendered.soundFileName,
                                                              triggerAtMillis: triggerAt, announceText: text)
        testScheduledAt = result
        if result <= 0 {
            lastError = "测试报时预约失败：请检查通知权限或稍后重试"
        }
        pendingCount = await NotificationScheduler.pendingCount()
        // 预约替换后清理不再被引用的旧测试音频（新文件被 pending 引用会被保留）。
        await cleanupUnreferencedSounds()
        return result
    }

    func cancelTestChime() {
        NotificationScheduler.cancelTest()
        testScheduledAt = 0
        Task {
            await refreshAuthStatus()
            // 测试通知取消后，其音频不再被 pending 引用，允许清理（手册 §6.5）。
            await cleanupUnreferencedSounds()
        }
    }

    // MARK: - 设置变更入口

    /// 设置面板改动后调用：去抖 1 秒全量重排（避免滑杆连续回调导致重复渲染）。
    func settingsChanged() {
        objectWillChange.send()
        refreshTask?.cancel()
        refreshTask = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            await auditMissedAndReschedule(reason: "设置变更")
        }
    }

    // MARK: - 查询

    /// 全列表的最近一次触发（「下次报时」卡片，复审手册第三阶段）：
    /// 复用与通知调度一致的有效性规则——排除静默时段内**不会生成通知**的计划；
    /// 最近一条计划在静默时段时继续找下一条有效计划；全部计划静默时返回 nil（UI 显示空态）。
    /// 静默参数与 `rescheduleAll` 完全同源（ChimeSettings），不复制第二套算法。
    func nextUpcoming() -> (item: ChimeItem, atMillis: Int64)? {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let zone = ChimeSettings.zone()
        let quietEnabled = ChimeSettings.isQuietEnabled()
        let quietStart = ChimeSettings.quietStart()
        let quietEnd = ChimeSettings.quietEnd()
        var best: (ChimeItem, Int64)?
        for item in items where masterEnabled {
            let t = ChimeTimeMath.nextValidTriggerMillis(hour: item.hour, minute: item.minute,
                                                         nowMillis: now, zone: zone,
                                                         daysMask: item.daysOfWeek,
                                                         quietEnabled: quietEnabled,
                                                         quietStartMinute: quietStart,
                                                         quietEndMinute: quietEnd)
            guard t > 0 else { continue }
            if best == nil || t < best!.1 { best = (item, t) }
        }
        return best.map { ($0.0, $0.1) }
    }

    /// 清除已送达的报时通知（漏报自查的「已读」操作），随后清理不再被引用的音频。
    func clearDeliveredNotifications() {
        Task {
            await NotificationScheduler.clearDelivered()
            await cleanupUnreferencedSounds()
        }
    }
}
