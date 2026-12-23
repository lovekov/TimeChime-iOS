import Foundation

/// 声音文件命名空间（手册 §6.1：试听临时文件、已预约测试通知音频、正式报时音频互不混用）。
enum SoundNamespace: String, CaseIterable {
    /// 正式报时条目音频：`chime-<itemId>-<hash>.wav`（提前提示音 `chime-ding-prelude.wav` 亦属此命名空间）。
    case chime = "chime-"
    /// 已预约测试通知音频：`test-<hash>.wav`。
    case test = "test-"
    /// 试听临时文件：`preview-<hash>.wav`（永不提交给系统通知）。
    case preview = "preview-"
}

/// 声音文件名生成与解析：
/// 文件名带内容哈希（手册 §6.6 版本化），新一轮渲染产生不同内容时写入新文件，
/// 不会覆盖仍被旧通知引用的文件；旧文件在对账移除旧请求后才由生命周期清理删除。
enum SoundNaming {

    /// 旧版本测试文件名（仅用于兼容识别与清理）。
    static let legacyTestFileName = "test-chime.wav"
    /// 提前提示音固定文件名（内容固定为叮咚音，每次重排重建）。
    static let preludeFileName = "chime-ding-prelude.wav"

    /// FNV-1a 64-bit 内容哈希（包含采样率），取 8 位十六进制。
    static func contentHash(samples: [Int16], sampleRate: Int) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        func mix(_ byte: UInt64) {
            hash ^= byte
            hash = hash &* 0x100000001b3
        }
        var sr = UInt32(truncatingIfNeeded: sampleRate)
        for _ in 0..<4 {
            mix(UInt64(sr & 0xFF))
            sr >>= 8
        }
        for s in samples {
            let u = UInt16(bitPattern: s)
            mix(UInt64(u & 0xFF))
            mix(UInt64(u >> 8))
        }
        let hex = String(format: "%016llx", hash)
        return String(hex.suffix(8))
    }

    static func chimeFileName(itemId: Int64, samples: [Int16], sampleRate: Int) -> String {
        "chime-\(itemId)-\(contentHash(samples: samples, sampleRate: sampleRate)).wav"
    }

    static func testFileName(samples: [Int16], sampleRate: Int) -> String {
        "test-\(contentHash(samples: samples, sampleRate: sampleRate)).wav"
    }

    static func previewFileName(samples: [Int16], sampleRate: Int) -> String {
        "preview-\(contentHash(samples: samples, sampleRate: sampleRate)).wav"
    }

    /// 解析文件名所属命名空间；非本应用生成的文件返回 nil。
    static func namespace(of fileName: String) -> SoundNamespace? {
        let name = fileName.lowercased()
        if name == legacyTestFileName { return .test }
        guard name.hasSuffix(".wav") else { return nil }
        for ns in SoundNamespace.allCases where name.hasPrefix(ns.rawValue) {
            return ns
        }
        return nil
    }

    static func isOwnedSoundFile(_ fileName: String) -> Bool {
        namespace(of: fileName) != nil
    }
}

/// 音频清理诊断报告（手册 §6.4：删除失败、文件不存在等必须记录诊断）。
struct SoundCleanupReport: Equatable {
    var removed: [String] = []
    /// 文件名 → 删除失败原因。
    var failed: [String: String] = [:]
    /// 被 pending/保留窗口内 delivered/计划/试听引用、但磁盘上不存在（或为空/损坏）的文件。
    var missingReferenced: [String] = []
}

/// 已送达通知的音频引用（文件名 + 系统送达时刻毫秒）。
struct DeliveredSoundRef: Equatable {
    var fileName: String
    var deliveredAtMillis: Int64
}

/// 系统通知音频引用快照（由 NotificationScheduler 从 pending/delivered 通知提取，纯数据可容器测试）。
struct NotificationSoundSnapshot: Equatable {
    /// pending（待触发）通知引用的音频文件名：未来仍会播放，永久保留。
    var pendingNames: [String]
    /// delivered（已送达）通知的音频引用 + 送达时刻：仅保留短期窗口，过期可回收音频。
    var deliveredRefs: [DeliveredSoundRef]
    /// pending 中无法确认音频引用的请求数。
    var unresolvedPendingCount: Int
    /// delivered 中无法确认音频引用的通知送达时刻（毫秒）。
    var unresolvedDeliveredAtMillis: [Int64]

    static let empty = NotificationSoundSnapshot(pendingNames: [], deliveredRefs: [],
                                                unresolvedPendingCount: 0, unresolvedDeliveredAtMillis: [])
}

/// 音频保留决策结果（手册复审 §3：音频文件保留集合与漏报审计证据解耦）。
struct SoundRetentionDecision: Equatable {
    /// 必须保留的文件名集合。
    var keep: Set<String>
    /// 是否允许执行删除：存在无法解析引用的 pending 或保留窗口内 delivered 时为 false（保守跳过）。
    var safeToClean: Bool
    /// 触发保守跳过的无法解析引用条数。
    var unresolvedCount: Int
}

/// 声音文件生命周期决策（纯逻辑，容器可测）：
/// 只删除本应用命名空间内、且不在音频保留集合中的文件。音频保留集合与漏报审计证据相互独立：
/// - pending 通知引用的音频**永远保留**（未来仍会播放）；
/// - delivered 通知引用的音频只在送达后**短期保留窗口**内保留，过期后可回收音频文件，
///   但绝不删除通知元数据（系统 delivered 列表继续供漏报审计使用）；
/// - 当前计划目标音频与正在试听的预览文件保留；
/// - 无法确认引用关系时保守跳过删除。
enum SoundLifecycle {

    /// delivered 通知引用的音频文件短期过渡保留窗口（24 小时）。
    /// 通知送达瞬间声音已播放完毕，音频仅保留一个短期窗口用于诊断与时钟偏差等边界情况；
    /// 超过窗口后音频可回收，漏报审计证据（通知元数据）不受任何影响。
    static let deliveredAudioRetentionMillis: Int64 = 24 * 60 * 60 * 1000

    /// 引用集合的并集：系统 pending 请求、保留窗口内的 delivered 通知、当前计划目标、正在试听的预览。
    static func referencedFiles(pendingSoundNames: [String],
                                deliveredSoundNames: [String],
                                planSoundNames: [String],
                                activePreviewNames: [String]) -> Set<String> {
        var refs = Set<String>()
        refs.formUnion(pendingSoundNames)
        refs.formUnion(deliveredSoundNames)
        refs.formUnion(planSoundNames)
        refs.formUnion(activePreviewNames)
        return refs
    }

    /// 保留窗口内的 delivered 音频名称：`now - deliveredAt ≤ retentionMillis`（未来时刻按保留处理，保守）。
    static func retainedDeliveredSoundNames(_ refs: [DeliveredSoundRef],
                                            nowMillis: Int64,
                                            retentionMillis: Int64 = SoundLifecycle.deliveredAudioRetentionMillis) -> [String] {
        refs.filter { nowMillis - $0.deliveredAtMillis <= retentionMillis }.map(\.fileName)
    }

    /// 音频保留决策（手册复审 §3.2）：
    /// - pending 引用的音频永远保留；
    /// - delivered 引用只在送达后短期窗口内保留（过期回收音频，不删通知证据）；
    /// - 当前计划目标与正在试听的预览保留；
    /// - 存在无法解析音频引用的 pending 或窗口内 delivered 时返回 `safeToClean = false`（不删任何文件）。
    static func retentionDecision(snapshot: NotificationSoundSnapshot,
                                  planSoundNames: Set<String>,
                                  activePreviewNames: Set<String>,
                                  nowMillis: Int64,
                                  retentionMillis: Int64 = SoundLifecycle.deliveredAudioRetentionMillis) -> SoundRetentionDecision {
        let unresolvedInWindow = snapshot.unresolvedDeliveredAtMillis
            .filter { nowMillis - $0 <= retentionMillis }.count
        let unresolved = snapshot.unresolvedPendingCount + unresolvedInWindow
        let keptDelivered = retainedDeliveredSoundNames(snapshot.deliveredRefs,
                                                        nowMillis: nowMillis,
                                                        retentionMillis: retentionMillis)
        let keep = referencedFiles(pendingSoundNames: snapshot.pendingNames,
                                   deliveredSoundNames: keptDelivered,
                                   planSoundNames: Array(planSoundNames),
                                   activePreviewNames: Array(activePreviewNames))
        return SoundRetentionDecision(keep: keep, safeToClean: unresolved == 0, unresolvedCount: unresolved)
    }

    /// 可删除文件：本应用命名空间内且未被引用的文件（结果按名称排序稳定，幂等）。
    static func deletableFiles(allFiles: [String], referenced: Set<String>) -> [String] {
        allFiles
            .filter { SoundNaming.isOwnedSoundFile($0) && !referenced.contains($0) }
            .sorted()
    }

    /// 被引用但磁盘上不存在（或不可用）的文件：属于必须诊断的异常（通知可能因此无声）。
    static func missingReferenced(existingValidFiles: [String], referenced: Set<String>) -> [String] {
        let existing = Set(existingValidFiles)
        return referenced
            .filter { SoundNaming.isOwnedSoundFile($0) && !existing.contains($0) }
            .sorted()
    }
}
