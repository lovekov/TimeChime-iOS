import Foundation

/// 报时数据存储（对应 Android `ChimeStore.kt`）：JSON 列表存 UserDefaults。
///
/// 位于 Core 层（仅依赖 Foundation），便于 Linux 逻辑校验与单元测试复用；
/// UI/调度层（ScheduleCoordinator）通过同名 API 调用。
enum ChimeStore {
    private static let key = "chime_items_json_v1"

    static func load(_ d: UserDefaults = ChimeSettings.defaults) -> [ChimeItem] {
        guard let data = d.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([ChimeItem].self, from: data)) ?? []
    }

    static func save(_ items: [ChimeItem], _ d: UserDefaults = ChimeSettings.defaults) {
        if let data = try? JSONEncoder().encode(items) {
            d.set(data, forKey: key)
        }
        // 数据版本自增，供诊断。
        d.set(ChimeSettings.dataVersion(d) + 1, forKey: "data_version")
    }

    /// 时刻重复检测：已存在相同 hour:minute 的条目。
    static func containsTime(_ items: [ChimeItem], hour: Int, minute: Int, ignoring id: Int64? = nil) -> Bool {
        items.contains { $0.hour == hour && $0.minute == minute && $0.id != id }
    }
}
