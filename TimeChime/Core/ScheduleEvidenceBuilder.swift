import Foundation

/// 按「预约实例」构建调度证据（最新复审手册 §2/§3/§4）。
///
/// 证据粒度：`ScheduleEvidenceKey(itemId, kind, scheduledAtMillis, timeZoneIdentifier)`，
/// 即「哪一条计划 + 哪一种通知（main / prelude）+ 哪一次具体触发（绝对时刻）」。
/// - 不再使用 item 级 ok/failureKind 汇总：prelude 失败不会污染 main；
/// - 同一条计划不同星期/日期的预约实例各自对应自己的触发时刻，互不影响；
/// - 条目级渲染失败（没有生成任何目标请求）记为该条目下次主报时实例的明确失败。
enum ScheduleEvidenceBuilder {

    /// 为一次全量重排生成实例级证据。
    /// - Parameters:
    ///   - desired: 本次目标请求（含 main 与 prelude；由 `ChimeNotificationPlanner` 生成）。
    ///   - failures: 本次对账失败列表（`ScheduleFailure`；identifier 非空为请求级失败，identifier 为空且带 itemId 为条目级渲染失败）。
    ///   - itemNextFireMillis: 各条目刚刚写入的「下次触发时刻」（用于条目级渲染失败定位主报时实例）。
    ///   - fixedZoneId: 固定时区标识（跟随系统时为 nil），写入条目级渲染失败证据的实例键。
    ///   - deviceZone: 跟随系统时区时用于解析触发时刻的设备时区。
    ///   - nowMillis: 「从何时起算下一次触发」的基准——必须与写入 `nextFire` 的 now 相同，
    ///     保证实例时刻与审计预期时刻一致。
    ///   - recordedAtMillis: 证据记录时刻（写入 evidence.recordedAtMillis）。
    static func build(desired: [PlannedChimeRequest],
                      failures: [ScheduleFailure],
                      itemNextFireMillis: [Int64: Int64],
                      fixedZoneId: String?,
                      deviceZone: TimeZone,
                      nowMillis: Int64,
                      recordedAtMillis: Int64) -> [ScheduleEvidence] {
        // 同一 identifier 可能同时出现多条失败（极少见）：取第一条作为失败原因。
        var failureByIdentifier: [String: ScheduleFailureKind] = [:]
        for f in failures where !f.identifier.isEmpty {
            if failureByIdentifier[f.identifier] == nil { failureByIdentifier[f.identifier] = f.kind }
        }

        var out: [ScheduleEvidence] = []
        var itemsWithDesiredMain = Set<Int64>()
        for req in desired {
            let occurrence = occurrenceMillis(for: req, afterMillis: nowMillis, deviceZone: deviceZone)
            if req.kind == .main { itemsWithDesiredMain.insert(req.itemId) }
            let failed = failureByIdentifier[req.identifier]
            out.append(ScheduleEvidence(key: ScheduleEvidenceKey(itemId: req.itemId,
                                                                 kind: req.kind,
                                                                 scheduledAtMillis: occurrence,
                                                                 timeZoneIdentifier: req.timeZoneId),
                                        succeeded: failed == nil,
                                        failureKind: failed?.rawValue,
                                        recordedAtMillis: recordedAtMillis))
        }

        // 条目级渲染失败（identifier 为空）：该条目本次没有任何目标请求，
        // 其下次主报时实例明确失败（失败原因取渲染失败分类）。
        for f in failures where f.identifier.isEmpty {
            guard let itemId = f.itemId, !itemsWithDesiredMain.contains(itemId),
                  let next = itemNextFireMillis[itemId], next > 0 else { continue }
            let already = out.contains {
                $0.key.itemId == itemId && $0.key.kind == .main
                    && abs($0.key.scheduledAtMillis - next) <= MissedAuditor.evidenceInstanceToleranceMillis
            }
            if already { continue }
            out.append(ScheduleEvidence.mainInstance(itemId: itemId,
                                                     scheduledAtMillis: next,
                                                     timeZoneIdentifier: fixedZoneId,
                                                     succeeded: false,
                                                     failureKind: f.kind.rawValue,
                                                     recordedAtMillis: recordedAtMillis))
        }
        return out
    }

    /// 计算单个请求的下一次触发时刻（epoch 毫秒），作为该预约实例的标识。
    /// - main：走与 `ChimeTimeMath.nextTriggerMillis` 相同的日期推进算法（按请求的固定时区或设备时区、
    ///   单日/每日掩码），保证与写入 `nextFire` 的主报时预期时刻完全一致；
    /// - prelude：保留秒位与跨午夜星期回退，直接复用 `ChimeNotificationPlanner.nextTriggerMillis`。
    static func occurrenceMillis(for request: PlannedChimeRequest, afterMillis: Int64,
                                 deviceZone: TimeZone) -> Int64 {
        if request.kind == .main {
            let zone = request.timeZoneId.flatMap { TimeZone(identifier: $0) } ?? deviceZone
            let mask = request.androidDay == 0 ? ChimeItem.allDaysMask : (1 << (request.androidDay - 1))
            return ChimeTimeMath.nextTriggerMillis(hour: request.hour, minute: request.minute,
                                                   nowMillis: afterMillis, zone: zone, daysMask: mask)
        }
        return ChimeNotificationPlanner.nextTriggerMillis(for: request, afterMillis: afterMillis,
                                                          deviceZone: deviceZone)
    }
}
