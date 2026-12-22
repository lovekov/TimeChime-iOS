import Foundation

/// 通知预约失败分类（对应手册 §4.2：授权 / 声音文件 / 标识冲突 / 系统容量 / 未知）。
enum ScheduleFailureKind: String, Equatable {
    case notAuthorized
    case soundFileMissing
    /// 单遍完整语音已超过通知音频安全阈值（29 秒），拒绝生成截断音频（手册 §7）。
    case soundTooLong
    case identifierConflict
    case capacityLimit
    case unknown

    var displayName: String {
        switch self {
        case .notAuthorized: return "通知权限不足"
        case .soundFileMissing: return "声音文件缺失或语音渲染失败"
        case .soundTooLong: return "语音超过通知音频时长安全上限"
        case .identifierConflict: return "通知标识冲突或旧请求未清除"
        case .capacityLimit: return "系统容量或资源限制"
        case .unknown: return "未知错误"
        }
    }
}

/// 单条预约失败记录。
struct ScheduleFailure: Equatable {
    var identifier: String
    var itemId: Int64?
    var kind: ScheduleFailureKind
    var detail: String
}

/// 一次调度对账的结果报告：成功/失败数量、失败原因、对账后系统 pending 数量。
struct ScheduleReport: Equatable {
    var desiredCount: Int
    var addedCount: Int
    var removedCount: Int
    var unchangedCount: Int
    var pendingAfter: Int
    var failures: [ScheduleFailure]

    var isFullyScheduled: Bool { failures.isEmpty }
    /// 当前已确认落在系统 pending 队列中的目标请求数。
    var scheduledCount: Int { addedCount + unchangedCount }
    /// 未能完整安排的报时条目（用于列表行/状态卡展示警告，不再显示为「已成功启用」）。
    var failedItemIds: Set<Int64> {
        Set(failures.compactMap { $0.itemId })
    }

    /// 给用户/诊断日志的摘要文案（必须如实反映部分失败，不能显示为全部成功）。
    func summaryText() -> String {
        if failures.isEmpty {
            return "已安排 \(scheduledCount) 项通知（待处理 \(pendingAfter) 条）"
        }
        let kinds = Set(failures.map { $0.kind.displayName }).sorted().joined(separator: "、")
        let first = failures.first.map { "；\($0.detail)" } ?? ""
        return "已安排 \(scheduledCount)/\(desiredCount) 项，失败 \(failures.count) 项（\(kinds)）\(first)"
    }
}

/// 通知系统后端抽象：真实实现为 `UNUserNotificationCenter`（iOS），测试用内存假实现。
protocol PendingNotificationBackend {
    /// 当前 App 归属的待处理通知：标识 → 指纹（旧版本无指纹的请求返回 `.legacy`，强制重建）。
    func existingFingerprints() async -> [String: RequestFingerprint]
    /// 从系统移除指定标识的待处理通知。
    func removePending(identifiers: [String]) async
    /// 添加一条通知请求；返回 nil 表示系统 API 接受，返回失败类型表示明确报错。
    func addRequest(_ request: PlannedChimeRequest) async -> ScheduleFailureKind?
    /// 当前全部待处理通知标识集合。
    func pendingIdentifiers() async -> Set<String>
    /// 当前全部待处理通知总数。
    func totalPendingCount() async -> Int
    /// 声音文件是否存在于系统通知可引用的位置（且非空）。
    func soundFileExists(_ fileName: String) -> Bool
}

/// 对账执行器：desired → 与 existing 差集 → 删除 stale/changed → 新增 missing/changed →
/// 以系统实际 pending 复核（识别「add 未报错但请求未保留」的容量/资源限制）。
final class NotificationReconciler {
    private let backend: PendingNotificationBackend

    init(backend: PendingNotificationBackend) {
        self.backend = backend
    }

    func reconcile(desired: [PlannedChimeRequest],
                   extraFailures: [ScheduleFailure] = []) async -> ScheduleReport {
        let existing = await backend.existingFingerprints()
        let plan = ChimeNotificationPlanner.reconcile(desired: desired, existing: existing)

        if !plan.toRemove.isEmpty {
            await backend.removePending(identifiers: plan.toRemove)
        }

        var failures = extraFailures
        var accepted: [PlannedChimeRequest] = []
        for req in plan.toAdd {
            if !backend.soundFileExists(req.soundFileName) {
                failures.append(ScheduleFailure(identifier: req.identifier, itemId: req.itemId,
                                                kind: .soundFileMissing,
                                                detail: "声音文件 \(req.soundFileName) 不存在或为空"))
                continue
            }
            if let kind = await backend.addRequest(req) {
                failures.append(ScheduleFailure(identifier: req.identifier, itemId: req.itemId,
                                                kind: kind,
                                                detail: "添加通知 \(req.identifier) 失败：\(kind.displayName)"))
                continue
            }
            accepted.append(req)
        }

        // 以系统实际 pending 状态复核：add() 没抛错不代表系统真的保留了请求。
        let pending = await backend.pendingIdentifiers()
        let totalPending = await backend.totalPendingCount()

        var addedCount = 0
        for req in accepted {
            if pending.contains(req.identifier) {
                addedCount += 1
            } else {
                failures.append(ScheduleFailure(identifier: req.identifier, itemId: req.itemId,
                                                kind: .capacityLimit,
                                                detail: "预约 \(req.identifier) 未被系统保留（可能已超过待处理通知容量）"))
            }
        }
        // stale 请求必须真的消失；仍存在则说明移除未生效（标识冲突/系统异常）。
        for id in plan.toRemove where pending.contains(id) {
            failures.append(ScheduleFailure(identifier: id,
                                            itemId: ChimeNotificationPlanner.itemId(from: id),
                                            kind: .identifierConflict,
                                            detail: "旧通知 \(id) 移除未生效"))
        }
        // unchanged 的请求应仍在 pending 中；缺失视为系统丢弃。
        var unchanged = 0
        for id in plan.unchanged {
            if pending.contains(id) {
                unchanged += 1
            } else {
                failures.append(ScheduleFailure(identifier: id,
                                                itemId: ChimeNotificationPlanner.itemId(from: id),
                                                kind: .capacityLimit,
                                                detail: "已有预约 \(id) 不在待处理队列中（可能被系统清除）"))
            }
        }

        return ScheduleReport(desiredCount: desired.count,
                              addedCount: addedCount,
                              removedCount: plan.toRemove.count,
                              unchangedCount: unchanged,
                              pendingAfter: totalPending,
                              failures: failures)
    }
}
