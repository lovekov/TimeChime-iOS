import Foundation

/// 一条报时配置（与 Android 端 `ChimeItem` 语义完全一致）。
///
/// - `hour`/`minute`：报时时刻（24 小时制）
/// - `label`：可选自定义播报文本；为空时用默认模板「现在是X点X分」
/// - `id`：稳定唯一标识，用于通知标识符与持久化去重
/// - `daysOfWeek`：启用日位掩码，bit0=周一 … bit6=周日（与 Android 同口径）；默认全周
struct ChimeItem: Identifiable, Codable, Equatable, Hashable {
    var id: Int64
    var hour: Int
    var minute: Int
    var label: String
    var daysOfWeek: Int

    init(id: Int64 = Int64(Date().timeIntervalSince1970 * 1000) ^ Int64.random(in: 0..<1_000_000),
         hour: Int, minute: Int, label: String = "", daysOfWeek: Int = ChimeItem.allDaysMask) {
        self.id = id
        self.hour = hour
        self.minute = minute
        self.label = label
        self.daysOfWeek = daysOfWeek
    }

    /// 全周启用（bit0=周一 … bit6=周日）。
    static let allDaysMask = 0b1111111
    /// 仅工作日（周一至周五）。
    static let weekdayMask = 0b0011111
    /// 仅周末（周六、周日）。
    static let weekendMask = 0b1100000

    /// 星期显示名，index 0=周一 … 6=周日。
    static let dayNames = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    /// dayOfWeek：1=周一 … 7=周日（与 Android `ChimeItem.isEnabledDay` 一致）。
    static func isEnabledDay(_ mask: Int, _ dayOfWeek: Int) -> Bool {
        guard (1...7).contains(dayOfWeek) else { return false }
        return (mask & (1 << (dayOfWeek - 1))) != 0
    }

    /// 转换为从午夜起的分钟数，便于排序与比较。
    var minutesOfDay: Int { hour * 60 + minute }

    /// 是否为全周启用。
    var isEveryDay: Bool { daysOfWeek == ChimeItem.allDaysMask }

    /// 启用日的显示文本：全周 →「每天」；仅工作日 →「仅工作日」；其余列出启用日。
    func daysDisplayText() -> String {
        if isEveryDay { return "每天" }
        if daysOfWeek == ChimeItem.weekdayMask { return "仅工作日" }
        if daysOfWeek == ChimeItem.weekendMask { return "仅周末" }
        return ChimeItem.dayNames.enumerated()
            .filter { ChimeItem.isEnabledDay(daysOfWeek, $0.offset + 1) }
            .map { $0.element }
            .joined(separator: "、")
    }

    /// 24 小时制显示文本，如 07:05。
    var displayTime: String { ChimeTexts.formatDisplayTime(hour: hour, minute: minute, is12Hour: false) }
}
