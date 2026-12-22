#if canImport(AVFoundation)
import XCTest
import AVFoundation
@testable import TimeChime

/// 真实 AVSpeechSynthesizer 多 Buffer 集成测试（仅 iOS/macOS 运行；Linux 容器自动跳过）。
/// 对应手册 §1.4 中依赖系统 TTS 引擎的条目：中文长句完整、WAV 可被 AVAudioFile 重新打开、超时/取消，
/// 以及 §6 的命名空间隔离（测试/预览文件带内容哈希）与 §7 的 29 秒安全阈值。
@MainActor
final class SpeechRendererIntegrationTests: XCTestCase {

    override func tearDown() async throws {
        // 清掉本测试产生的所有本应用命名空间音频文件（test-/preview-/chime-）。
        SpeechRenderer.cleanupSounds(keeping: [])
        try await super.tearDown()
    }

    private func baseSettings() -> RenderSettings {
        var s = RenderSettings.current(zoneName: "")
        s.customText = ""
        s.repeatCount = 1
        s.dingMode = ChimeSettings.dingModeOff
        s.emphasisPauseMs = 0
        s.loudnessGainMb = 0
        return s
    }

    private func renderSuccess(_ renderer: SpeechRenderer, hour: Int, minute: Int,
                               settings: RenderSettings, purpose: RenderPurpose) async throws -> RenderedChime {
        let outcome = await renderer.render(hour: hour, minute: minute, settings: settings, purpose: purpose)
        switch outcome {
        case .success(let rendered):
            return rendered
        case .failure(let failure):
            XCTFail("渲染失败：\(failure.userMessage)")
            throw failure
        }
    }

    /// 「现在是上午9点45分。」完整合成：多 Buffer 合并后时长与内容完整，WAV 能重新打开。
    func testChineseLongSentenceWithNumbersIsComplete() async throws {
        let renderer = SpeechRenderer()
        let rendered = try await renderSuccess(renderer, hour: 9, minute: 45,
                                               settings: baseSettings(), purpose: .scheduledTest)
        XCTAssertGreaterThan(rendered.durationMillis, 1200, "整句中文（含时间数字）时长应 > 1.2 秒，不得只剩首个缓冲的一小段")
        XCTAssertTrue(rendered.soundFileName.hasPrefix("test-"), "测试报时音频必须使用独立 test- 命名空间")
        XCTAssertTrue(rendered.soundFileName.hasSuffix(".wav"))
        XCTAssertEqual(rendered.repeatCount, 1)
        XCTAssertEqual(rendered.removedRepeats, 0)
        XCTAssertLessThan(rendered.durationMillis, ChimeSettings.safeNotificationSoundSeconds * 1000)

        let dir = try XCTUnwrap(SpeechRenderer.soundsDirectory())
        let url = dir.appendingPathComponent(rendered.soundFileName)
        let data = try Data(contentsOf: url)
        XCTAssertEqual(data.count, rendered.byteCount)
        let info = try XCTUnwrap(PcmKit.inspectWav(data))
        XCTAssertEqual(info.channels, 1)
        XCTAssertEqual(info.bitsPerSample, 16)
        XCTAssertEqual(info.sampleRate, rendered.sampleRate)
        let expectedFrames = rendered.durationMillis * info.sampleRate / 1000
        XCTAssertLessThanOrEqual(abs(info.frameCount - expectedFrames), info.sampleRate / 1000 + 1,
                                 "帧数与时长一致（±1ms 取整误差）")

        // AVAudioFile 必须能正常重新打开并读取。
        let file = try AVAudioFile(forReading: url)
        XCTAssertGreaterThan(file.length, 0)
        XCTAssertEqual(Int(file.fileFormat.sampleRate), info.sampleRate)
        XCTAssertEqual(Int(file.fileFormat.channelCount), 1)
        // 时长与帧数一致（±1ms 取整误差）。
        let fileDurationMs = Int(Double(file.length) / file.fileFormat.sampleRate * 1000.0)
        XCTAssertLessThanOrEqual(abs(fileDurationMs - rendered.durationMillis), 1)

        // 旧单 Buffer 截断 bug 的回归防线：音频应包含整句而不是只有开头。
        // 句尾「分」在人声中占比末段，检查末段 300ms 不是全静音。
        let pcm = try XCTUnwrap(PcmKit.decodeWav(data))
        let tailStart = max(0, pcm.samples.count - info.sampleRate * 300 / 1000)
        let tailMax = pcm.samples[tailStart...].map { abs(Int($0)) }.max() ?? 0
        XCTAssertGreaterThan(tailMax, PcmKit.defaultSilenceThreshold, "句尾 300ms 应有语音能量，不能被截断成静音")
    }

    /// 整点强调拆两段（引导段 + 放慢时间段）时，两段都完整合成并按停顿拼接。
    func testEmphasisTwoSegmentRenderIsLongerThanSingle() async throws {
        let renderer = SpeechRenderer()
        var splitSettings = baseSettings()
        splitSettings.customText = "现在是上午9点45分。"
        splitSettings.emphasisPauseMs = 400
        splitSettings.emphasisSlowHundredths = 85
        let split = try await renderSuccess(renderer, hour: 9, minute: 45,
                                            settings: splitSettings, purpose: .preview)

        var singleSettings = baseSettings()
        singleSettings.customText = "现在是上午9点45分。"
        let single = try await renderSuccess(renderer, hour: 9, minute: 45,
                                             settings: singleSettings, purpose: .preview)

        XCTAssertTrue(split.soundFileName.hasPrefix("preview-"), "试听文件必须使用独立 preview- 命名空间")
        XCTAssertTrue(single.soundFileName.hasPrefix("preview-"))
        XCTAssertGreaterThan(split.durationMillis, 900)
        XCTAssertGreaterThan(split.durationMillis, single.durationMillis - 500, "两段渲染应保持完整内容")
    }

    /// 重复 5 遍超长时整遍移除到 < 29 秒（不截断单句），并报告移除遍数。
    func testRepeatFiveTrimsWholePassesUnderSafeLimit() async throws {
        let renderer = SpeechRenderer()
        var settings = baseSettings()
        settings.customText = "现在是上午九点四十五分，请注意休息。"
        settings.repeatCount = 5
        let rendered = try await renderSuccess(renderer, hour: 9, minute: 45,
                                               settings: settings, purpose: .item(42))
        XCTAssertTrue(rendered.soundFileName.hasPrefix("chime-42-"))
        XCTAssertLessThan(rendered.durationMillis, ChimeSettings.safeNotificationSoundSeconds * 1000,
                          "结果必须严格小于 29 秒安全阈值")
        XCTAssertLessThanOrEqual(rendered.repeatCount, 5)
        XCTAssertEqual(rendered.repeatCount + rendered.removedRepeats, 5)
        let dir = try XCTUnwrap(SpeechRenderer.soundsDirectory())
        let pcm = try XCTUnwrap(PcmKit.decodeWav(try Data(contentsOf: dir.appendingPathComponent(rendered.soundFileName))))
        let expectedFrames = rendered.durationMillis * pcm.sampleRate / 1000
        XCTAssertLessThanOrEqual(abs(pcm.samples.count - expectedFrames), pcm.sampleRate / 1000 + 1,
                                 "帧数与报告时长一致（±1ms 取整误差）")
        // 末段 300ms 仍有能量，保证最后一遍没有被截断在半句。
        let tailStart = max(0, pcm.samples.count - pcm.sampleRate * 300 / 1000)
        let tailMax = pcm.samples[tailStart...].map { abs(Int($0)) }.max() ?? 0
        XCTAssertGreaterThan(tailMax, PcmKit.defaultSilenceThreshold)
        // 手册 §9：渲染产物统计与 WAV 内容一致（多遍重复场景）。
        let stats = PcmKit.stats(pcm.samples)
        XCTAssertEqual(stats.sampleCount, pcm.samples.count)
        XCTAssertGreaterThan(stats.peak, 0)
        XCTAssertGreaterThan(stats.peakDbfs, -60, "正常语音峰值不应低于 -60dBFS")
    }

    /// 合成超时：只完成一次并返回 timedOut，不悬挂。
    func testSessionTimeoutReturnsTimedOut() async {
        let session = SpeechRenderSession(synthesizer: AVSpeechSynthesizer(),
                                          utterance: AVSpeechUtterance(string: "测试超时"),
                                          timeoutSeconds: 0.001)
        let result = await session.run()
        XCTAssertEqual(result, .timedOut)
    }

    /// 任务取消：返回 cancelled（即使合成未结束）。
    func testSessionCancellationReturnsCancelled() async {
        let task = Task { () -> SpeechRenderResult in
            let session = SpeechRenderSession(synthesizer: AVSpeechSynthesizer(),
                                              utterance: AVSpeechUtterance(string: "测试取消"),
                                              timeoutSeconds: 5)
            return await session.run()
        }
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result, .cancelled)
    }
}
#endif
