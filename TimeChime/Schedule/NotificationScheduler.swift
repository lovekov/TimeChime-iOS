import Foundation
import UserNotifications

/// `UNUserNotificationCenter` 对账后端：把 `PlannedChimeRequest` 落到系统 pending 队列，
/// 并如实回报 add/remove 的错误与系统最终 pending 状态给 `NotificationReconciler`。
final class UNNotificationBackend: PendingNotificationBackend {

    private let center = UNUserNotificationCenter.current()
    private let soundsDirectory: () -> URL?

    init(soundsDirectory: @escaping () -> URL? = { SpeechRenderer.soundsDirectory() }) {
        self.soundsDirectory = soundsDirectory
    }

    // MARK: - PendingNotificationBackend

    func existingFingerprints() async -> [String: RequestFingerprint] {
        let pending = await center.pendingNotificationRequests()
        var out: [String: RequestFingerprint] = [:]
        for req in pending where ChimeNotificationPlanner.isAppChimeIdentifier(req.identifier) {
            out[req.identifier] = Self.fingerprint(from: req)
        }
        return out
    }

    func removePending(identifiers: [String]) async {
        guard !identifiers.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func addRequest(_ request: PlannedChimeRequest) async -> ScheduleFailureKind? {
        let content = UNMutableNotificationContent()
        content.title = request.title
        content.body = request.body
        content.sound = UNNotificationSound(named: UNNotificationSoundName(request.soundFileName))
        content.interruptionLevel = .timeSensitive
        content.userInfo = [
            "item_id": request.itemId,
            "hour": request.hour,
            "minute": request.minute,
            "second": request.second,
            "kind": request.kind.rawValue,
            "fp_hour": request.hour,
            "fp_minute": request.minute,
            "fp_second": request.second,
            "fp_weekday": request.weekday,
            "fp_tz": request.timeZoneId ?? "",
            "fp_sound": request.soundFileName,
            "fp_title": request.title,
            "fp_body": request.body
        ]
        let comps = ChimeNotificationPlanner.dateComponents(for: request)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
        let unRequest = UNNotificationRequest(identifier: request.identifier, content: content, trigger: trigger)
        do {
            try await center.add(unRequest)
            return nil
        } catch {
            return Self.classify(error: error, identifier: request.identifier)
        }
    }

    func pendingIdentifiers() async -> Set<String> {
        Set(await center.pendingNotificationRequests().map(\.identifier))
    }

    func totalPendingCount() async -> Int {
        await center.pendingNotificationRequests().count
    }

    func soundFileExists(_ fileName: String) -> Bool {
        guard let dir = soundsDirectory() else { return false }
        let url = dir.appendingPathComponent(fileName)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return false }
        return size.intValue > 44 // 必须大于 44 字节 WAV 头，空文件/损坏文件不算存在
    }

    // MARK: - 指纹与错误分类

    /// 从已提交请求的 userInfo 还原指纹；旧版本提交的请求（无指纹字段）返回 `.legacy`，强制重建。
    static func fingerprint(from request: UNNotificationRequest) -> RequestFingerprint {
        let info = request.content.userInfo
        guard let hour = (info["fp_hour"] as? NSNumber)?.intValue,
              let minute = (info["fp_minute"] as? NSNumber)?.intValue,
              let weekday = (info["fp_weekday"] as? NSNumber)?.intValue,
              let tz = info["fp_tz"] as? String,
              let sound = info["fp_sound"] as? String,
              let title = info["fp_title"] as? String,
              let body = info["fp_body"] as? String else {
            return .legacy
        }
        // 秒位为后加字段：旧版本请求没有 fp_second，按 0 还原（旧请求必然因其他字段差异被重建；
        // 与 fp_hour 等同批写入的请求秒位保真）。
        let second = (info["fp_second"] as? NSNumber)?.intValue ?? 0
        return RequestFingerprint(hour: hour, minute: minute, second: second, weekday: weekday,
                                  timeZoneId: tz, soundFileName: sound,
                                  title: title, body: body)
    }

    /// 将 `UNUserNotificationCenter.add` 抛出的错误归类。
    static func classify(error: Error, identifier: String) -> ScheduleFailureKind {
        let ns = error as NSError
        DiagLog.log("通知添加失败 \(identifier)：domain=\(ns.domain) code=\(ns.code) \(ns.localizedDescription)")
        // UNErrorDomain code 1 = UNErrorCodeNotificationsNotAllowed（未授权/被拒绝）
        if ns.domain == UNErrorDomain && ns.code == 1 {
            return .notAuthorized
        }
        return .unknown
    }
}

/// 本地通知调度器（对应 Android `ChimeScheduler`，底层从 AlarmManager 换成 UNUserNotificationCenter）。
///
/// 调度模型（P0 对账版）：
/// - 每天启用的计划优先使用**单个「每日重复」**请求（`DateComponents` 不带 weekday，标识 `-daily`，
///   1 个请求代替 7 个按星期请求，语义与按星期拆分完全一致）；仅部分星期启用时，按启用的
///   星期几生成对应的**每周重复**请求（每星期几一条）；系统实际保留情况仍需通过
///   pending notification 查询和对账确认；
/// - 标识命名空间稳定：按星期请求为主报时 `chime-main-<itemId>-w<androidDay>`、
///   提前提醒 `chime-pre-<itemId>-w<androidDay>`；每日重复请求为
///   `chime-main-<itemId>-daily` / `chime-pre-<itemId>-daily`；
/// - 每次重排采用「计算目标计划 → 与系统 pending 差集 → 删除 stale/changed → 新增 missing/changed → 校验实际 pending」；
/// - 静默时段内的报时时刻不进入目标计划（因此旧通知会在对账中作为 stale 被清除）；
/// - 固定时区模式在 `DateComponents` 中显式传入 Gregorian Calendar + TimeZone；跟随系统模式留空，
///   由系统按触发时的设备时区解析；
/// - 添加/移除失败分类记录并反馈 `ScheduleReport`，不把失败显示为成功。
enum NotificationScheduler {

    static let mainPrefix = ChimeNotificationPlanner.mainPrefix
    static let preludePrefix = ChimeNotificationPlanner.preludePrefix
    static let testIdentifier = ChimeNotificationPlanner.testIdentifier

    // ---------- 标识符（由 itemId 推导的稳定命名空间） ----------

    static func mainId(_ itemId: Int64, androidDay: Int) -> String {
        ChimeNotificationPlanner.mainId(itemId, androidDay: androidDay)
    }
    static func preludeId(_ itemId: Int64, androidDay: Int) -> String {
        ChimeNotificationPlanner.preludeId(itemId, androidDay: androidDay)
    }
    /// 一条报时计划归属的全部候选通知标识（每日 + 按星期 × 7，主 + 提前）。
    static func allIdentifiers(forItem itemId: Int64) -> [String] {
        var ids = [ChimeNotificationPlanner.dailyMainId(itemId),
                   ChimeNotificationPlanner.dailyPreludeId(itemId)]
        ids += (1...7).flatMap { [mainId(itemId, androidDay: $0), preludeId(itemId, androidDay: $0)] }
        return ids
    }

    // ---------- 权限 ----------

    /// 请求通知权限：只申请 alert + sound（不使用已弃用/无需的选项）；
    /// `.timeSensitive` 是通知内容级别，不等同于突破静音/专注模式的授权，这里不宣称。
    /// 仅在用户明确启用后台报时时调用（手册 §8.4）。
    static func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        do {
            return try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            DiagLog.log("通知授权失败：\(error)")
            return false
        }
    }

    /// 当前授权状态。
    static func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// 读取完整授权 + 声音/提醒/时间敏感设置快照（手册 §8.2：必须读取实际 notification settings）。
    static func authorizationSnapshot() async -> NotificationSettingsSnapshot {
        let s = await UNUserNotificationCenter.current().notificationSettings()
        let level: NotificationAuthLevel
        switch s.authorizationStatus {
        case .authorized: level = .authorized
        case .denied: level = .denied
        case .notDetermined: level = .notDetermined
        case .provisional: level = .provisional
        case .ephemeral: level = .ephemeral
        @unknown default: level = .unknown
        }
        return NotificationSettingsSnapshot(level: level,
                                            soundEnabled: s.soundSetting == .enabled,
                                            alertsEnabled: s.alertSetting == .enabled,
                                            timeSensitiveEnabled: s.timeSensitiveSetting == .enabled,
                                            criticalEnabled: s.criticalAlertSetting == .enabled)
    }

    // ---------- 对账调度 ----------

    /// 对账式调度入口：desired → 差集 → 清理旧请求 → 新增 → 校验，返回可诊断报告。
    static func applyPlan(desired: [PlannedChimeRequest],
                          extraFailures: [ScheduleFailure] = []) async -> ScheduleReport {
        let reconciler = NotificationReconciler(backend: UNNotificationBackend())
        let report = await reconciler.reconcile(desired: desired, extraFailures: extraFailures)
        DiagLog.log("通知对账：目标 \(report.desiredCount)，新增 \(report.addedCount)，移除 \(report.removedCount)，保持 \(report.unchangedCount)，待处理 \(report.pendingAfter)，失败 \(report.failures.count)")
        for failure in report.failures.prefix(8) {
            DiagLog.log("预约失败[\(failure.kind.rawValue)] \(failure.identifier)：\(failure.detail)")
        }
        return report
    }

    // ---------- 取消 ----------

    /// 取消一条报时项的全部通知（主 + 提前，标识由 itemId 推导）。
    static func cancel(itemId: Int64) {
        let ids = allIdentifiers(forItem: itemId)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
        DiagLog.log("已取消条目 \(itemId) 的 \(ids.count) 个候选预约标识")
    }

    /// 撤销全部归属本 App 的待处理通知（主 + 提前 + 测试），不触碰其他通知。
    @discardableResult
    static func cancelAllAppOwned() async -> Int {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let ids = pending.map(\.identifier).filter {
            ChimeNotificationPlanner.isAppChimeIdentifier($0) || $0 == testIdentifier
        }
        center.removePendingNotificationRequests(withIdentifiers: ids)
        DiagLog.log("已撤销本 App 的全部待处理通知 \(ids.count) 个")
        return ids.count
    }

    // ---------- 测试报时 ----------

    /// 调度一次测试报时通知：触发时刻为「至少 2 分钟后的最近整分」。
    /// - Returns: 触发时间戳（epoch 毫秒；-1 = 失败：声音缺失 / 添加失败 / 未被系统保留）。
    static func scheduleTest(soundFileName: String, triggerAtMillis: Int64, announceText: String) async -> Int64 {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [testIdentifier])

        // 声音文件必须真实存在，否则明确失败。
        guard let dir = SpeechRenderer.soundsDirectory() else {
            DiagLog.log("测试报时失败：无法访问提示音目录")
            return -1
        }
        let soundURL = dir.appendingPathComponent(soundFileName)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: soundURL.path),
              let size = attrs[.size] as? NSNumber, size.intValue > 44 else {
            DiagLog.log("测试报时失败：声音文件 \(soundFileName) 缺失或为空")
            return -1
        }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let interval = TimeInterval(max(2.0, Double(triggerAtMillis - nowMs) / 1000.0))
        let content = UNMutableNotificationContent()
        content.title = "测试报时"
        content.body = announceText
        content.sound = UNNotificationSound(named: UNNotificationSoundName(soundFileName))
        content.interruptionLevel = .timeSensitive
        content.userInfo = ["sound": soundFileName, "kind": "test", "hour": announceText]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        do {
            try await center.add(UNNotificationRequest(identifier: testIdentifier, content: content, trigger: trigger))
            // 复核：add 未报错不代表系统保留了请求。
            let pendingIds = await center.pendingNotificationRequests().map(\.identifier)
            guard pendingIds.contains(testIdentifier) else {
                DiagLog.log("测试报时失败：通知未被系统保留（可能容量不足）")
                return -1
            }
            DiagLog.log("已安排测试报时 -> \(triggerAtMillis)（\(String(format: "%.0f", interval))s 后）")
            return triggerAtMillis
        } catch {
            let ns = error as NSError
            DiagLog.log("测试报时通知添加失败：domain=\(ns.domain) code=\(ns.code) \(error.localizedDescription)")
            return -1
        }
    }

    static func cancelTest() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [testIdentifier])
    }

    // ---------- 查询 ----------

    /// 待处理通知数（系统全部 pending 数量）。
    static func pendingCount() async -> Int {
        await UNUserNotificationCenter.current().pendingNotificationRequests().count
    }

    /// 当前已送达但未清除的报时通知（漏报自查展示用）。
    static func deliveredChimes() async -> [UNNotification] {
        let list = await UNUserNotificationCenter.current().deliveredNotifications()
        return list.filter { $0.request.identifier.hasPrefix(mainPrefix) || $0.request.identifier == testIdentifier }
    }

    /// 系统已送达通知的证据快照（漏报审计用，手册 §5.2.2）。
    static func deliveredEvidence() async -> [DeliveredChimeEvidence] {
        let list = await UNUserNotificationCenter.current().deliveredNotifications()
        return list.compactMap { n in
            let id = n.request.identifier
            let info = n.request.content.userInfo
            var itemId = (info["item_id"] as? NSNumber)?.int64Value
            if itemId == nil { itemId = ChimeNotificationPlanner.itemId(from: id) }
            guard itemId != nil || ChimeNotificationPlanner.isAppChimeIdentifier(id) || id == testIdentifier else {
                return nil
            }
            return DeliveredChimeEvidence(identifier: id,
                                          itemId: itemId,
                                          kind: info["kind"] as? String,
                                          deliveredAtMillis: Int64(n.date.timeIntervalSince1970 * 1000))
        }
    }

    /// 读取 pending / delivered 通知的音频引用快照（手册复审 §3：音频保留集合与漏报审计证据解耦）。
    /// - pending 引用的文件名：未来仍会播放，**永久保留**；
    /// - delivered 引用的文件名 + 送达时刻：仅短期保留窗口内保留音频，过期可回收（通知元数据不清除，审计证据不受影响）；
    /// - 无法从 userInfo / 稳定标识推导出音频引用的请求计入 unresolved（清理时保守跳过删除）。
    /// 只依据通知内容里的音频引用（userInfo `fp_sound`/`sound`，旧版无字段时按标识推导旧文件名），
    /// 不靠文件名前缀猜测用途；无法确认引用关系时不删除。
    static func soundReferenceSnapshot() async -> NotificationSoundSnapshot {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let delivered = await center.deliveredNotifications()

        var pendingNames: [String] = []
        var unresolvedPending = 0
        for req in pending {
            let names = soundNames(from: req)
            if names.isEmpty { unresolvedPending += 1 } else { pendingNames += names }
        }

        var deliveredRefs: [DeliveredSoundRef] = []
        var unresolvedDeliveredAt: [Int64] = []
        for note in delivered {
            let names = soundNames(from: note.request)
            let millis = Int64(note.date.timeIntervalSince1970 * 1000)
            if names.isEmpty {
                unresolvedDeliveredAt.append(millis)
            } else {
                for name in names {
                    deliveredRefs.append(DeliveredSoundRef(fileName: name, deliveredAtMillis: millis))
                }
            }
        }

        return NotificationSoundSnapshot(pendingNames: pendingNames,
                                         deliveredRefs: deliveredRefs,
                                         unresolvedPendingCount: unresolvedPending,
                                         unresolvedDeliveredAtMillis: unresolvedDeliveredAt)
    }

    /// 从一条系统请求解析它引用的音频文件名（可能为空 = 无法确认引用）。
    static func soundNames(from req: UNNotificationRequest) -> [String] {
        let info = req.content.userInfo
        var names: [String] = []
        if let s = info["fp_sound"] as? String, !s.isEmpty { names.append(s) }
        if let s = info["sound"] as? String, !s.isEmpty, !names.contains(s) { names.append(s) }
        if names.isEmpty {
            // 旧版本请求兼容：主/提前提醒按 itemId 推导旧的 `chime-<id>.wav`，测试通知为旧 `test-chime.wav`。
            if let itemId = ChimeNotificationPlanner.itemId(from: req.identifier) {
                names.append("chime-\(itemId).wav")
            } else if req.identifier == testIdentifier {
                names.append(SoundNaming.legacyTestFileName)
            }
        }
        return names
    }

    static func clearDelivered() async {
        let center = UNUserNotificationCenter.current()
        let list = await center.deliveredNotifications()
        let ids = list
            .filter {
                $0.request.identifier.hasPrefix(mainPrefix)
                    || $0.request.identifier.hasPrefix(preludePrefix)
                    || $0.request.identifier == testIdentifier
            }
            .map(\.request.identifier)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }
}
