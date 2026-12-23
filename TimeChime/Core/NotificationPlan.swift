import Foundation

/// 一条报时计划派生出的通知请求类型（Codable：参与调度证据实例键的持久化）。
enum ChimeRequestKind: String, Equatable, Codable {
    case main
    case prelude
}

/// 对账模型里的「目标通知请求」：完全由本地计划推导，不依赖 UserNotifications。
struct PlannedChimeRequest: Equatable {
    let identifier: String
    let itemId: Int64
    let kind: ChimeRequestKind
    /// 目标时区墙上时间（小时/分钟/秒；主报时秒恒为 0，提前提醒保留秒级精度）。
    let hour: Int
    let minute: Int
    /// 秒（0…59）。提前提醒按 leadSeconds 保留真实秒位，不再被分钟级截断。
    let second: Int
    /// iOS 日历触发器 weekday（1=周日 … 7=周六）。
    let weekday: Int
    /// Android 口径星期（1=周一 … 7=周日）。
    let androidDay: Int
    let soundFileName: String
    let title: String
    let body: String
    /// 固定时区的标识符；nil = 跟随系统时区（不固定）。
    let timeZoneId: String?

    /// 用于与系统 pending 请求比对「是否变化」的指纹。
    var fingerprint: RequestFingerprint {
        RequestFingerprint(hour: hour, minute: minute, second: second, weekday: weekday,
                           timeZoneId: timeZoneId ?? "", soundFileName: soundFileName,
                           title: title, body: body)
    }
}

/// 通知请求指纹：同一 ID 下任一字段变化都要求先移除再重建。
/// `second` 必须参与指纹：提前量从 10s 改 30s 时秒位变化，旧请求必须被替换。
struct RequestFingerprint: Equatable {
    let hour: Int
    let minute: Int
    let second: Int
    let weekday: Int
    let timeZoneId: String
    let soundFileName: String
    let title: String
    let body: String

    /// 旧版本创建的请求（userInfo 中没有指纹字段）——永不等于任何目标指纹，强制重建。
    static let legacy = RequestFingerprint(hour: -1, minute: -1, second: -1, weekday: -1,
                                           timeZoneId: "__legacy__", soundFileName: "",
                                           title: "", body: "")
}

/// 静默时段配置快照。
struct QuietConfig: Equatable {
    var enabled: Bool
    var startMinute: Int
    var endMinute: Int

    static let disabled = QuietConfig(enabled: false, startMinute: 0, endMinute: 0)
}

/// 一次对账的执行计划：要删哪些、要加哪些、哪些保持不动。
struct ReconciliationPlan: Equatable {
    /// 需要从系统移除的标识：stale（计划已不存在） + changed（同 ID 但内容/时间/声音变化）。
    var toRemove: [String]
    /// 需要新增（或重建）的请求：changed + missing。
    var toAdd: [PlannedChimeRequest]
    /// 指纹完全一致、保持不动的标识。
    var unchanged: [String]
    /// 其中属于「计划已不存在」的旧标识。
    var stale: [String]
    /// 其中属于「同 ID 但内容变化」的旧标识。
    var changed: [String]
}

/// 通知计划生成器与对账器（纯逻辑，Linux Swift 容器可测）。
///
/// 标识命名空间（每条报时计划可推导出全部归属 ID）：
/// - 主报时：`chime-main-<itemId>-w<androidDay>`（androidDay 1…7）
/// - 提前提醒：`chime-pre-<itemId>-w<androidDay>`
/// - 测试报时：`chime-test`（不参与报时计划对账，由测试报时流程单独管理）
enum ChimeNotificationPlanner {

    static let mainPrefix = "chime-main-"
    static let preludePrefix = "chime-pre-"
    static let testIdentifier = "chime-test"

    static func mainId(_ itemId: Int64, androidDay: Int) -> String { "\(mainPrefix)\(itemId)-w\(androidDay)" }
    static func preludeId(_ itemId: Int64, androidDay: Int) -> String { "\(preludePrefix)\(itemId)-w\(androidDay)" }
    /// 每天启用时使用「每日重复」触发器的标识（不含 weekday，1 个请求代替 7 个按星期请求）。
    static func dailyMainId(_ itemId: Int64) -> String { "\(mainPrefix)\(itemId)-daily" }
    static func dailyPreludeId(_ itemId: Int64) -> String { "\(preludePrefix)\(itemId)-daily" }

    /// 从标识符解析归属条目 ID（无法解析返回 nil）。
    static func itemId(from identifier: String) -> Int64? {
        for prefix in [mainPrefix, preludePrefix] where identifier.hasPrefix(prefix) {
            let rest = identifier.dropFirst(prefix.count)
            guard let dash = rest.lastIndex(of: "-") else { return nil }
            return Int64(rest[..<dash])
        }
        return nil
    }

    /// 是否为本 App 报时计划归属的标识（主报时 / 提前提醒）。
    static func isAppChimeIdentifier(_ id: String) -> Bool {
        id.hasPrefix(mainPrefix) || id.hasPrefix(preludePrefix)
    }

    /// 从标识符判断请求类型（历史通知没有 `kind` 字段时的兜底识别，手册 §1.2）：
    /// `chime-main-*` → main；`chime-pre-*` → prelude；其余（测试通知/无法识别）→ nil。
    /// 无法识别时调用方不得当作主报时送达证据。
    static func requestKind(fromIdentifier identifier: String) -> ChimeRequestKind? {
        if identifier.hasPrefix(mainPrefix) { return .main }
        if identifier.hasPrefix(preludePrefix) { return .prelude }
        return nil
    }

    /// Android 星期口径（1=周一…7=周日）→ iOS weekday（1=周日…7=周六）。
    static func iosWeekday(androidDay: Int) -> Int {
        androidDay == 7 ? 1 : androidDay + 1
    }

    /// 提前提醒的墙上时间：秒域计算 `(hour*3600 + minute*60) - leadSeconds`，跨午夜回绕到前一天；
    /// 返回完整的 时/分/秒（iOS 日历触发器支持秒级 `DateComponents.second`），不再截断到整分。
    /// 例：08:00 提前 10s → 07:59:50；08:00 提前 30s → 07:59:30；08:00 提前 60s → 07:59:00；
    /// 00:00 提前 30s → 前一天 23:59:30。
    static func preludeWallTime(hour: Int, minute: Int, leadSeconds: Int)
        -> (hour: Int, minute: Int, second: Int, crossedMidnight: Bool) {
        let secondOfDay = hour * 3600 + minute * 60 - leadSeconds
        let wrapped = secondOfDay < 0
        let normalized = ((secondOfDay % 86_400) + 86_400) % 86_400
        return (normalized / 3600, (normalized % 3600) / 60, normalized % 60, wrapped)
    }

    /// 提前提醒是否单独落在静默时段内（复审手册第二阶段）：
    /// 主报时与提前提醒**分别**判断，只取消落入静默的那一种，不因其中一个被静默就连带取消另一个。
    /// 静默区间按分钟粒度定义（与设置 UI 一致），提前提醒的秒位按所在分钟归属：
    /// `05:59:30` 归属 05:59 这一分钟（< 06:00 → 在静默内）；`06:00:00` 归属 06:00（不在静默内）。
    static func preludeInQuietPeriod(hour: Int, minute: Int, second: Int,
                                     quiet: QuietConfig) -> Bool {
        guard quiet.enabled else { return false }
        // 秒级边界：静默结束边界之前最后一分钟内的任何秒位都仍属静默（如 21:00–06:00 时 05:59:59 仍静默）。
        return ChimeTimeMath.isInQuietPeriod(hour * 60 + minute,
                                             quietStartMinute: quiet.startMinute,
                                             quietEndMinute: quiet.endMinute)
    }

    /// 为单条报时计划生成目标通知请求。
    /// - 静默时段内 → 主报时返回空数组（旧请求会在对账中作为 stale 被清除）。
    /// - 提前提醒**单独**判断静默：主报时保留时，仅取消落入静默区间的提前叮咚（复审手册第二阶段）。
    /// - 主报时与提前提醒使用完全一致的时区语义（固定时区都带 timeZoneId，跟随系统都为 nil）。
    static func requests(for item: ChimeItem, soundFileName: String, preludeSoundFileName: String?,
                         leadSeconds: Int, quiet: QuietConfig, fixedZone: TimeZone?) -> [PlannedChimeRequest] {
        if quiet.enabled && ChimeTimeMath.isInQuietPeriod(item.minutesOfDay,
                                                          quietStartMinute: quiet.startMinute,
                                                          quietEndMinute: quiet.endMinute) {
            return []
        }
        let tzId = fixedZone?.identifier
        let title = "准点报时"
        let mainBody = item.label.isEmpty ? "到点了，\(item.displayTime)" : item.label
        let effectiveLead = max(0, leadSeconds)
        var out: [PlannedChimeRequest] = []

        // 每天启用：用单个「每日重复」触发器（DateComponents 不带 weekday），
        // 请求数从 7 降到 1（容量优化，语义与原按星期拆 7 个完全一致）。
        if item.isEveryDay {
            out.append(PlannedChimeRequest(identifier: dailyMainId(item.id),
                                           itemId: item.id, kind: .main,
                                           hour: item.hour, minute: item.minute, second: 0,
                                           weekday: 0, androidDay: 0,
                                           soundFileName: soundFileName,
                                           title: title, body: mainBody, timeZoneId: tzId))
            if let preludeFile = preludeSoundFileName, effectiveLead > 0 {
                let pt = preludeWallTime(hour: item.hour, minute: item.minute, leadSeconds: effectiveLead)
                // 提前提醒独立静默判断（复审手册第二阶段）。
                guard !preludeInQuietPeriod(hour: pt.hour, minute: pt.minute, second: pt.second, quiet: quiet) else {
                    return out
                }
                out.append(PlannedChimeRequest(identifier: dailyPreludeId(item.id),
                                               itemId: item.id, kind: .prelude,
                                               hour: pt.hour, minute: pt.minute, second: pt.second,
                                               weekday: 0, androidDay: 0,
                                               soundFileName: preludeFile,
                                               title: title, body: "\(item.displayTime) 快到了",
                                               timeZoneId: tzId))
            }
            return out
        }

        for androidDay in 1...7 where ChimeItem.isEnabledDay(item.daysOfWeek, androidDay) {
            out.append(PlannedChimeRequest(identifier: mainId(item.id, androidDay: androidDay),
                                           itemId: item.id,
                                           kind: .main,
                                           hour: item.hour,
                                           minute: item.minute,
                                           second: 0,
                                           weekday: iosWeekday(androidDay: androidDay),
                                           androidDay: androidDay,
                                           soundFileName: soundFileName,
                                           title: title,
                                           body: mainBody,
                                           timeZoneId: tzId))
            if let preludeFile = preludeSoundFileName, effectiveLead > 0 {
                let pt = preludeWallTime(hour: item.hour, minute: item.minute, leadSeconds: effectiveLead)
                // 提前提醒独立静默判断（复审手册第二阶段）：仅取消落入静默的那一条提前叮咚。
                if preludeInQuietPeriod(hour: pt.hour, minute: pt.minute, second: pt.second, quiet: quiet) {
                    continue
                }
                let preludeAndroidDay = pt.crossedMidnight ? (androidDay == 1 ? 7 : androidDay - 1) : androidDay
                out.append(PlannedChimeRequest(identifier: preludeId(item.id, androidDay: androidDay),
                                               itemId: item.id,
                                               kind: .prelude,
                                               hour: pt.hour,
                                               minute: pt.minute,
                                               second: pt.second,
                                               weekday: iosWeekday(androidDay: preludeAndroidDay),
                                               androidDay: preludeAndroidDay,
                                               soundFileName: preludeFile,
                                               title: title,
                                               body: "\(item.displayTime) 快到了",
                                               timeZoneId: tzId))
            }
        }
        return out
    }

    /// 为全部报时计划生成目标通知请求（没有成功渲染出音频的条目不在 soundFileNames 中 → 不生成请求，
    /// 由调用方以渲染失败记录明确反馈，不静默显示为已启用）。
    static func desiredRequests(items: [ChimeItem], soundFileNames: [Int64: String],
                                preludeSoundFileName: String?, leadSeconds: Int,
                                quiet: QuietConfig, fixedZone: TimeZone?) -> [PlannedChimeRequest] {
        var out: [PlannedChimeRequest] = []
        for item in items {
            guard let sound = soundFileNames[item.id] else { continue }
            out += requests(for: item, soundFileName: sound, preludeSoundFileName: preludeSoundFileName,
                            leadSeconds: leadSeconds, quiet: quiet, fixedZone: fixedZone)
        }
        return out
    }

    /// 对账：desired 与系统中当前归属本 App 的 existing 做差集。
    /// - stale = existing - desired → 删除
    /// - missing = desired - existing → 新增
    /// - changed = 同 ID 但指纹不同 → 先删后建
    static func reconcile(desired: [PlannedChimeRequest],
                          existing: [String: RequestFingerprint]) -> ReconciliationPlan {
        var desiredById: [String: PlannedChimeRequest] = [:]
        var desiredOrder: [String] = []
        for r in desired where desiredById[r.identifier] == nil {
            desiredById[r.identifier] = r
            desiredOrder.append(r.identifier)
        }

        var stale: [String] = []
        var changed: [String] = []
        var unchanged: [String] = []
        var toAdd: [PlannedChimeRequest] = []

        for id in desiredOrder {
            let req = desiredById[id]!
            if let ex = existing[id] {
                if ex == req.fingerprint {
                    unchanged.append(id)
                } else {
                    changed.append(id)
                    toAdd.append(req)
                }
            } else {
                toAdd.append(req)
            }
        }
        for id in existing.keys where desiredById[id] == nil {
            stale.append(id)
        }
        stale.sort()
        changed.sort()
        return ReconciliationPlan(toRemove: stale + changed, toAdd: toAdd, unchanged: unchanged,
                                   stale: stale, changed: changed)
    }

    /// 构造通知触发器的 `DateComponents`（显式 Gregorian Calendar 口径）：
    /// - 固定时区：显式设置 `calendar`（Gregorian + 固定时区）与 `timeZone`，主报时与提前提醒完全一致；
    /// - 跟随系统：`calendar` 与 `timeZone` 均留 nil，由系统在触发时按设备当前时区解析，
    ///   设备换时区后仍按本地墙上时间触发（不会固定为创建时的旧时区）；
    /// - `second` 保留请求中的真实秒位（主报时 0，提前提醒按 leadSeconds 保留秒级精度）。
    static func dateComponents(for request: PlannedChimeRequest) -> DateComponents {
        var comps = DateComponents()
        comps.hour = request.hour
        comps.minute = request.minute
        comps.second = request.second
        if request.weekday > 0 {
            comps.weekday = request.weekday // 0 = 每日重复（不带 weekday）
        }
        if let tzId = request.timeZoneId, let zone = TimeZone(identifier: tzId) {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = zone
            comps.calendar = cal
            comps.timeZone = zone
        }
        return comps
    }

    /// 读取请求在指定「设备时区」下的下一次触发时刻（毫秒），用于测试验证时区语义。
    /// 固定时区按请求自身时区计算；跟随系统按传入的设备时区计算。
    static func nextTriggerMillis(for request: PlannedChimeRequest, afterMillis: Int64,
                                  deviceZone: TimeZone) -> Int64 {
        let zone: TimeZone
        if let tzId = request.timeZoneId, let fixed = TimeZone(identifier: tzId) {
            zone = fixed
        } else {
            zone = deviceZone
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let base = Date(timeIntervalSince1970: Double(afterMillis) / 1000)
        var comps = DateComponents()
        comps.hour = request.hour
        comps.minute = request.minute
        comps.second = request.second
        if request.weekday > 0 {
            comps.weekday = request.weekday
        }
        let next = cal.nextDate(after: base, matching: comps, matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
        guard let next else { return 0 }
        return Int64((next.timeIntervalSince1970 * 1000).rounded())
    }
}
