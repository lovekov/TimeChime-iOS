import Foundation

// MARK: - 报时后台通道（手册 §10.1 / §10.4）

/// 报时后台通道模式（手册 §10.4 用户模式建议）。
///
/// 默认必须是普通通知：频繁报时若走 AlarmKit 会产生系统闹钟 UI 且可能突破
/// 静音/专注设置，打扰程度更高——不得未经用户明确选择就切换。
enum ChimeChannelMode: Int, CaseIterable, Equatable {
    /// 普通通知报时：本地通知播放预渲染声音，受通知权限、静音和专注设置影响。
    case normalNotification = 0
    /// 闹钟级报时：AlarmKit（iOS 26+），显示系统闹钟界面，可能突破静音或专注。
    case alarmLevel = 1

    var displayName: String {
        switch self {
        case .normalNotification: return "普通通知报时"
        case .alarmLevel: return "闹钟级报时（AlarmKit，iOS 26+）"
        }
    }
}

// MARK: - §10.2 技术验证清单

/// 真机验证状态：骨架阶段所有清单项固定「待真机验证」，
/// 任何交付物（README/测试报告/代码注释）不得标成已完成。
enum VerificationState: String {
    case pendingValidation = "待真机验证"
    case passed = "已验证"
    case failed = "验证失败"
}

/// 手册 §10.2 十二项 AlarmKit 技术验证清单条目。
struct AlarmKitVerificationItem: Equatable, Identifiable {
    let id: Int
    let title: String
    var state: VerificationState

    static func pending(id: Int, title: String) -> Self {
        AlarmKitVerificationItem(id: id, title: title, state: .pendingValidation)
    }
}

/// 手册 §10.2 全部十二项（骨架阶段逐项待真机验证；在具备 macOS/iOS 26 真机后
/// 按清单逐项实测并把状态改为 passed/failed，附证据）。
enum AlarmKitVerificationChecklist {
    static let items: [AlarmKitVerificationItem] = [
        .pending(id: 1, title: "当前 Xcode/SDK 是否具备 AlarmKit API"),
        .pending(id: 2, title: "正确配置 AlarmKit 使用说明和授权流程"),
        .pending(id: 3, title: "使用 AVSpeechSynthesizer 生成一段完整中文 WAV"),
        .pending(id: 4, title: "将声音保存到 AlarmKit 要求支持的位置/格式"),
        .pending(id: 5, title: "创建短延迟测试闹钟，验证锁屏播放自定义声音"),
        .pending(id: 6, title: "测试 App 被用户强制退出后的已提交闹钟"),
        .pending(id: 7, title: "测试设备重启后闹钟是否保留"),
        .pending(id: 8, title: "测试首次解锁前自定义声音文件能否被系统读取"),
        .pending(id: 9, title: "测试取消、修改和重新安排"),
        .pending(id: 10, title: "测试 maximumLimitReached 或等效系统容量错误"),
        .pending(id: 11, title: "测试 AlarmKit 授权撤销或拒绝"),
        .pending(id: 12, title: "记录系统展示、静音、专注模式和用户停止/稍后提醒的行为"),
    ]

    /// 是否全部通过：只有全绿才允许 resolveChannel 返回 .alarmKit（防跳步启用）。
    static var allValidated: Bool {
        items.allSatisfy { $0.state == .passed }
    }
}

// MARK: - AlarmKit 技术验证骨架

/// AlarmKit（iOS 26+）技术验证骨架（手册 §10：先技术验证，不整体替换通知调度）。
///
/// 设计目标（§10.1）：双通道——iOS 26+ 且用户明确选择「闹钟级报时」时使用 AlarmKit，
/// 其余一律 UserNotifications 本地通知；系统不支持时自动回退通知方案且不崩溃（§10.3.9）。
///
/// **当前状态：技术验证骨架（重要，勿删）。**
/// 无 macOS/Xcode/iOS 26 真机的环境下只能完成 API 形状、可用性守卫与失败分类；
/// §10.2 十二项验证全部处于「待真机验证」。在此之前：
/// - `schedule` 永远返回 `.failure(.verificationPending)`，绝不假装成功（§10.3.4）；
/// - `resolveChannel` 绝不返回 `.alarmKit`（即使运行系统 ≥ 26），自动回退通知方案；
/// - 使用预生成音频文件（§10.3.2），不假设触发时会运行 App 实时 TTS（§10.3.1），
///   App Intent 只处理系统支持的用户操作、不当后台 TTS 执行器（§10.3.3）；
/// - AlarmKit 授权与通知授权分开管理（§10.3.7），静音/专注行为与普通通知不同（§10.3.6）。
enum AlarmKitScheduler {

    /// 闹钟级报时所需的最低系统版本。
    static let minimumOSVersion = 26

    // MARK: 可用性

    /// 编译期 SDK 探测：当前编译 SDK 是否包含 AlarmKit 模块。
    /// Linux 容器 / Xcode 26 之前的 SDK 均 canImport 失败 → 所有 AlarmKit 操作明确报不可用。
    static var isSDKAvailable: Bool {
        #if canImport(AlarmKit)
        true
        #else
        false
        #endif
    }

    /// 运行时可用性（不抛错不崩溃，供 UI 与调度决策）。
    enum Availability: Equatable {
        /// 当前编译 SDK 无 AlarmKit 模块。
        case sdkUnavailable
        /// 运行系统低于 iOS 26。
        case osTooOld(minRequired: Int)
        /// SDK 与系统满足，但 §10.2 验证清单未在真机完成——按不可用回退处理。
        case verificationPending
        /// 真机验证全部通过且用户已授权（骨架阶段不会返回；真机验证完成后接入）。
        case ready
    }

    static func availability() -> Availability {
        guard isSDKAvailable else { return .sdkUnavailable }
        if #available(iOS 26.0, *) {
            // SDK/系统都满足，但 §10.2 十二项未验证前不得宣称可用。
            return .verificationPending
        }
        return .osTooOld(minRequired: minimumOSVersion)
    }

    // MARK: 预约描述与失败分类

    /// 闹钟级报时的预约描述：只携带**预渲染**的 WAV 文件名（§10.3.2），
    /// 不携带任何 TTS 执行器——触发时由系统直接播放音频（§10.3.1/§10.3.3）。
    struct Plan: Equatable {
        var itemId: Int64
        var hour: Int
        var minute: Int
        var daysMask: Int
        /// 预渲染 16-bit PCM WAV 文件名（Library/Sounds 下）。
        var soundFileName: String
        /// 提前响铃秒数（0 = 准点）。
        var leadSeconds: Int
    }

    /// 预约失败分类（§10.2.10：容量错误必须有独立分类且如实显示失败）。
    enum ScheduleError: Error, Equatable {
        case sdkUnavailable
        case osTooOld(minRequired: Int)
        /// AlarmKit 授权未授予或被撤销（与通知授权分开管理，§10.3.7/§10.2.11）。
        case notAuthorized
        /// maximumLimitReached 或等效系统容量错误（§10.2.10）。
        case capacityExceeded
        /// §10.2 验证清单未完成：骨架阶段一切预约返回此错误，不伪造成功。
        case verificationPending
        case internalError(String)
    }

    // MARK: API 形状（真机验证完成后在 canImport 分支接入真实实现）

    /// 提交一条闹钟级报时预约，返回系统闹钟标识。
    /// 骨架阶段：任何输入都返回明确失败（见文件头注释），由调用方回退通知方案并如实提示。
    static func schedule(_ plan: Plan) async -> Result<String, ScheduleError> {
        switch availability() {
        case .sdkUnavailable:
            return .failure(.sdkUnavailable)
        case .osTooOld(let minRequired):
            return .failure(.osTooOld(minRequired: minRequired))
        case .verificationPending, .ready:
            // 即便将来 ready，也必须先确认 allValidated（见 resolveChannel），此处保持拒绝。
            DiagLog.log("AlarmKit 预约被拒绝：§10.2 十二项验证未完成，按 §10.3.4 不显示成功（条目 \(plan.itemId)）")
            return .failure(.verificationPending)
        }
    }

    /// 取消单条系统闹钟（骨架阶段安全无操作；真机验证后接入）。
    static func cancel(systemAlarmId: String) async {
        DiagLog.log("AlarmKit 取消请求（骨架，无操作）：\(systemAlarmId)")
    }

    /// 批量取消（骨架阶段安全无操作；修改报时计划时须同步撤销 AlarmKit 归属的预约，§10.3.8）。
    static func cancelAll(systemAlarmIds: [String]) async {
        guard !systemAlarmIds.isEmpty else { return }
        DiagLog.log("AlarmKit 批量取消请求（骨架，无操作）：\(systemAlarmIds.count) 条")
    }

    /// 申请 AlarmKit 授权——**独立于通知授权**（§10.3.7），不依赖也不修改通知授权状态。
    /// 骨架阶段返回 false 并如实说明（真机验证 §10.2.2 后接入真实授权流程）。
    @discardableResult
    static func requestAuthorization() async -> Bool {
        DiagLog.log("AlarmKit 授权请求（骨架）：§10.2 第 2 项未验证，未发起真实授权")
        return false
    }

    // MARK: 双通道解析

    /// 通道解析结果。
    enum ResolvedChannel: Equatable {
        /// 用户选择普通通知，或闹钟级不可用回退后的通知方案。
        case notifications
        /// 闹钟级报时真正启用（要求：mode = alarmLevel + availability = .ready + 清单全过）。
        case alarmKit
        /// 用户选了闹钟级但当前不可用 → 自动回退通知方案（§10.3.9），携带用户可见原因。
        case notificationsFallback(reason: String)
    }

    /// 双通道解析（§10.1/§10.4）：纯函数、可容器测试。
    /// 任何不可用路径都回退普通通知方案，永不崩溃（§10.3.9）。
    static func resolveChannel(mode: ChimeChannelMode,
                               availability: Availability,
                               checklistValidated: Bool = AlarmKitVerificationChecklist.allValidated) -> ResolvedChannel {
        guard mode == .alarmLevel else { return .notifications }
        switch availability {
        case .ready:
            guard checklistValidated else {
                return .notificationsFallback(reason: "AlarmKit 真机验证清单未全部完成")
            }
            return .alarmKit
        case .verificationPending:
            return .notificationsFallback(reason: "AlarmKit 真机验证尚未完成（待 §10.2 十二项清单）")
        case .sdkUnavailable:
            return .notificationsFallback(reason: "当前编译环境不含 AlarmKit")
        case .osTooOld(let minRequired):
            return .notificationsFallback(reason: "系统版本低于 iOS \(minRequired)，不支持 AlarmKit")
        }
    }
}
