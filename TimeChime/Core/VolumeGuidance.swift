import Foundation

/// iOS 27 系统音量两类目（「闹钟与计时器」与「提醒与系统声音」）的适配边界与用户引导（纯逻辑，容器可测）。
///
/// 事实边界（source(4) 最终收尾手册 §3）：
/// - Apple 在 iOS 27 的系统音量设置中区分两类音量：
///   - 「闹钟与计时器（Alarms and Timers）」：系统闹钟、计时器等声音类别；
///   - 「提醒与系统声音（Alerts and System Sounds）」：系统提醒及相关声音类别。
///   快捷指令的 `Set Volume` 动作也支持按类别设置音量；快捷指令音量操作属于系统快捷指令能力，
///   不是第三方 App 内可直接调用的公开 API（未经验证不得如此描述）。
/// - TimeChime 当前实际使用 UserNotifications 本地通知，不能声称普通通知一定使用「闹钟与计时器」独立音量；
///   建议用户检查 iPhone 的提醒/通知声音设置并实际试听。
/// - AlarmKit 当前仍是 `verificationPending` 骨架（未实现）；只有未来真正集成并真机验证后，
///   才能说明其与「闹钟与计时器」音量的关系。
/// - Apple 未向第三方 App 提供公开 API 直接修改系统音量；不提供私有/未公开接口。
///   `AVAudioSession.outputVolume` 只是只读系统音量信息，不得伪装成可写接口。
/// 因此 App 只做「说明 + 打开本 App 系统设置页」的引导，不提供无法生效的 App 内音量假开关，
/// 不调用私有 API，不模拟点击/自动执行系统快捷指令，也不保证突破静音、专注模式或系统音量限制。
enum VolumeGuidance {

    /// 提供「闹钟与计时器」独立音量设置的最低系统主版本号（iOS 27）。
    static let alarmVolumeSettingsMinimumMajorVersion = 27

    /// 是否展示 iOS 27 独立音量说明：仅 iOS 27 及以上（手册 §3.4）。
    static func shouldShowGuidance(osMajorVersion: Int) -> Bool {
        osMajorVersion >= alarmVolumeSettingsMinimumMajorVersion
    }

    /// 本 App 能否通过公开 API 直接修改系统「闹钟与计时器」音量：否。
    /// （不编造 `setAlarmVolume()` 之类不存在的 API；不使用私有 API。）
    static let canProgrammaticallySetSystemAlarmVolume = false

    /// 是否允许 App 内提供直接调节系统音量的滑块：否（只能展示说明）。
    static let allowsInAppSystemVolumeSlider = false

    /// 系统音量的两个类别名称（用于文案与测试核对，避免把两类混为一谈）。
    static let alarmCategoryName = "闹钟与计时器（Alarms and Timers）"
    static let alertsCategoryName = "提醒与系统声音（Alerts and System Sounds）"

    static let sectionTitle = "iOS 27 音量"
    static let guidanceTitle = "关于 iOS 27 的“闹钟与计时器”与“提醒与系统声音”音量"

    /// 普通通知路径说明（用户可见引导；明确区分两类系统音量，并如实标注未验证）。
    static let notificationsPathNote =
        "iOS 27 在“设置 → 声音与触感”中区分两类音量：“闹钟与计时器（Alarms and Timers）”用于系统闹钟、计时器等声音，“提醒与系统声音（Alerts and System Sounds）”用于系统提醒及相关声音。当前本 App 使用普通通知（UserNotifications）报时，不能断定它使用“闹钟与计时器”独立音量：建议你在 iPhone“设置 → 声音与触感 → 提醒与系统声音”及“设置 → 通知”中检查提醒/通知声音设置，并实际试听效果。若希望使用“闹钟与计时器”音量，可前往“设置 → 声音与触感 → 闹钟与计时器”调整；普通通知是否跟随该独立音量需在 iOS 27 真机验证，验证前不作承诺。实际音量行为以系统版本、用户授权与设备测试为准，本 App 不保证能突破静音、专注模式或系统音量限制。"

    /// AlarmKit 路径说明（未实现时如实标注，与普通通知路径分开说明）。
    static let alarmKitPathNote =
        "闹钟级报时（AlarmKit）当前尚未实现，选择后仍按普通通知执行，并不会让普通通知变成系统闹钟；只有未来真正接入 AlarmKit 并经真机验证后，才能说明其声音与“闹钟与计时器”音量的关系。"

    /// 快捷指令引导（仅文字说明：不在 App 内执行、不自动创建自动化；不描述为 App 内公开 API）。
    static let shortcutsNote =
        "提示：iOS 27 的“快捷指令 → 设置音量（Set Volume）”动作可在快捷指令中按“闹钟与计时器”等类别设置音量。这是快捷指令 App 的系统能力，不是本 App 内可直接调用的公开 API，未经真机验证不作承诺；本 App 不会在后台执行快捷指令、也不会自动创建个人自动化，如需使用请由你在快捷指令 App 中手动运行。"

    static let settingsEntryTitle = "打开本 App 的系统设置"
    static let settingsEntryNote =
        "仅打开本 App 的系统设置页；系统未提供直达“声音与触感”子页面的公开入口，请从“设置 → 声音与触感”手动进入。"

    /// 供诊断日志使用的单行摘要（如实记录能力边界，不宣称控制音量）。
    static var diagnosticSummary: String {
        "iOS 27 音量边界：系统区分“闹钟与计时器”与“提醒与系统声音”两类音量；第三方 App 无公开 API 可写系统“闹钟与计时器”独立音量（App 内调音量=false），AVAudioSession.outputVolume 仅为只读系统音量信息，未用作写入接口；普通通知路径与 AlarmKit 路径的真机音量行为均待验证。"
    }
}
