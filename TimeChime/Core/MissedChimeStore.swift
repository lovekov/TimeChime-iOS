import Foundation

/// 漏报记录状态（「确定漏报」仅在存在明确未安排证据时出现；其余为「可能漏报」）。
enum MissedRecordStatus: String, Codable, Equatable {
    case confirmed
    case possibly

    var displayName: String {
        switch self {
        case .confirmed: return "确定漏报"
        case .possibly: return "可能漏报"
        }
    }

    /// 证据强度（用于同一条记录合并升级：possibly(1) < confirmed(2)）。
    var strength: Int {
        switch self {
        case .possibly: return 1
        case .confirmed: return 2
        }
    }
}

/// 一条漏报记录（手册 §5.2.6：记录审计时间、计划 ID、预期触发时间、证据来源，避免重复提示）。
struct MissedRecord: Codable, Identifiable, Equatable {
    var itemId: Int64
    var scheduledAtMillis: Int64
    var summary: String
    /// 首次记录该漏报的审计时间。
    var capturedAtMillis: Int64
    var status: MissedRecordStatus
    /// 证据来源与说明（如「系统已送达通知中未找到…」）。
    var evidence: String

    /// 去重键：同一计划同一预期触发时刻只保留一条记录。
    var id: String { "\(itemId)-\(scheduledAtMillis)" }

    init(itemId: Int64, scheduledAtMillis: Int64, summary: String,
         capturedAtMillis: Int64, status: MissedRecordStatus, evidence: String) {
        self.itemId = itemId
        self.scheduledAtMillis = scheduledAtMillis
        self.summary = summary
        self.capturedAtMillis = capturedAtMillis
        self.status = status
        self.evidence = evidence
    }

    /// 兼容旧版本持久化记录（无 status/evidence/itemId 字段）：旧记录仅凭本地 nextFire 判断，
    /// 证据不足，一律视为「可能漏报」，不冒充确定漏报。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemId = try c.decodeIfPresent(Int64.self, forKey: .itemId) ?? -1
        scheduledAtMillis = try c.decodeIfPresent(Int64.self, forKey: .scheduledAtMillis) ?? 0
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        capturedAtMillis = try c.decodeIfPresent(Int64.self, forKey: .capturedAtMillis) ?? 0
        status = try c.decodeIfPresent(MissedRecordStatus.self, forKey: .status) ?? .possibly
        evidence = try c.decodeIfPresent(String.self, forKey: .evidence)
            ?? "legacy:旧版本仅凭本地 nextFire 判断（证据不足）"
    }

    enum CodingKeys: String, CodingKey {
        case itemId, scheduledAtMillis, summary, capturedAtMillis, status, evidence
    }
}

/// 漏报记录持久化（对应 Android `MissedChimeStore.kt` 的 iOS 增强版）：
/// 最多保留 20 条；同计划同预期时刻去重合并（只有「确定漏报」能升级「可能漏报」）；
/// 支持按计划删除、清理已删除计划对应的无效记录。
enum MissedChimeStore {
    private static let key = "missed_chime_records_v1"
    private static let maxRecords = 20

    static func records(_ d: UserDefaults = ChimeSettings.defaults) -> [MissedRecord] {
        guard let data = d.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([MissedRecord].self, from: data)) ?? []
    }

    private static func save(_ all: [MissedRecord], _ d: UserDefaults) {
        var trimmed = all.sorted { $0.scheduledAtMillis < $1.scheduledAtMillis }
        if trimmed.count > maxRecords {
            trimmed.removeFirst(trimmed.count - maxRecords)
        }
        if let data = try? JSONEncoder().encode(trimmed) {
            d.set(data, forKey: key)
        }
    }

    /// 新增或合并记录：同一去重键不重复生成；仅在证据更强时升级（possibly → confirmed）。
    static func add(_ record: MissedRecord, _ d: UserDefaults = ChimeSettings.defaults) {
        var all = records(d)
        if let idx = all.firstIndex(where: { $0.id == record.id }) {
            let existing = all[idx]
            if record.status.strength > existing.status.strength {
                all[idx] = MissedRecord(itemId: existing.itemId,
                                        scheduledAtMillis: existing.scheduledAtMillis,
                                        summary: existing.summary,
                                        capturedAtMillis: existing.capturedAtMillis,
                                        status: record.status,
                                        evidence: record.evidence)
                save(all, d)
            }
            return
        }
        all.append(record)
        save(all, d)
    }

    /// 将一批审计结果落入存储：
    /// - confirmed/possibly → 记录（稍后记录覆盖更弱记录，不重复）；
    /// - delivered/skipped → 清除同一 (itemId, scheduledAt) 的旧记录（不再属于漏报）；
    /// - onTime/unknown → 不新增、不重复。
    static func apply(_ outcomes: [MissedAuditOutcome], nowMillis: Int64,
                      _ d: UserDefaults = ChimeSettings.defaults) {
        var all = records(d)
        for o in outcomes {
            let key = "\(o.itemId)-\(o.scheduledAtMillis)"
            switch o.status {
            case .confirmedMissed, .possiblyMissed:
                let status: MissedRecordStatus = o.status == .confirmedMissed ? .confirmed : .possibly
                if let idx = all.firstIndex(where: { $0.id == key }) {
                    let existing = all[idx]
                    if status.strength > existing.status.strength {
                        all[idx] = MissedRecord(itemId: o.itemId,
                                                scheduledAtMillis: o.scheduledAtMillis,
                                                summary: o.summary,
                                                capturedAtMillis: existing.capturedAtMillis,
                                                status: status,
                                                evidence: o.evidence)
                    }
                } else {
                    all.append(MissedRecord(itemId: o.itemId,
                                            scheduledAtMillis: o.scheduledAtMillis,
                                            summary: o.summary,
                                            capturedAtMillis: nowMillis,
                                            status: status,
                                            evidence: o.evidence))
                }
            case .delivered, .skipped:
                all.removeAll { $0.id == key }
            case .onTime, .unknown:
                break
            }
        }
        save(all, d)
    }

    /// 删除某计划对应的全部漏报记录（用户删除计划时调用）。
    static func removeRecords(forItem itemId: Int64, _ d: UserDefaults = ChimeSettings.defaults) {
        let all = records(d)
        let filtered = all.filter { $0.itemId != itemId }
        if filtered.count != all.count { save(filtered, d) }
    }

    /// 清理已不存在计划对应的无效记录（旧版本记录 itemId = -1 也会被清理）。
    static func pruneKeeping(validItemIds: Set<Int64>, _ d: UserDefaults = ChimeSettings.defaults) {
        let all = records(d)
        let filtered = all.filter { validItemIds.contains($0.itemId) }
        if filtered.count != all.count { save(filtered, d) }
    }

    static func clear(_ d: UserDefaults = ChimeSettings.defaults) {
        d.removeObject(forKey: key)
    }
}
