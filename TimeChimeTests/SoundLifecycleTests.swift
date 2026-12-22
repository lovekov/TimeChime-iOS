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

    func testDeliveredNotificationStillProtectsAudioUntilCleared() {
        // 已送达但用户还没清除的通知仍引用音频 → 不可删除。
        let delivered = ["chime-1-hz.wav", "test-h1.wav"]
        let all = ["chime-1-hz.wav", "test-h1.wav", "chime-1-old.wav"]
        let refs = SoundLifecycle.referencedFiles(pendingSoundNames: [], deliveredSoundNames: delivered,
                                                  planSoundNames: [], activePreviewNames: [])
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: all, referenced: refs), ["chime-1-old.wav"])
        // 清除已送达后不再受保护。
        let refsAfter = SoundLifecycle.referencedFiles(pendingSoundNames: [], deliveredSoundNames: [],
                                                       planSoundNames: [], activePreviewNames: [])
        XCTAssertEqual(SoundLifecycle.deletableFiles(allFiles: all, referenced: refsAfter),
                       ["chime-1-hz.wav", "chime-1-old.wav", "test-h1.wav"])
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
}
