import XCTest
@testable import TimeChime

/// 声音文件命名空间 / 版本化文件名 / 引用保护清理单测（手册 §6）。
final class SoundLifecycleTests: XCTestCase {

    private let pcmA: [Int16] = [100, 200, 300, -400, 500]
    private let pcmB: [Int16] = [100, 200, 300, -400, 501]

    // MARK: - 命名与哈希

    func testContentHashStableAndSensitive() {
        let h1 = SoundNaming.contentHash(samples: pcmA, sampleRate: 22050)
        let h2 = SoundNaming.contentHash(samples: pcmA, sampleRate: 22050)
        XCTAssertEqual(h1, h2, "同内容同采样率哈希必须稳定")
        XCTAssertEqual(h1.count, 8)
        XCTAssertEqual(h1, h1.lowercased())
        XCTAssertNotEqual(h1, SoundNaming.contentHash(samples: pcmB, sampleRate: 22050), "内容变化哈希必须变化")
        XCTAssertNotEqual(h1, SoundNaming.contentHash(samples: pcmA, sampleRate: 16000), "采样率变化哈希必须变化")
    }

    func testNamespacesAreSeparatedAndVersioned() {
        let chime = SoundNaming.chimeFileName(itemId: 7, samples: pcmA, sampleRate: 22050)
        let test = SoundNaming.testFileName(samples: pcmA, sampleRate: 22050)
        let preview = SoundNaming.previewFileName(samples: pcmA, sampleRate: 22050)
        XCTAssertTrue(chime.hasPrefix("chime-7-"))
        XCTAssertTrue(chime.hasSuffix(".wav"))
        XCTAssertTrue(test.hasPrefix("test-"))
        XCTAssertTrue(preview.hasPrefix("preview-"))
        XCTAssertNotEqual(chime, test)
        XCTAssertNotEqual(test, preview)
        XCTAssertEqual(SoundNaming.namespace(of: chime), .chime)
        XCTAssertEqual(SoundNaming.namespace(of: test), .test)
        XCTAssertEqual(SoundNaming.namespace(of: preview), .preview)
        // 同名条目内容变化 → 文件名变化（版本化，不覆盖旧通知引用的文件）。
        let chimeV2 = SoundNaming.chimeFileName(itemId: 7, samples: pcmB, sampleRate: 22050)
        XCTAssertNotEqual(chime, chimeV2)
        // 提前提示音与旧测试文件兼容识别。
        XCTAssertEqual(SoundNaming.namespace(of: SoundNaming.preludeFileName), .chime)
        XCTAssertEqual(SoundNaming.namespace(of: "test-chime.wav"), .test)
        // 非本应用文件不受管理。
        XCTAssertNil(SoundNaming.namespace(of: "other.wav"))
        XCTAssertNil(SoundNaming.namespace(of: "chime2.wav"))
        XCTAssertNil(SoundNaming.namespace(of: "chime-1.txt"))
        XCTAssertFalse(SoundNaming.isOwnedSoundFile("notification.wav"))
    }

    // MARK: - 清理决策

    func testReferencedFilesUnion() {
        let refs = SoundLifecycle.referencedFiles(
            pendingSoundNames: ["test-a.wav"],
            deliveredSoundNames: ["chime-1-h2.wav"],
            planSoundNames: ["chime-1-h3.wav", SoundNaming.preludeFileName],
            activePreviewNames: ["preview-p1.wav"])
        XCTAssertEqual(refs, ["test-a.wav", "chime-1-h2.wav", "chime-1-h3.wav",
                              SoundNaming.preludeFileName, "preview-p1.wav"])
    }

    func testDeletableFilesOnlyDeletesUnreferencedOwnedFiles() {
        let all = ["chime-1-old.wav", "chime-1-new.wav", "test-old.wav", "test-keep.wav",
                   "preview-x.wav", "preview-keep.wav", "foreign.wav", "notes.txt", "test-chime.wav"]
        let referenced: Set<String> = ["chime-1-new.wav", "test-keep.wav", "preview-keep.wav"]
        let deletable = SoundLifecycle.deletableFiles(allFiles: all, referenced: referenced)
        XCTAssertEqual(deletable, ["chime-1-old.wav", "preview-x.wav", "test-chime.wav", "test-old.wav"])
        XCTAssertFalse(deletable.contains("foreign.wav"), "不得删除非本应用文件")
        XCTAssertFalse(deletable.contains("notes.txt"))
    }

    func testMissingReferencedFilesDetected() {
        let existingValid = ["chime-1-h1.wav", "test-keep.wav"]
        let referenced: Set<String> = ["chime-1-h1.wav", "test-keep.wav", "test-missing.wav", "foreign.wav"]
        XCTAssertEqual(SoundLifecycle.missingReferenced(existingValidFiles: existingValid, referenced: referenced),
                       ["test-missing.wav"], "仅本应用命名空间的被引用缺失文件需诊断，不误报外部文件")
    }

    // MARK: - §6 生命周期典型场景模拟

    func testScheduledTestAudioSurvivesOtherSettingsChangesAndIsCleanedAfterCancel() {
        // 1. 预约测试：pending 引用 test-h1.wav，正式计划引用 chime-1-hx.wav。
        let testFile = "test-h1.wav"
        var pending: Set<String> = [testFile, "chime-1-hx.wav"]
        var plan: Set<String> = ["chime-1-hx.wav"]
        let all1 = [testFile, "chime-1-hx.wav", "test-old.wav", "preview-p.wav"]
        var refs = SoundLifecycle.referencedFiles(pendingSoundNames: Array(pending),
                                                  deliveredSoundNames: [], planSoundNames: Array(plan),
                                                  activePreviewNames: [])
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: all1, referenced: refs),
                       ["preview-p.wav", "test-old.wav"])
        XCTAssertTrue(SoundLifecycle.deletableFiles(allFiles: all1, referenced: refs).contains(testFile) == false,
                      "已预约测试通知的音频不得被提前删除")

        // 2. 用户修改其他设置（正式计划换了新音频），测试预约仍 pending：测试音频仍存在。
        plan = ["chime-1-hy.wav"]
        pending = [testFile, "chime-1-hy.wav"]
        let all2 = [testFile, "chime-1-hx.wav", "chime-1-hy.wav"]
        refs = SoundLifecycle.referencedFiles(pendingSoundNames: Array(pending), deliveredSoundNames: [],
                                              planSoundNames: Array(plan), activePreviewNames: [])
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: all2, referenced: refs), ["chime-1-hx.wav"],
                       "测试音频仍被 pending 引用必须保留；旧正式音频不再被引用可删除")

        // 3. 取消测试预约：pending 只剩正式计划 → 测试音频可清理。
        pending = ["chime-1-hy.wav"]
        refs = SoundLifecycle.referencedFiles(pendingSoundNames: Array(pending), deliveredSoundNames: [],
                                              planSoundNames: Array(plan), activePreviewNames: [])
        XCTAssertTrue(SoundLifecycle.deletableFiles(allFiles: all2, referenced: refs).contains(testFile),
                      "测试通知取消后对应音频才允许清理")
    }

    func testDeliveredNotificationProtectsAudioOnlyWithinRetentionWindow() {
        // 已送达通知：短期保留窗口内音频受保护；超过窗口音频可回收（通知元数据不删，审计证据不受影响）。
        let now: Int64 = 100 * hourMs
        let fresh = DeliveredSoundRef(fileName: "chime-1-hz.wav", deliveredAtMillis: now - hourMs)
        let stale = DeliveredSoundRef(fileName: "test-h1.wav",
                                      deliveredAtMillis: now - SoundLifecycle.deliveredAudioRetentionMillis - hourMs)
        let decision = SoundLifecycle.retentionDecision(snapshot: snapshot(delivered: [fresh, stale]),
                                                        planSoundNames: [], activePreviewNames: [], nowMillis: now)
        let all = ["chime-1-hz.wav", "test-h1.wav", "chime-1-old.wav"]
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: all, referenced: decision.keep),
                       ["chime-1-old.wav", "test-h1.wav"])
    }

    func testActivePreviewIsProtectedUntilPlaybackEnds() {
        let all = ["preview-abc.wav", "preview-def.wav"]
        let playing: Set<String> = ["preview-abc.wav"]
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: all, referenced: playing), ["preview-def.wav"])
        // 播放结束释放后，下次清理可回收。
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: all, referenced: []), ["preview-abc.wav", "preview-def.wav"])
    }

    func testRegenerateSameItemDoesNotOverwriteOldReferencedFile() {
        // 旧通知仍引用旧内容版本的音频，重新渲染得到新哈希文件名，两者并存；
        // 对账移除旧请求后，旧文件才成为待清理对象。
        let oldName = SoundNaming.chimeFileName(itemId: 1, samples: pcmA, sampleRate: 22050)
        let newName = SoundNaming.chimeFileName(itemId: 1, samples: pcmB, sampleRate: 22050)
        XCTAssertNotEqual(oldName, newName)
        var refs = SoundLifecycle.referencedFiles(pendingSoundNames: [oldName], deliveredSoundNames: [],
                                                  planSoundNames: [newName], activePreviewNames: [])
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: [oldName, newName], referenced: refs), [],
                       "旧通知仍引用旧文件时新旧文件都必须保留")
        // 对账完成：旧请求被移除，新请求引用新文件。
        refs = SoundLifecycle.referencedFiles(pendingSoundNames: [newName], deliveredSoundNames: [],
                                              planSoundNames: [newName], activePreviewNames: [])
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: [oldName, newName], referenced: refs), [oldName])
    }

    // MARK: - 复审 §3：音频保留集合与漏报审计证据解耦

    private let hourMs: Int64 = 3_600_000

    private func snapshot(pending: [String] = [],
                          delivered: [DeliveredSoundRef] = [],
                          unresolvedPending: Int = 0,
                          unresolvedDeliveredAt: [Int64] = []) -> NotificationSoundSnapshot {
        NotificationSoundSnapshot(pendingNames: pending, deliveredRefs: delivered,
                                  unresolvedPendingCount: unresolvedPending,
                                  unresolvedDeliveredAtMillis: unresolvedDeliveredAt)
    }

    func testPendingReferencedAudioNeverCleanedEvenLongAfterRetentionWindow() {
        // pending 通知未来仍可能播放：无论多久以后清理都必须保留其音频（不可按 delivered 窗口过期）。
        let now: Int64 = 10 * 24 * hourMs
        let snap = snapshot(pending: ["chime-1-hp.wav", SoundNaming.preludeFileName])
        let d = SoundLifecycle.retentionDecision(snapshot: snap, planSoundNames: [],
                                                 activePreviewNames: [], nowMillis: now)
        XCTAssertTrue(d.safeToClean)
        XCTAssertTrue(d.keep.contains("chime-1-hp.wav"))
        XCTAssertTrue(d.keep.contains(SoundNaming.preludeFileName))
        let all = ["chime-1-hp.wav", SoundNaming.preludeFileName, "chime-1-old.wav"]
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: all, referenced: d.keep), ["chime-1-old.wav"])
    }

    func testDeliveredAudioRetainedOnlyWithinWindow() {
        let now: Int64 = 1_000 * hourMs
        let fresh = DeliveredSoundRef(fileName: "chime-1-fresh.wav", deliveredAtMillis: now - hourMs)
        let stale = DeliveredSoundRef(fileName: "chime-1-stale.wav",
                                      deliveredAtMillis: now - SoundLifecycle.deliveredAudioRetentionMillis - 1)
        let d = SoundLifecycle.retentionDecision(snapshot: snapshot(delivered: [fresh, stale]),
                                                 planSoundNames: [], activePreviewNames: [], nowMillis: now)
        XCTAssertTrue(d.keep.contains("chime-1-fresh.wav"), "保留窗口内 delivered 音频保留")
        XCTAssertFalse(d.keep.contains("chime-1-stale.wav"), "超过保留窗口的 delivered 音频可回收")
        let all = ["chime-1-fresh.wav", "chime-1-stale.wav"]
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: all, referenced: d.keep), ["chime-1-stale.wav"])
    }

    func testDeliveredAudioRetentionWindowBoundaryAndConfigurability() {
        let now: Int64 = 5_000 * hourMs
        let onBoundary = DeliveredSoundRef(fileName: "chime-1-edge.wav",
                                           deliveredAtMillis: now - SoundLifecycle.deliveredAudioRetentionMillis)
        let snap = snapshot(delivered: [onBoundary])
        let d = SoundLifecycle.retentionDecision(snapshot: snap, planSoundNames: [],
                                                 activePreviewNames: [], nowMillis: now)
        XCTAssertTrue(d.keep.contains("chime-1-edge.wav"), "恰好在窗口边界（含）仍保留")
        // 保留期是命名常量，可按调用方覆盖（如未来调整策略）。
        let custom = SoundLifecycle.retentionDecision(snapshot: snap, planSoundNames: [],
                                                      activePreviewNames: [], nowMillis: now,
                                                      retentionMillis: 60_000)
        XCTAssertFalse(custom.keep.contains("chime-1-edge.wav"))
        // 未来送达时刻（时钟偏差）按保留处理，保守不删。
        let future = DeliveredSoundRef(fileName: "chime-1-clock.wav", deliveredAtMillis: now + hourMs)
        let df = SoundLifecycle.retentionDecision(snapshot: snapshot(delivered: [future]),
                                                  planSoundNames: [], activePreviewNames: [], nowMillis: now)
        XCTAssertTrue(df.keep.contains("chime-1-clock.wav"))
    }

    func testDeliveredAuditEvidenceSurvivesAudioExpiry() {
        // 音频文件过期可删，但漏报审计证据（系统 delivered 通知元数据）仍完整可用：
        // 音频清理只操作 Library/Sounds 文件，从不调用 removeDeliveredNotifications / 删除通知。
        let now: Int64 = 50 * hourMs
        let expected: Int64 = 10 * hourMs
        let deliveredAt = expected + 2_000
        let decision = SoundLifecycle.retentionDecision(
            snapshot: snapshot(delivered: [DeliveredSoundRef(fileName: "chime-1-h.wav", deliveredAtMillis: deliveredAt)]),
            planSoundNames: [], activePreviewNames: [], nowMillis: now)
        XCTAssertFalse(decision.keep.contains("chime-1-h.wav"), "音频文件已过保留期可回收")
        let evidence = DeliveredChimeEvidence(identifier: "chime-main-1-daily", itemId: 1, kind: "main",
                                              deliveredAtMillis: deliveredAt)
        let outcome = MissedAuditor.audit(
            entry: MissedAuditEntry(itemId: 1, summary: "08:00", expectedFireMillis: expected,
                                    scheduleEvidence: nil, inQuietPeriod: false),
            nowMillis: expected + 5 * 60_000, delivered: [evidence])
        XCTAssertEqual(outcome.status, .delivered, "音频文件过期不影响漏报审计的送达证据")
    }

    func testActivePreviewProtectedByRetentionDecision() {
        let now: Int64 = 9_000 * hourMs
        let d = SoundLifecycle.retentionDecision(snapshot: snapshot(pending: ["chime-1-h.wav"]),
                                                 planSoundNames: [], activePreviewNames: ["preview-abc.wav"],
                                                 nowMillis: now)
        XCTAssertTrue(d.keep.contains("preview-abc.wav"), "正在试听的音频不得被清理")
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: ["preview-abc.wav", "preview-old.wav"],
                                                     referenced: d.keep), ["preview-old.wav"])
    }

    func testSharedAudioAcrossMultiplePendingRequestsSurvivesPartialCancel() {
        // 同一音频被多个 pending 通知引用：取消其中一个后仍被其他 pending 引用 → 不得删除；全部取消后才可回收。
        let shared = "chime-1-shared.wav"
        let now: Int64 = 3 * hourMs
        let before = SoundLifecycle.retentionDecision(snapshot: snapshot(pending: [shared, shared]),
                                                      planSoundNames: [], activePreviewNames: [], nowMillis: now)
        XCTAssertTrue(before.keep.contains(shared))
        let afterOneCancel = SoundLifecycle.retentionDecision(snapshot: snapshot(pending: [shared]),
                                                              planSoundNames: [], activePreviewNames: [], nowMillis: now)
        XCTAssertTrue(afterOneCancel.keep.contains(shared), "仍被其他 pending 引用不得删除")
        let afterAllCancel = SoundLifecycle.retentionDecision(snapshot: snapshot(pending: []),
                                                              planSoundNames: [], activePreviewNames: [], nowMillis: now)
        XCTAssertFalse(afterAllCancel.keep.contains(shared), "全部取消后无引用才可回收")
    }

    func testMissingFileDoesNotBreakDecisionAndCleanupIsIdempotent() {
        // 文件已不存在：决策不崩溃；删除只作用于现存文件；重复运行清理结果一致（幂等）。
        let now: Int64 = 4 * hourMs
        let snap = snapshot(delivered: [DeliveredSoundRef(fileName: "chime-1-gone.wav",
                                                          deliveredAtMillis: now - 100 * hourMs)])
        let d = SoundLifecycle.retentionDecision(snapshot: snap, planSoundNames: [],
                                                 activePreviewNames: [], nowMillis: now)
        XCTAssertTrue(d.safeToClean)
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: [], referenced: d.keep), [])
        // 保留集合里含已不存在的文件（chime-1-gone.wav）时，清理现存文件仍按引用关系决策、不崩溃。
        let keepWithMissing: Set<String> = ["chime-1-keep.wav", "chime-1-gone.wav"]
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: ["chime-1-keep.wav"], referenced: keepWithMissing), [])
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: ["chime-1-orphan.wav"], referenced: keepWithMissing),
                       ["chime-1-orphan.wav"])
        let allFiles = ["chime-1-a.wav", "chime-1-b.wav", "chime-1-c.wav"]
        let referenced: Set<String> = ["chime-1-b.wav"]
        let first = SoundLifecycle.deletableFiles(allFiles: allFiles, referenced: referenced)
        let second = SoundLifecycle.deletableFiles(allFiles: allFiles, referenced: referenced)
        XCTAssertEqual(first, second, "同一输入重复运行结果一致")
        XCTAssertEqual(first, ["chime-1-a.wav", "chime-1-c.wav"])
        let remaining = allFiles.filter { !first.contains($0) }
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: remaining, referenced: referenced), [],
                       "删除后再次运行不再产生删除项")
    }

    func testUnresolvedReferencesBlockDeletionConservatively() {
        let now: Int64 = 6 * hourMs
        // pending 无法解析引用 → 保守跳过删除。
        let pendingUnknown = SoundLifecycle.retentionDecision(snapshot: snapshot(unresolvedPending: 1),
                                                              planSoundNames: ["a"], activePreviewNames: [],
                                                              nowMillis: now)
        XCTAssertFalse(pendingUnknown.safeToClean)
        XCTAssertEqual(pendingUnknown.unresolvedCount, 1)
        // 保留窗口内 delivered 无法解析引用 → 保守跳过删除。
        let recentUnknown = SoundLifecycle.retentionDecision(
            snapshot: snapshot(unresolvedDeliveredAt: [now - hourMs]),
            planSoundNames: [], activePreviewNames: [], nowMillis: now)
        XCTAssertFalse(recentUnknown.safeToClean)
        // 超出保留窗口的无法解析 delivered 不阻塞（音频已可回收，通知元数据不受影响）。
        let oldUnknown = SoundLifecycle.retentionDecision(
            snapshot: snapshot(unresolvedDeliveredAt: [now - 100 * hourMs]),
            planSoundNames: [], activePreviewNames: [], nowMillis: now)
        XCTAssertTrue(oldUnknown.safeToClean)
        // 全部可解析 → 允许清理。
        let resolved = SoundLifecycle.retentionDecision(snapshot: snapshot(pending: ["chime-1-h.wav"]),
                                                        planSoundNames: [], activePreviewNames: [], nowMillis: now)
        XCTAssertTrue(resolved.safeToClean)
        XCTAssertEqual(resolved.unresolvedCount, 0)
    }

    func testFullAudioLifecyclePendingDeliveredRegenerateAndRestartCleanup() {
        // 手册 §6.2 全生命周期：生成→pending→delivered→改文本生成新音频→取消/删除→（模拟重启后）清理。
        let h: Int64 = hourMs
        let t0: Int64 = 10_000 * h
        let v1 = "chime-1-hash1.wav"
        let v2 = "chime-1-hash2.wav"
        let all = [v1, v2, "preview-abc.wav", "test-old.wav"]

        // 1) 生成音频并添加 pending 通知：v1 被 pending 引用 → 保留（此时 v2 尚未生成）。
        var snap = snapshot(pending: [v1])
        var d = SoundLifecycle.retentionDecision(snapshot: snap, planSoundNames: [v1],
                                                 activePreviewNames: [], nowMillis: t0)
        let allStep1 = [v1, "preview-abc.wav", "test-old.wav"]
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: allStep1, referenced: d.keep),
                       ["preview-abc.wav", "test-old.wav"])

        // 2) 触发并变为 delivered（t0 送达）→ 仍在保留窗口内受保护。
        snap = snapshot(delivered: [DeliveredSoundRef(fileName: v1, deliveredAtMillis: t0)])
        d = SoundLifecycle.retentionDecision(snapshot: snap, planSoundNames: [], activePreviewNames: [],
                                             nowMillis: t0 + 60_000)
        XCTAssertTrue(d.keep.contains(v1))

        // 3) 用户改语速/文本：生成新音频 v2，新 pending 引用 v2；v1 仍在窗口内。
        snap = snapshot(pending: [v2], delivered: [DeliveredSoundRef(fileName: v1, deliveredAtMillis: t0)])
        d = SoundLifecycle.retentionDecision(snapshot: snap, planSoundNames: [v2], activePreviewNames: [],
                                             nowMillis: t0 + 2 * h)
        XCTAssertTrue(d.keep.contains(v1))
        XCTAssertTrue(d.keep.contains(v2))

        // 4) 应用重启后再次清理（now 推进到 25h 后）：v1 超窗可回收，pending 的 v2 与计划目标保留。
        d = SoundLifecycle.retentionDecision(snapshot: snap, planSoundNames: [v2], activePreviewNames: [],
                                             nowMillis: t0 + 25 * h)
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: all, referenced: d.keep),
                       [v1, "preview-abc.wav", "test-old.wav"])

        // 5) 删除/取消计划：通知全部清除 → v2 亦可回收（仅剩预览与旧测试文件待清）。
        d = SoundLifecycle.retentionDecision(snapshot: snapshot(), planSoundNames: [], activePreviewNames: [],
                                             nowMillis: t0 + 26 * h)
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: all, referenced: d.keep),
                       [v1, v2, "preview-abc.wav", "test-old.wav"])
    }
}
