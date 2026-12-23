import Foundation

/// 漏报审计状态（手册 §5.2.4：区分「确定错过」「可能未执行」「无法确认」，证据不足不得虚报确定漏报）。
enum MissedAuditStatus: String, Codable, Equatable {
    /// 尚未超过容差，无需审计。
    case onTime
    /// 系统已送达（正常，不生成漏报记录）。
    case delivered
    /// 确定错过：有明确证据表明当时未成功安排系统通知，且无送达记录。
    case confirmedMissed
    /// 可能漏报：系统已送达通知中查不到本次记录，但通知可能已被用户清除或系统清理。
    case possiblyMissed
    /// 无法确认：查询不可用，或仅有后续送达等间接证据。
    case unknown
    /// 预期不响（静默时段等），不审计。
    case skipped

    var displayName: String {
        switch self {
        case .onTime: return "未到期"
        case .delivered: return "已送达"
        case .confirmedMissed: return "确定漏报"
        case .possiblyMissed: return "可能漏报"
        case .unknown: return "无法确认"
        case .skipped: return "预期不响"
        }
    }
}

/// 系统已送达通知的证据快照（由 Coordinator 从 `deliveredNotifications()` 转换，保持 Core 层可测）。
struct DeliveredChimeEvidence: Equatable {
    var identifier: String
    var itemId: Int64?
    /// 请求类型（main / prelude / test），未知为 nil。
    var kind: String?
    var deliveredAtMillis: Int64
}

/// 调度证据的实例键（最新复审手册 §2）：精确到「哪一条计划 + 哪一种通知 + 哪一次具体触发」。
/// 不再是 item 级汇总：main/prelude 分开记录，同一 item 不同星期/日期各自对应自己的触发时刻。
struct ScheduleEvidenceKey: Codable, Hashable {
    var itemId: Int64
    /// 请求类型：main（主报时）/ prelude（提前叮咚）。
    var kind: ChimeRequestKind
    /// 该次计划触发的绝对时刻（epoch 毫秒；按请求时区解析出的具体一次触发）。
    var scheduledAtMillis: Int64
    /// 请求使用的固定时区标识；nil = 跟随系统时区。
    var timeZoneIdentifier: String?
}

/// 一次预约实例留下的证据（用于下次漏报审计判断该次主报时是否「确定错过」）。
struct ScheduleEvidence: Codable, Equatable {
    var key: ScheduleEvidenceKey
    var succeeded: Bool
    var failureKind: String?
    var recordedAtMillis: Int64

    /// 便捷构造主报时实例证据。
    static func mainInstance(itemId: Int64, scheduledAtMillis: Int64,
                             timeZoneIdentifier: String? = nil,
                             succeeded: Bool, failureKind: String?,
                             recordedAtMillis: Int64) -> ScheduleEvidence {
        ScheduleEvidence(key: ScheduleEvidenceKey(itemId: itemId, kind: .main,
                                                  scheduledAtMillis: scheduledAtMillis,
                                                  timeZoneIdentifier: timeZoneIdentifier),
                         succeeded: succeeded, failureKind: failureKind,
                         recordedAtMillis: recordedAtMillis)
    }
}

/// 旧版（v1）item 级调度证据：只记录整条计划的 ok/失败原因，无法区分 main/prelude 与具体触发实例。
/// 仅用于迁移期保守参考：**不得据此判定确定漏报**（手册 §3 规则 6）。
struct LegacyScheduleEvidence: Codable, Equatable {
    var ok: Bool
    var failureKind: String?
    var recordedAtMillis: Int64
}

/// 调度证据持久化（实例级 v2 + 旧版 v1 只读兼容；独立于 UserDefaults 的纯逻辑封装，测试可注入 suite）。
enum ScheduleEvidenceStore {
    /// v2：按预约实例存储（`[ScheduleEvidence]`）。
    private static let keyV2 = "schedule_evidence_v2"
    /// v1（旧版）：按 itemId 存储的 item 级记录，仅迁移读取。
    private static let legacyKeyV1 = "schedule_evidence_v1"

    /// 读取 v2 实例级证据（不存在/损坏 → 空）。
    static func load(_ d: UserDefaults = ChimeSettings.defaults) -> [ScheduleEvidence] {
        guard let data = d.data(forKey: keyV2),
              let entries = try? JSONDecoder().decode([ScheduleEvidence].self, from: data) else {
            return []
        }
        return entries
    }

    /// 读取旧版 v1 item 级证据（迁移期保守参考；v2 写入后即被清除）。
    static func loadLegacy(_ d: UserDefaults = ChimeSettings.defaults) -> [Int64: LegacyScheduleEvidence] {
        guard let data = d.data(forKey: legacyKeyV1),
              let raw = try? JSONDecoder().decode([String: LegacyScheduleEvidence].self, from: data) else {
            return [:]
        }
        var out: [Int64: LegacyScheduleEvidence] = [:]
        for (k, v) in raw {
            if let id = Int64(k) { out[id] = v }
        }
        return out
    }

    private static func saveV2(_ entries: [ScheduleEvidence], _ d: UserDefaults) {
        if entries.isEmpty {
            d.removeObject(forKey: keyV2)
        } else if let data = try? JSONEncoder().encode(entries) {
            d.set(data, forKey: keyV2)
        }
    }

    private static func saveLegacy(_ map: [Int64: LegacyScheduleEvidence], _ d: UserDefaults) {
        if map.isEmpty {
            d.removeObject(forKey: legacyKeyV1)
            return
        }
        var raw: [String: LegacyScheduleEvidence] = [:]
        for (k, v) in map { raw[String(k)] = v }
        if let data = try? JSONEncoder().encode(raw) { d.set(data, forKey: legacyKeyV1) }
    }

    /// 用本次调度生成的实例级证据整体替换：写入 v2 并清除旧版 v1（迁移完成）。
    static func replaceAll(with entries: [ScheduleEvidence], _ d: UserDefaults = ChimeSettings.defaults) {
        saveV2(entries, d)
        d.removeObject(forKey: legacyKeyV1)
    }

    /// 删除某条计划的全部证据（v2 实例证据 + v1 旧记录）。
    static func remove(itemId: Int64, _ d: UserDefaults = ChimeSettings.defaults) {
        let entries = load(d)
        let filtered = entries.filter { $0.key.itemId != itemId }
        let legacy = loadLegacy(d)
        let filteredLegacy = legacy.filter { $0.key != itemId }
        guard filtered.count != entries.count || filteredLegacy.count != legacy.count else { return }
        if filtered.count != entries.count { saveV2(filtered, d) }
        if filteredLegacy.count != legacy.count { saveLegacy(filteredLegacy, d) }
    }

    /// 清理已删除计划的证据（v2 与 v1 同步裁剪）。
    static func pruneKeeping(validItemIds: Set<Int64>, _ d: UserDefaults = ChimeSettings.defaults) {
        let entries = load(d)
        let filtered = entries.filter { validItemIds.contains($0.key.itemId) }
        let legacy = loadLegacy(d)
        let filteredLegacy = legacy.filter { validItemIds.contains($0.key) }
        guard filtered.count != entries.count || filteredLegacy.count != legacy.count else { return }
        if filtered.count != entries.count { saveV2(filtered, d) }
        if filteredLegacy.count != legacy.count { saveLegacy(filteredLegacy, d) }
    }

    static func clear(_ d: UserDefaults = ChimeSettings.defaults) {
        d.removeObject(forKey: keyV2)
        d.removeObject(forKey: legacyKeyV1)
    }
}

/// 漏报审计输入（单条计划）。
struct MissedAuditEntry: Equatable {
    var itemId: Int64
    var summary: String
    /// 上次调度记录的预期触发时刻（epoch 毫秒；0 = 无记录）。
    var expectedFireMillis: Int64
    /// 与「本次主报时触发实例」匹配的实例级证据（itemId + main + scheduledAtMillis）；
    /// nil = 无对应实例记录。审计时仍会再次校验实例匹配，prelude/其他日期证据不会被采用。
    var scheduleEvidence: ScheduleEvidence?
    /// 预期触发时刻是否落在静默时段（静默内不响属预期）。
    var inQuietPeriod: Bool
    /// 旧版 item 级证据（无法定位 kind/实例）：只作保守参考，不得用于判定确定漏报（手册 §3 规则 6）。
    var legacyScheduleEvidence: LegacyScheduleEvidence? = nil
}

/// 漏报审计输出（含证据说明，供记录与 UI 展示）。
struct MissedAuditOutcome: Equatable {
    var itemId: Int64
    var scheduledAtMillis: Int64
    var summary: String
    var status: MissedAuditStatus
    var evidence: String

    /// 只有确定漏报 / 可能漏报才生成记录；其余状态不虚报。
    var shouldRecord: Bool {
        status == .confirmedMissed || status == .possiblyMissed
    }
}

/// 漏报审计器（手册 §5）：
/// - 不得只凭 `savedNextFire < now` 断言漏报；
/// - 必须结合系统 `deliveredNotifications()` 的送达证据；
/// - **只有主报时（main）通知可作为主报时送达证据**：提前提醒（prelude）送达只能证明提前叮咚已送达，
///   不能冒充 main 已送达（手册复审 §1）；无 `kind` 字段的历史通知按 identifier 前缀识别，
///   无法可靠区分时不当作 main 成功证据（保守走「可能漏报」）；
/// - **调度失败证据必须精确到预约实例**（最新复审手册 §3）：只有与本条 `expectedFireMillis` 匹配的
///   `main` 实例证据才能判「确定漏报」；prelude 失败、其他星期/日期失败、旧版 item 级失败记录
///   均不构成确定漏报证据（保守走「可能漏报」）；
/// - 查不到送达记录不能绝对等同于未播放（可能被用户清除/系统清理）；
/// - 证据不足时标记为「可能漏报」/「无法确认」，不虚报「确定漏报」。
enum MissedAuditor {

    /// 约定漏报容差（与 ChimeTimeMath 一致，覆盖送达延迟）。
    static let toleranceMillis: Int64 = 120_000
    /// 系统送达时刻相对预期触发时刻的提前容忍（覆盖通知送达可能略早于整点）。
    static let deliveredMatchEarlyMillis: Int64 = 120_000
    /// 系统送达时刻相对预期触发时刻的延后容忍（5 分钟）。
    static let deliveredMatchLateMillis: Int64 = 300_000
    /// 调度证据实例匹配容差（毫秒）：同一触发实例由同一日历算法得出，仅容忍取整误差；
    /// 远小于任何两次触发的间隔（≥ 1 分钟），不会把相邻实例混为一次。
    static let evidenceInstanceToleranceMillis: Int64 = 1_000

    static func audit(entry: MissedAuditEntry,
                      nowMillis: Int64,
                      delivered: [DeliveredChimeEvidence],
                      deliveredAvailable: Bool = true,
                      toleranceMillis: Int64 = MissedAuditor.toleranceMillis) -> MissedAuditOutcome {
        func outcome(_ status: MissedAuditStatus, _ evidence: String) -> MissedAuditOutcome {
            MissedAuditOutcome(itemId: entry.itemId,
                               scheduledAtMillis: entry.expectedFireMillis,
                               summary: entry.summary,
                               status: status,
                               evidence: evidence)
        }

        guard entry.expectedFireMillis > 0 else {
            return outcome(.unknown, "无预期触发时间记录（next_fire 缺失）")
        }
        // 1. 未超过容差：暂不审计。
        if entry.expectedFireMillis >= nowMillis - toleranceMillis {
            return outcome(.onTime, "尚未超过漏报容差（\(toleranceMillis)ms）")
        }
        // 2. 静默时段内本就不响，不算漏报。
        if entry.inQuietPeriod {
            return outcome(.skipped, "预期触发时刻处于静默时段，不响属预期")
        }
        // 3. 无法读取系统送达记录：只能标记无法确认。
        guard deliveredAvailable else {
            return outcome(.unknown, "无法读取系统已送达通知记录")
        }

        // 仅主报时（main）通知可作为主报时送达证据：prelude 只证明提前提醒已送达，
        // 不得覆盖 main 漏报；无法识别类型的旧通知同样不计入（保守）。
        let candidates = delivered.filter { isMainDeliveryEvidence($0, itemId: entry.itemId) }
        let windowStart = entry.expectedFireMillis - deliveredMatchEarlyMillis
        let windowEnd = entry.expectedFireMillis + deliveredMatchLateMillis
        if let hit = candidates
            .filter({ $0.deliveredAtMillis >= windowStart && $0.deliveredAtMillis <= windowEnd })
            .min(by: { $0.deliveredAtMillis < $1.deliveredAtMillis }) {
            return outcome(.delivered, "系统已送达主报时通知 \(hit.identifier) @\(hit.deliveredAtMillis)")
        }

        // 4. 只有「本次主报时实例」的明确失败证据才可判定确定漏报（手册 §3 规则 1/3/4/5）：
        //    prelude 失败、其他星期/日期的失败、item 级证据即使被传入也不会被采用。
        if let ev = entry.scheduleEvidence,
           isMainEvidenceForOccurrence(ev, itemId: entry.itemId, expectedFireMillis: entry.expectedFireMillis),
           !ev.succeeded {
            return outcome(.confirmedMissed,
                           "上次调度未成功安排主报时通知（\(ev.failureKind ?? "unknown")），且无主报时送达记录")
        }

        // 5. 之后有该计划的主报时送达记录：说明通道可用，本次是否送达无法确认。
        if let later = candidates
            .filter({ $0.deliveredAtMillis > windowEnd })
            .min(by: { $0.deliveredAtMillis < $1.deliveredAtMillis }) {
            return outcome(.unknown,
                           "本次预期时刻附近无主报时送达记录，但之后有主报时送达记录 \(later.identifier) @\(later.deliveredAtMillis)，无法确认是否漏报")
        }

        // 6. 旧版 item 级失败记录：无法判断 kind 与具体触发实例 → 保守记为可能漏报（不判确定漏报）。
        if let legacy = entry.legacyScheduleEvidence, !legacy.ok {
            return outcome(.possiblyMissed,
                           "旧版调度失败记录（\(legacy.failureKind ?? "unknown")）无法定位到本次主报时触发实例，按保守策略记为可能漏报")
        }

        // 7. 无任何主报时送达记录：可能已投递但被用户清除或系统清理，不虚报确定漏报。
        return outcome(.possiblyMissed, "系统已送达通知中未找到本次主报时触发记录（可能已被清除或未执行）")
    }

    /// 判断一条已送达通知是否属于该报时计划（优先 itemId，其次从标识解析）。
    static func evidenceForItem(_ evidence: DeliveredChimeEvidence, itemId: Int64) -> Bool {
        if let id = evidence.itemId { return id == itemId }
        return ChimeNotificationPlanner.itemId(from: evidence.identifier) == itemId
    }

    /// 解析一条已送达证据的请求类型（手册 §1.2）：
    /// - `kind` 字段存在（main/prelude/test 等）时以字段为准；
    /// - 历史通知无 `kind` 字段时按稳定 identifier 前缀识别（`chime-main-` / `chime-pre-`）；
    /// - 其余无法识别 → nil（调用方不得当作 main 证据）。
    static func deliveryKind(of evidence: DeliveredChimeEvidence) -> ChimeRequestKind? {
        if let kind = evidence.kind {
            return ChimeRequestKind(rawValue: kind)
        }
        return ChimeNotificationPlanner.requestKind(fromIdentifier: evidence.identifier)
    }

    /// 是否可作为该计划的「主报时已送达」证据：归属匹配 + 类型必须为 main。
    static func isMainDeliveryEvidence(_ evidence: DeliveredChimeEvidence, itemId: Int64) -> Bool {
        guard evidenceForItem(evidence, itemId: itemId) else { return false }
        return deliveryKind(of: evidence) == .main
    }

    /// 从实例级证据集合中取出与该次主报时触发实例匹配的证据（itemId + main + 触发时刻）。
    static func mainEvidence(forItem itemId: Int64, scheduledAtMillis: Int64,
                             in entries: [ScheduleEvidence],
                             toleranceMillis: Int64 = MissedAuditor.evidenceInstanceToleranceMillis) -> ScheduleEvidence? {
        entries
            .filter {
                $0.key.itemId == itemId && $0.key.kind == .main
                    && abs($0.key.scheduledAtMillis - scheduledAtMillis) <= toleranceMillis
            }
            .min { abs($0.key.scheduledAtMillis - scheduledAtMillis) < abs($1.key.scheduledAtMillis - scheduledAtMillis) }
    }

    /// 该证据是否正是本次主报时实例（itemId + main + 触发时刻）的证据：
    /// prelude 或其他日期/其他实例的证据一律不得用于判定本次主报时失败（手册 §3 规则 1–5）。
    static func isMainEvidenceForOccurrence(_ evidence: ScheduleEvidence, itemId: Int64,
                                            expectedFireMillis: Int64,
                                            toleranceMillis: Int64 = MissedAuditor.evidenceInstanceToleranceMillis) -> Bool {
        evidence.key.itemId == itemId && evidence.key.kind == .main
            && abs(evidence.key.scheduledAtMillis - expectedFireMillis) <= toleranceMillis
    }
}
