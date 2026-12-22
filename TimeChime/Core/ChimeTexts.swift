import Foundation

/// 纯播报文案与显示格式化（移植自 Android `ChimeTexts.kt`，语义逐条对齐）。
enum ChimeTexts {

    /// 常见时区 → 中文时间名映射；未收录回退 `fallbackZoneName`。
    static let zoneDisplayNames: [String: String] = [
        "Asia/Shanghai": "北京时间", "PRC": "北京时间", "Asia/Chongqing": "北京时间",
        "Asia/Harbin": "北京时间", "Asia/Macau": "北京时间",
        "Asia/Tokyo": "东京时间", "Asia/Seoul": "首尔时间", "Asia/Singapore": "新加坡时间",
        "Asia/Dubai": "迪拜时间", "Asia/Kolkata": "新德里时间", "Asia/Calcutta": "新德里时间",
        "Asia/Bangkok": "曼谷时间", "Asia/Jakarta": "雅加达时间",
        "Europe/London": "伦敦时间", "Europe/Paris": "巴黎时间", "Europe/Berlin": "柏林时间",
        "Europe/Moscow": "莫斯科时间",
        "America/New_York": "纽约时间", "America/Chicago": "芝加哥时间",
        "America/Los_Angeles": "洛杉矶时间", "America/Denver": "丹佛时间",
        "Australia/Sydney": "悉尼时间", "Pacific/Auckland": "奥克兰时间",
        "UTC": "世界协调时间"
    ]

    /// 未收录时区的回退时间名。
    static let fallbackZoneName = "当地时间"

    /// 时区 ID → 播报用中文时间名。
    static func zoneDisplayName(_ zoneIdText: String) -> String {
        zoneDisplayNames[zoneIdText] ?? fallbackZoneName
    }

    /// 中文时段词：0–5「凌晨」，6–11「上午」，12「中午」，13–17「下午」，18–23「晚上」。
    static func periodLabel(_ hour: Int) -> String {
        precondition((0...23).contains(hour), "非法小时: \(hour)")
        switch hour {
        case 0..<6: return "凌晨"
        case 6..<12: return "上午"
        case 12: return "中午"
        case 13..<18: return "下午"
        default: return "晚上"
        }
    }

    /// 0..23 → 12 小时制的小时数字（0/12 → 12，13-23 → 1-11）。
    static func hour12Number(_ hour: Int) -> Int {
        if hour == 0 { return 12 }
        if hour > 12 { return hour - 12 }
        return hour
    }

    /// 时间选择滚轮的小时标签（0..23）：24 小时制「00」…「23」；
    /// 12 小时制与播报同源：「凌晨12」「上午6」「中午12」「下午1」…「晚上11」。
    static func hourWheelLabels(is12Hour: Bool) -> [String] {
        (0...23).map { h in
            if is12Hour { return "\(periodLabel(h))\(hour12Number(h))" }
            return String(format: "%02d", h)
        }
    }

    /// 分钟滚轮标签：00…59。
    static var minuteWheelLabels: [String] { (0...59).map { String(format: "%02d", $0) } }

    /// 默认播报文本，如「现在是北京时间，上午8点整。」
    /// 时段词见 `periodLabel`；整点说「整」，非整点说「X分」；
    /// `zoneName` 为空时省略时间名与后面的逗号。带中文标点，整句送交 TTS。
    static func defaultText(hour: Int, minute: Int, zoneName: String = "") -> String {
        precondition((0...23).contains(hour) && (0...59).contains(minute), "非法时间: \(hour):\(minute)")
        let period = periodLabel(hour)
        let h12 = hour12Number(hour)
        let minuteText = minute == 0 ? "整" : "\(minute)分"
        let zonePrefix = zoneName.isEmpty ? "" : "\(zoneName)，"
        return "现在是\(zonePrefix)\(period)\(h12)点\(minuteText)。"
    }

    /// 页面时间显示：24 小时制「07:05」；12 小时制「凌晨12:05」「上午7:05」「晚上11:59」。
    static func formatDisplayTime(hour: Int, minute: Int, is12Hour: Bool) -> String {
        precondition((0...23).contains(hour) && (0...59).contains(minute), "非法时间: \(hour):\(minute)")
        if !is12Hour { return String(format: "%02d:%02d", hour, minute) }
        return String(format: "%@%d:%02d", periodLabel(hour), hour12Number(hour), minute)
    }

    /// 以「从午夜起的分钟数」（0..1439）为输入的时间显示（静默时段等设置项用）。
    static func formatMinuteOfDay(_ minuteOfDay: Int, is12Hour: Bool) -> String {
        precondition((0..<1440).contains(minuteOfDay), "非法分钟: \(minuteOfDay)")
        return formatDisplayTime(hour: minuteOfDay / 60, minute: minuteOfDay % 60, is12Hour: is12Hour)
    }

    /// 批量添加预览：短列表全列，长列表显示前 3 个 + … + 后 2 个。
    static func bulkPreview(_ times: [(Int, Int)], maxShown: Int = 5, is12Hour: Bool = false) -> String {
        if times.isEmpty { return "" }
        let fmt = { (t: (Int, Int)) in formatDisplayTime(hour: t.0, minute: t.1, is12Hour: is12Hour) }
        if times.count <= maxShown {
            return times.map(fmt).joined(separator: "、")
        }
        let head = times.prefix(3).map(fmt)
        let tail = times.suffix(2).map(fmt)
        return (head + ["…"] + tail).joined(separator: "、")
    }

    /// 倒计时文案：「还有 X 秒 / X 分钟 / X 小时 Y 分 / X 天 Y 小时」。
    static func countdownText(nowMillis: Int64, targetMillis: Int64) -> String {
        let totalSeconds = max(0, (targetMillis - nowMillis) / 1000)
        switch totalSeconds {
        case 0..<60: return "还有 \(totalSeconds) 秒"
        case 60..<3600: return "还有 \(totalSeconds / 60) 分钟"
        case 3600..<86400:
            let h = totalSeconds / 3600
            let m = (totalSeconds % 3600) / 60
            return m == 0 ? "还有 \(h) 小时" : "还有 \(h) 小时 \(m) 分"
        default:
            let d = totalSeconds / 86400
            let h = (totalSeconds % 86400) / 3600
            return h == 0 ? "还有 \(d) 天" : "还有 \(d) 天 \(h) 小时"
        }
    }

    /// 触发时刻的日期标签：今天/明天/后天，其余「周X」（按 `zone` 时区的本地日期）。
    static func dayLabel(nowMillis: Int64, triggerMillis: Int64, zone: TimeZone) -> String {
        let cal = Calendar(identifier: .gregorian)
        var c1 = cal.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(nowMillis) / 1000))
        c1.timeZone = zone
        var c2 = cal.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(triggerMillis) / 1000))
        c2.timeZone = zone
        let d1 = cal.date(from: c1) ?? Date()
        let d2 = cal.date(from: c2) ?? Date()
        let days = cal.dateComponents([.day], from: d1, to: d2).day ?? 0
        switch days {
        case 0: return "今天"
        case 1: return "明天"
        case 2: return "后天"
        default:
            // weekday 1=周日…7=周六（Gregorian）；映射到周一开头的名字表。
            let wd = (cal.component(.weekday, from: d2) + 5) % 7
            return ChimeItem.dayNames[wd]
        }
    }

    // ---------- 整点强调拆分（对应 Android v4.9.6） ----------

    /// 默认模板时间尾部：「时段词+数字+点+整/分」（如「上午8点整」）。
    private static let periodTimeTail = try! NSRegularExpression(pattern: "(凌晨|上午|中午|下午|晚上)\\d{1,2}点(整|\\d{1,2}分)")

    /// 结尾时间兜底：以「X点整 / X点Y分」结尾但前面没有时段词。
    private static let endTimeTail = try! NSRegularExpression(pattern: "\\d{1,2}点(整|\\d{1,2}分)$")

    /// 把最终播报文本拆成「引导段 → 时间段」两段（电台报时风格）：
    /// 1. 默认模板（可含前缀）：时间尾部之前为引导段；
    /// 2. 结尾时间兜底：无时段词但以时间结尾，引导段至少 2 字；
    /// 3. 标点兜底：按最后一个「，。！？」拆分（文本以标点结尾时该标点属于时间段）。
    /// 拆不出两段返回 nil：整段按原样播报。纯函数。
    static func splitAnnounce(_ text: String) -> (head: String, tail: String)? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        let ns = t as NSString
        if let m = periodTimeTail.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) {
            let head = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespaces)
            if !head.isEmpty { return (head, ns.substring(from: m.range.location)) }
        }
        if let m = endTimeTail.firstMatch(in: t, options: [], range: NSRange(location: 0, length: ns.length)) {
            let head = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespaces)
            if head.count >= 2 { return (head, ns.substring(from: m.range.location)) }
        }
        // 标点兜底。
        let chars = Array(t)
        let last = chars.count - 1
        let stopSet: Set<Character> = ["，", "。", "！", "？"]
        let start = stopSet.contains(chars[last]) ? last - 1 : last
        var idx = -1
        if start >= 0 {
            for i in stride(from: start, through: 0, by: -1) where stopSet.contains(chars[i]) {
                idx = i
                break
            }
        }
        if idx >= 1 {
            let head = String(chars[0...idx]).trimmingCharacters(in: .whitespaces)
            let tail = String(chars[(idx + 1)...]).trimmingCharacters(in: .whitespaces)
            if !head.isEmpty && !tail.isEmpty { return (head, tail) }
        }
        return nil
    }
}
