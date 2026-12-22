import Foundation

/// 通知授权层级（独立于 UserNotifications 的纯逻辑映射，Linux 容器可测）。
enum NotificationAuthLevel: String, Equatable {
    case notDetermined
    case denied
    case authorized
    case provisional
    case ephemeral
    case unknown
}

/// 从系统 notificationSettings 读取的关键能力快照（手册 §8：必须读取实际设置，而非只看授权状态）。
struct NotificationSettingsSnapshot: Equatable {
    var level: NotificationAuthLevel
    var soundEnabled: Bool
    var alertsEnabled: Bool
    var timeSensitiveEnabled: Bool
    /// 仅作记录：不假设本应用有 Critical Alerts 资格，也绝不据此宣称可突破静音/专注。
    var criticalEnabled: Bool

    static let unknown = NotificationSettingsSnapshot(level: .unknown, soundEnabled: false,
                                                      alertsEnabled: false, timeSensitiveEnabled: false,
                                                      criticalEnabled: false)
}

/// 评估后的能力等级（不允许把 provisional / 声音被关闭显示为完整声音报时授权）。
enum NotificationAuthCapability: String, Equatable {
    /// 已授权且通知声音开启。
    case fullSound
    /// 已授权但系统通知声音被关闭（会静默送达）。
    case soundDisabled
    /// 临时/安静授权：可能安静投递，不能宣称声音能力。
    case provisionalQuiet
    /// 已拒绝。
    case blocked
    /// 尚未询问（仅在用户明确启用时请求）。
    case notDetermined
    /// 无法确认。
    case unknown
}

/// 授权状态评估结果：驱动 UI 文案与是否允许/提示。
struct NotificationAuthAssessment: Equatable {
    var capability: NotificationAuthCapability
    var canSchedule: Bool
    /// 是否可以宣称「已获得完整声音报时授权」（provisional / 声音关闭时必须为 false）。
    var claimsFullSoundAuthorization: Bool
    var requiresSettingsEntry: Bool
    var shouldRequestPermission: Bool
    var title: String
    var message: String
    var warnings: [String]
}

/// 通知授权策略（手册 §8）：
/// 1. authorized / provisional / denied / notDetermined 分别处理；
/// 2. provisional 不得显示为完整声音报时授权，需提示可能安静投递、声音能力需系统设置确认；
/// 3. denied 提供前往系统设置入口；notDetermined 仅在用户明确启用时请求；
/// 4. timeSensitive 关闭/开启都不得解释为「一定能突破静音或专注模式」；
/// 5. Critical Alerts 需要 Apple 特殊 entitlement，不自行假设已获得。
enum NotificationAuthPolicy {

    static func assess(_ s: NotificationSettingsSnapshot) -> NotificationAuthAssessment {
        var warnings: [String] = []
        if !s.timeSensitiveEnabled {
            warnings.append("「时间敏感通知」未开启：专注模式下提醒可能延迟或静默。即使开启，也只代表系统允许及时提醒，不代表一定能突破专注或静音模式。")
        }

        switch s.level {
        case .authorized:
            if s.soundEnabled {
                return NotificationAuthAssessment(
                    capability: .fullSound,
                    canSchedule: true,
                    claimsFullSoundAuthorization: true,
                    requiresSettingsEntry: false,
                    shouldRequestPermission: false,
                    title: "通知权限正常",
                    message: "已允许通知与声音。报时由系统在到点播放提示音；音量、静音与专注模式行为遵循系统设置。",
                    warnings: warnings)
            }
            return NotificationAuthAssessment(
                capability: .soundDisabled,
                canSchedule: true,
                claimsFullSoundAuthorization: false,
                requiresSettingsEntry: true,
                shouldRequestPermission: false,
                title: "通知声音已被系统关闭",
                message: "已允许通知，但系统通知设置中的「声音」已关闭：报时可能只显示横幅而不播放声音，请到系统设置打开声音。",
                warnings: warnings)

        case .provisional:
            return NotificationAuthAssessment(
                capability: .provisionalQuiet,
                canSchedule: true,
                claimsFullSoundAuthorization: false,
                requiresSettingsEntry: true,
                shouldRequestPermission: false,
                title: "当前为临时通知授权（安静投递）",
                message: "临时授权下通知可能以安静方式投递、不播放声音；声音能力需到系统设置中确认并开启完整通知权限。",
                warnings: ["临时授权不等同于完整声音报时授权，请到系统设置确认通知与声音。"] + warnings)

        case .ephemeral:
            return NotificationAuthAssessment(
                capability: .provisionalQuiet,
                canSchedule: true,
                claimsFullSoundAuthorization: false,
                requiresSettingsEntry: false,
                shouldRequestPermission: false,
                title: "当前为临时会话授权",
                message: "临时授权下通知可能以安静方式投递，声音能力需按系统状态验证。",
                warnings: ["临时授权不等同于完整声音报时授权。"] + warnings)

        case .denied:
            return NotificationAuthAssessment(
                capability: .blocked,
                canSchedule: false,
                claimsFullSoundAuthorization: false,
                requiresSettingsEntry: true,
                shouldRequestPermission: false,
                title: "通知权限被关闭",
                message: "报时需要通知权限才能到点响铃。请到「设置 → 通知 → 准点报时」打开允许通知与声音。",
                warnings: [])

        case .notDetermined:
            return NotificationAuthAssessment(
                capability: .notDetermined,
                canSchedule: false,
                claimsFullSoundAuthorization: false,
                requiresSettingsEntry: false,
                shouldRequestPermission: true,
                title: "尚未开启通知权限",
                message: "开启后台报时需要通知权限（含声音）。点击下方按钮系统会询问一次；之后可在系统设置中调整。",
                warnings: [])

        case .unknown:
            return NotificationAuthAssessment(
                capability: .unknown,
                canSchedule: false,
                claimsFullSoundAuthorization: false,
                requiresSettingsEntry: false,
                shouldRequestPermission: false,
                title: "无法读取通知授权状态",
                message: "暂时无法确认通知权限状态，请稍后重试或到系统设置中检查。",
                warnings: [])
        }
    }
}
