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
    /// 被 pending/delivered/计划引用、但磁盘上不存在（或为空/损坏）的文件。
    var missingReferenced: [String] = []
}

/// 声音文件生命周期决策（纯逻辑，容器可测）：
/// 只删除本应用命名空间内、且不再被任何 pending/delivered 请求、当前计划或正在试听的预览引用的文件。
enum SoundLifecycle {

    /// 引用集合的并集：系统 pending 请求、系统 delivered 通知、当前计划目标、正在试听的预览。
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

    /// 可删除文件：本应用命名空间内且未被引用的文件（结果按名称排序稳定）。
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
