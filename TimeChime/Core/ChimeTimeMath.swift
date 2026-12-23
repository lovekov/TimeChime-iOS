import Foundation

/// 纯时间计算逻辑（移植自 Android `ChimeTimeMath.kt`）。
///
/// 时区说明：报时时刻 hour:minute 始终按「目标时区」的本地时间解释，与设备当前时区
/// 无关——用户出差/旅行时仍可按约定时区准点报时。
enum ChimeTimeMath {

    /// 一天的分钟数。
    static let minutesPerDay = 24 * 60

    /// 常规漏报容差：2 分钟（覆盖送达延迟）。
    static let missedToleranceMillis: Int64 = 120_000

    /// 测试报时预约延迟下限：2 分钟。
    static let testChimeMinDelayMillis: Int64 = 2 * 60 * 1000

    /// 每日兜底检查时刻（本地 04:00，仅用于漏报审计的兜底刷新提示）。
    static let dailyHealHour = 4

    // ---------- 基础工具 ----------

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        return cal
    }

    /// 在 `zone` 时区构造「nowMillis 本地日期 + offsetDays 天」的 hour:minute 时刻（epoch 毫秒）。
    /// 若该本地时刻在当天不存在（春季拨快），`date(from:)` 返回 nil 时向后顺延一分钟查找。
    private static func localTimeMillis(base nowMillis: Int64, offsetDays: Int,
                                        hour: Int, minute: Int, zone: TimeZone) -> Int64 {
        let cal = calendar(zone)
        let nowDate = Date(timeIntervalSince1970: Double(nowMillis) / 1000)
        var comps = cal.dateComponents([.year, .month, .day], from: nowDate)
        comps.day! += offsetDays
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        if let d = cal.date(from: comps) {
            return Int64((d.timeIntervalSince1970 * 1000).rounded())
        }
        // 夏令时边缘兜底：该本地时刻不存在，逐分钟向后找（最多 2 小时）。
        for add in 1...(2 * 60) {
            comps.minute = minute + add
            if let d = cal.date(from: comps) {
                return Int64((d.timeIntervalSince1970 * 1000).rounded())
            }
        }
        return nowMillis
    }

    /// 当前时刻在 `zone` 时区的「从午夜起的分钟数」。
    static func minuteOfDay(nowMillis: Int64, zone: TimeZone) -> Int {
        let cal = calendar(zone)
        let comps = cal.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: Double(nowMillis) / 1000))
        return (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
    }

    // ---------- 调度 ----------

    /// 计算从 `nowMillis` 起，在 `zone` 时区内下一次到达 hour:minute 且落在启用日的时间戳（毫秒）。
    /// 今天的目标时刻尚未过去且今天是启用日则返回今天，否则逐日向后找（至多 7 天）。
    static func nextTriggerMillis(hour: Int, minute: Int, nowMillis: Int64,
                                  zone: TimeZone, daysMask: Int = ChimeItem.allDaysMask) -> Int64 {
        precondition((0...23).contains(hour) && (0...59).contains(minute), "非法时间: \(hour):\(minute)")
        precondition((1...ChimeItem.allDaysMask).contains(daysMask), "daysMask 至少启用一天: \(daysMask)")
        for offset in 0...7 {
            let target = localTimeMillis(base: nowMillis, offsetDays: offset, hour: hour, minute: minute, zone: zone)
            if target <= nowMillis { continue } // 今天此刻已过去（仅 offset=0 可能）
            if let d = Date(timeIntervalSince1970: Double(target) / 1000) as Date?,
               calendar(zone).component(.weekday, from: d) != -1 {
                // iOS weekday：1=周日…7=周六 → Android 口径 dayOfWeek（1=周一…7=周日）
                let androidDay = ((calendar(zone).component(.weekday, from: d) + 5) % 7) + 1
                if ChimeItem.isEnabledDay(daysMask, androidDay) {
                    return target
                }
            }
        }
        // daysMask 非空时 7 天内必命中，理论上到不了这里。
        fatalError("7 天内未找到启用日，daysMask=\(daysMask)")
    }

    /// 判断某分钟是否落在静默时段内：
    /// start < end → [start, end)；start > end → 跨午夜 [start, 24:00) ∪ [00:00, end)；
    /// 两者相等视为未启用，恒 false。
    static func isInQuietPeriod(_ minuteOfDay: Int, quietStartMinute: Int, quietEndMinute: Int) -> Bool {
        precondition((0..<minutesPerDay).contains(minuteOfDay), "非法的 minuteOfDay: \(minuteOfDay)")
        if quietStartMinute == quietEndMinute { return false }
        if quietStartMinute < quietEndMinute {
            return minuteOfDay >= quietStartMinute && minuteOfDay < quietEndMinute
        }
        return minuteOfDay >= quietStartMinute || minuteOfDay < quietEndMinute
    }

    /// 「下次报时」用的有效性触发时刻（复审手册第三阶段）：
    /// 与 `NotificationPlan` 的调度有效性规则一致——排除**静默时段内不会生成通知**的计划，
    /// 静默计划继续向后找下一条真正有效的触发；未启用静默时与 `nextTriggerMillis` 完全一致。
    /// `isEveryDay` 的计划静默判定按计划时刻本身（与 `ChimeNotificationPlanner.requests` 主报时口径相同）。
    static func nextValidTriggerMillis(hour: Int, minute: Int, nowMillis: Int64,
                                       zone: TimeZone, daysMask: Int = ChimeItem.allDaysMask,
                                       quietEnabled: Bool = false,
                                       quietStartMinute: Int = 0, quietEndMinute: Int = 0) -> Int64 {
        precondition((0...23).contains(hour) && (0...59).contains(minute), "非法时间: \(hour):\(minute)")
        precondition((1...ChimeItem.allDaysMask).contains(daysMask), "daysMask 至少启用一天: \(daysMask)")
        for offset in 0...7 {
            let target = localTimeMillis(base: nowMillis, offsetDays: offset, hour: hour, minute: minute, zone: zone)
            if target <= nowMillis { continue } // 今天此刻已过去（仅 offset=0 可能）
            let d = Date(timeIntervalSince1970: Double(target) / 1000)
            let androidDay = ((calendar(zone).component(.weekday, from: d) + 5) % 7) + 1
            guard ChimeItem.isEnabledDay(daysMask, androidDay) else { continue }
            if quietEnabled {
                let minuteOfDay = calComponentHour(zone, d) * 60 + calComponentMinute(zone, d)
                if isInQuietPeriod(minuteOfDay,
                                   quietStartMinute: quietStartMinute,
                                   quietEndMinute: quietEndMinute) {
                    continue // 静默时段内的这次触发不会生成通知，继续找下一条
                }
            }
            return target
        }
        // daysMask 非空时 7 天内必命中启用日；若整天都在静默时段（如 21:00–06:00 且计划只在夜间），
        // 属于「当前没有有效计划」，返回 0 由 UI 显示空态。
        return 0
    }

    private static func calComponentHour(_ zone: TimeZone, _ d: Date) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        return cal.component(.hour, from: d)
    }

    private static func calComponentMinute(_ zone: TimeZone, _ d: Date) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        return cal.component(.minute, from: d)
    }

    /// 便捷入口：判断「现在」是否处于静默时段（按指定时区的本地时间）。
    static func isQuietNow(nowMillis: Int64, zone: TimeZone, quietStartMinute: Int, quietEndMinute: Int) -> Bool {
        isInQuietPeriod(minuteOfDay(nowMillis: nowMillis, zone: zone),
                        quietStartMinute: quietStartMinute, quietEndMinute: quietEndMinute)
    }

    /// 解析「当前时刻对应的报时预约时刻」（今天/昨天两个候选取离 now 更近者），漏报判定基准。
    static func resolveNearestChimeMillis(hour: Int, minute: Int, nowMillis: Int64, zone: TimeZone) -> Int64 {
        precondition((0...23).contains(hour) && (0...59).contains(minute), "非法时间: \(hour):\(minute)")
        let today = localTimeMillis(base: nowMillis, offsetDays: 0, hour: hour, minute: minute, zone: zone)
        let yesterday = localTimeMillis(base: nowMillis, offsetDays: -1, hour: hour, minute: minute, zone: zone)
        return abs(nowMillis - today) <= abs(nowMillis - yesterday) ? today : yesterday
    }

    /// 漏报判定：savedNextFire 已写入（>0）且已过去 2 分钟以上。
    static func isMissed(savedNextFire: Int64, now: Int64, toleranceMillis: Int64 = missedToleranceMillis) -> Bool {
        savedNextFire > 0 && savedNextFire < now - toleranceMillis
    }

    // ---------- 测试报时 ----------

    /// 测试报时触发时刻：至少等 `minDelayMillis`，再向上对齐到整分。
    static func nextTestTriggerMillis(nowMillis: Int64, minDelayMillis: Int64 = testChimeMinDelayMillis) -> Int64 {
        precondition(minDelayMillis >= 0, "非法的 minDelayMillis: \(minDelayMillis)")
        let minTrigger = nowMillis + minDelayMillis
        let aligned = ((minTrigger + 59_999) / 60_000) * 60_000
        return aligned <= nowMillis ? aligned + 60_000 : aligned
    }

    /// 测试报时剩余等待文案：「2 分 35 秒」「48 秒」（向上取整到秒）。
    static func formatTestCountdown(triggerAtMillis: Int64, nowMillis: Int64) -> String {
        let remaining = triggerAtMillis - nowMillis
        let totalSeconds = remaining <= 0 ? 0 : (remaining + 999) / 1000
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return minutes > 0
            ? "\(minutes) 分 \(String(format: "%02d", seconds)) 秒"
            : "\(seconds) 秒"
    }

    // ---------- 批量添加 ----------

    /// 批量生成报时时刻：从 startMinute 到 endMinute（均含），步长 intervalMinutes。
    /// endMinute < startMinute 时返回空列表（调用方负责校验提示）。
    static func generateBulkTimes(startMinute: Int, endMinute: Int, intervalMinutes: Int) -> [(Int, Int)] {
        precondition((0..<minutesPerDay).contains(startMinute), "非法的 startMinute: \(startMinute)")
        precondition((0..<minutesPerDay).contains(endMinute), "非法的 endMinute: \(endMinute)")
        precondition(intervalMinutes >= 1, "间隔必须至少 1 分钟: \(intervalMinutes)")
        guard endMinute >= startMinute else { return [] }
        var result: [(Int, Int)] = []
        var t = startMinute
        while t <= endMinute {
            result.append((t / 60, t % 60))
            t += intervalMinutes
        }
        return result
    }

    /// 「下次报时」卡片的前台刷新延迟：对齐到下一分钟边界 + 0.5s 缓冲（毫秒，(500, 60500]）。
    static func nextRefreshDelayMs(nowMillis: Int64) -> Int64 {
        60_000 - (nowMillis % 60_000) + 500
    }
}
