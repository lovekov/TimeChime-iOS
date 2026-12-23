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

/// 一次调度留下的证据（用于下次漏报审计判断是否为「确定错过」）。
struct ScheduleEvidence: Codable, Equatable {
    var ok: Bool
    var failureKind: String?
    var recordedAtMillis: Int64
}

/// 每条计划的调度证据持久化（独立于 UserDefaults 的纯逻辑封装，测试可注入 suite）。
enum ScheduleEvidenceStore {
    private static let key = "schedule_evidence_v1"

    static func load(_ d: UserDefaults = ChimeSettings.defaults) -> [Int64: ScheduleEvidence] {
        guard let data = d.data(forKey: key),
              let raw = try? JSONDecoder().decode([String: ScheduleEvidence].self, from: data) else {
            return [:]
        }
        var out: [Int64: ScheduleEvidence] = [:]
        for (k, v) in raw {
            if let id = Int64(k) { out[id] = v }
        }
        return out
    }

    private static func save(_ map: [Int64: ScheduleEvidence], _ d: UserDefaults) {
        var raw: [String: ScheduleEvidence] = [:]
        for (k, v) in map { raw[String(k)] = v }
        if let data = try? JSONEncoder().encode(raw) {
            d.set(data, forKey: key)
        }
    }

    static func set(itemId: Int64, evidence: ScheduleEvidence, _ d: UserDefaults = ChimeSettings.defaults) {
        var map = load(d)
        map[itemId] = evidence
        save(map, d)
    }

    static func remove(itemId: Int64, _ d: UserDefaults = ChimeSettings.defaults) {
        var map = load(d)
        guard map.removeValue(forKey: itemId) != nil else { return }
        save(map, d)
    }

    static func pruneKeeping(validItemIds: Set<Int64>, _ d: UserDefaults = ChimeSettings.defaults) {
        let map = load(d)
        let filtered = map.filter { validItemIds.contains($0.key) }
        if filtered.count != map.count { save(filtered, d) }
    }

    static func clear(_ d: UserDefaults = ChimeSettings.defaults) {
        d.removeObject(forKey: key)
    }
}

/// 漏报审计输入（单条计划）。
struct MissedAuditEntry: Equatable {
    var itemId: Int64
    var summary: String
    /// 上次调度记录的预期触发时刻（epoch 毫秒；0 = 无记录）。
    var expectedFireMillis: Int64
    /// 上次调度留下的证据；nil = 未知（旧版本升级/无记录）。
    var scheduleEvidence: ScheduleEvidence?
    /// 预期触发时刻是否落在静默时段（静默内不响属预期）。
    var inQuietPeriod: Bool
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
/// - 查不到送达记录不能绝对等同于未播放（可能被用户清除/系统清理）；
/// - 证据不足时标记为「可能漏报」/「无法确认」，不虚报「确定漏报」。
enum MissedAuditor {

    /// 约定漏报容差（与 ChimeTimeMath 一致，覆盖送达延迟）。
    static let toleranceMillis: Int64 = 120_000
    /// 系统送达时刻相对预期触发时刻的提前容忍（覆盖通知送达可能略早于整点）。
    static let deliveredMatchEarlyMillis: Int64 = 120_000
    /// 系统送达时刻相对预期触发时刻的延后容忍（5 分钟）。
    static let deliveredMatchLateMillis: Int64 = 300_000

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

        // 4. 有明确「当时未成功安排系统通知」的证据 → 确定错过。
        if let ev = entry.scheduleEvidence, !ev.ok {
            return outcome(.confirmedMissed,
                           "上次调度未成功安排系统通知（\(ev.failureKind ?? "unknown")），且无主报时送达记录")
        }

        // 5. 之后有该计划的主报时送达记录：说明通道可用，本次是否送达无法确认。
        if let later = candidates
            .filter({ $0.deliveredAtMillis > windowEnd })
            .min(by: { $0.deliveredAtMillis < $1.deliveredAtMillis }) {
            return outcome(.unknown,
                           "本次预期时刻附近无主报时送达记录，但之后有主报时送达记录 \(later.identifier) @\(later.deliveredAtMillis)，无法确认是否漏报")
        }

        // 6. 无任何主报时送达记录：可能已投递但被用户清除或系统清理，不虚报确定漏报。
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
}
