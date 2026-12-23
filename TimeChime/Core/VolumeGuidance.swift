import Foundation

/// iOS 27「Alarms and Timers（闹钟与计时器）」独立音量的适配边界与用户引导（纯逻辑，容器可测）。
///
/// 事实边界（最新复审手册 §5/§6）：
/// - Apple 在 iOS 27 为系统音量设置增加了独立的「闹钟与计时器」音量选项（设置 → 声音与触感）；
///   快捷指令的 `Set Volume` 动作也新增了该音量类别。这是**系统设置与快捷指令层面**的能力。
/// - Apple **未向第三方 App 提供公开 API** 直接修改该系统音量；
///   `AVAudioSession.outputVolume` 只是系统输出音量的只读状态，不是可写的系统音量接口。
/// - 普通本地通知（UserNotifications）是否受「闹钟与计时器」独立音量影响，目前没有实机证据，
///   不得宣称一定受其控制；AlarmKit 当前仍是 `verificationPending` 骨架（未实现）。
/// 因此 App 只做「说明 + 打开本 App 系统设置页」的引导，不提供无法生效的 App 内音量假开关，
/// 不调用私有 API，不模拟点击/自动执行系统快捷指令。
enum VolumeGuidance {

    /// 提供「闹钟与计时器」独立音量设置的最低系统主版本号（iOS 27）。
    static let alarmVolumeSettingsMinimumMajorVersion = 27

    /// 是否展示 iOS 27 独立音量说明：仅 iOS 27 及以上（手册 §6.3）。
    static func shouldShowGuidance(osMajorVersion: Int) -> Bool {
        osMajorVersion >= alarmVolumeSettingsMinimumMajorVersion
    }

    /// 本 App 能否通过公开 API 直接修改系统「闹钟与计时器」音量：否。
    /// （不编造 `setAlarmVolume()` 之类不存在的 API；不使用私有 API。）
    static let canProgrammaticallySetSystemAlarmVolume = false

    /// 是否允许 App 内提供直接调节系统音量的滑块：否（只能展示说明）。
    static let allowsInAppSystemVolumeSlider = false

    static let sectionTitle = "iOS 27 音量"
    static let guidanceTitle = "关于 iOS 27 的“闹钟与计时器”音量"

    /// 普通通知路径说明（用户可见引导；文字与手册 §6.3 推荐一致，并如实标注未验证）。
    static let notificationsPathNote =
        "iOS 27 支持单独设置“闹钟与计时器”音量。若希望闹钟级报时更响，请前往系统“设置 → 声音与触感 → 闹钟与计时器”调整。当前本 App 使用普通通知（UserNotifications）报时，声音走通知/提醒音量通道；它是否会跟随“闹钟与计时器”独立音量，需在 iOS 27 真机验证，验证前不作承诺。"

    /// AlarmKit 路径说明（未实现时如实标注，与普通通知路径分开说明）。
    static let alarmKitPathNote =
        "闹钟级报时（AlarmKit）当前尚未实现，选择后仍按普通通知执行；实现后其音量是否跟随“闹钟与计时器”独立音量，同样需要真机对比验证。"

    /// 快捷指令引导（仅文字说明：不在 App 内执行、不自动创建自动化）。
    static let shortcutsNote =
        "提示：iOS 27 的“快捷指令 → 设置音量（Set Volume）”动作支持“闹钟与计时器”等音量类别。本 App 不会在后台执行快捷指令、也不会自动创建个人自动化；如需使用请由你在快捷指令 App 中手动运行。"

    static let settingsEntryTitle = "打开本 App 的系统设置"
    static let settingsEntryNote =
        "仅打开本 App 的系统设置页；系统未提供直达“声音与触感”子页面的公开入口，请从“设置 → 声音与触感”手动进入。"

    /// 供诊断日志使用的单行摘要（如实记录能力边界，不宣称控制音量）。
    static var diagnosticSummary: String {
        "iOS 27 音量边界：系统“闹钟与计时器”独立音量无第三方公开 API 可写（App 内调音量=false）；普通通知路径与 AlarmKit 路径的真机音量行为均待验证。"
    }
}
