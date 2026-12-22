import XCTest
@testable import TimeChime

/// TTS 多 Buffer 收集器 / 完成门闸纯逻辑单测（Linux Swift 容器可跑）。
/// 对应手册 §1.4：多 Buffer 合并、结束标记、前置空包、格式不一致、超时/取消门闸、迟到回调。
final class SpeechBufferCollectorTests: XCTestCase {

    private let fmt16k = SpeechAudioFormat(sampleRate: 16000, channels: 1, bitsPerSample: 16)
    private let fmt8k = SpeechAudioFormat(sampleRate: 8000, channels: 1, bitsPerSample: 16)

    private func chunk(_ count: Int, value: Int16 = 100, format: SpeechAudioFormat? = nil) -> SpeechPcmChunk {
        SpeechPcmChunk(samples: [Int16](repeating: value, count: count), format: format ?? fmt16k)
    }

    // MARK: - 多 Buffer 合并

    func testMultiBufferConcatenationKeepsOrderAndDuration() {
        let c = SpeechBufferCollector()
        XCTAssertNil(c.append(chunk(1000, value: 100)))
        XCTAssertNil(c.append(chunk(2000, value: 200)))
        XCTAssertNil(c.append(chunk(1000, value: 300)))
        XCTAssertEqual(c.chunkCount, 3)
        XCTAssertEqual(c.totalFrames, 4000)

        let result = c.handleZeroFrameBuffer()
        guard case .completed(let sound) = result else {
            return XCTFail("三个数据缓冲 + 结束标记应合成完成，实际：\(String(describing: result))")
        }
        XCTAssertEqual(sound.samples.count, 4000)
        XCTAssertEqual(sound.sampleRate, 16000)
        // 顺序必须保持：前三段的值依次为 100 / 200 / 300。
        XCTAssertEqual(sound.samples[0], 100)
        XCTAssertEqual(sound.samples[999], 100)
        XCTAssertEqual(sound.samples[1000], 200)
        XCTAssertEqual(sound.samples[2999], 200)
        XCTAssertEqual(sound.samples[3000], 300)
        XCTAssertEqual(sound.samples[3999], 300)
        // 4000 采样 @16kHz = 250ms
        XCTAssertEqual(sound.durationMillis, 250)
    }

    func testEndMarkerIsNotWrittenIntoAudio() {
        let c = SpeechBufferCollector()
        XCTAssertNil(c.append(SpeechPcmChunk(samples: [1, 2, 3], format: fmt16k)))
        guard case .completed(let sound) = c.handleZeroFrameBuffer() else {
            return XCTFail("应在结束标记处完成")
        }
        XCTAssertEqual(sound.samples, [1, 2, 3], "结束标记（零帧缓冲）不得写入最终音频")
        XCTAssertTrue(c.isFinished)
    }

    // MARK: - 空 Buffer 语义

    func testLeadingEmptyBufferDoesNotEndEarly() {
        let c = SpeechBufferCollector()
        // 部分系统版本首个回调是仅带格式的零帧缓冲：忽略并继续等待。
        XCTAssertNil(c.handleZeroFrameBuffer(), "首个前置空包不应结束合成")
        XCTAssertFalse(c.isFinished)
        XCTAssertEqual(c.leadingEmptyCount, 1)

        XCTAssertNil(c.append(SpeechPcmChunk(samples: [5, 6, 7, 8], format: fmt16k)))
        guard case .completed(let sound) = c.handleZeroFrameBuffer() else {
            return XCTFail("数据后的零帧缓冲才是结束标记")
        }
        XCTAssertEqual(sound.samples, [5, 6, 7, 8])
    }

    func testEmptyDataChunkInMiddleIsIgnored() {
        let c = SpeechBufferCollector()
        XCTAssertNil(c.append(SpeechPcmChunk(samples: [10, 20], format: fmt16k)))
        // 非最终位置出现空数据块：不写入、不结束、不计数。
        XCTAssertNil(c.append(SpeechPcmChunk(samples: [], format: fmt16k)))
        XCTAssertEqual(c.chunkCount, 1)
        XCTAssertFalse(c.isFinished)
        XCTAssertNil(c.append(SpeechPcmChunk(samples: [30], format: fmt16k)))
        guard case .completed(let sound) = c.handleZeroFrameBuffer() else {
            return XCTFail("应继续收集后续数据直到结束标记")
        }
        XCTAssertEqual(sound.samples, [10, 20, 30])
    }

    func testConsecutiveEmptyBuffersWithoutAnyAudioFails() {
        let c = SpeechBufferCollector()
        XCTAssertNil(c.handleZeroFrameBuffer(), "第一个空包视为前置格式包")
        let result = c.handleZeroFrameBuffer()
        XCTAssertEqual(result, .failed("合成未产生任何音频数据"))
        XCTAssertTrue(c.isFinished)
    }

    func testFinishWithoutAnyAudioFails() {
        let c = SpeechBufferCollector()
        XCTAssertEqual(c.finish(), .failed("合成未产生任何音频数据"))
    }

    // MARK: - 格式一致性

    func testConsistentFormatMergesDirectly() {
        let c = SpeechBufferCollector()
        XCTAssertNil(c.append(chunk(160, format: fmt16k)))
        XCTAssertNil(c.append(chunk(80, format: fmt16k)))
        guard case .completed(let sound) = c.handleZeroFrameBuffer() else { return XCTFail() }
        XCTAssertEqual(sound.samples.count, 240)
        XCTAssertEqual(sound.sampleRate, 16000)
    }

    func testDifferentSampleRateIsResampledNotConcatenatedRaw() {
        let c = SpeechBufferCollector()
        XCTAssertNil(c.append(SpeechPcmChunk(samples: [Int16](repeating: 100, count: 160), format: fmt16k)))
        // 第二块 8kHz 80 采样 = 10ms，统一到 16kHz 后应为 160 采样，而不是把 80 采样直接拼接。
        XCTAssertNil(c.append(SpeechPcmChunk(samples: [Int16](repeating: 200, count: 80), format: fmt8k)))
        guard case .completed(let sound) = c.handleZeroFrameBuffer() else { return XCTFail() }
        XCTAssertEqual(sound.sampleRate, 16000, "统一到首个缓冲的采样率")
        XCTAssertEqual(sound.samples.count, 320, "80@8k 应转换为 160@16k")
        XCTAssertEqual(sound.durationMillis, 20) // 320/16000 = 20ms
    }

    func testInvalidFormatsFailExplicitly() {
        let badRate = SpeechAudioFormat(sampleRate: 0, channels: 1, bitsPerSample: 16)
        let badBits = SpeechAudioFormat(sampleRate: 16000, channels: 1, bitsPerSample: 8)
        let badChannels = SpeechAudioFormat(sampleRate: 16000, channels: 3, bitsPerSample: 16)
        let tooLow = SpeechAudioFormat(sampleRate: 100, channels: 1, bitsPerSample: 16)

        for fmt in [badRate, badBits, badChannels, tooLow] {
            let c = SpeechBufferCollector()
            let result = c.append(SpeechPcmChunk(samples: [1, 2, 3], format: fmt))
            guard case .failed = result else {
                return XCTFail("非法格式 \(fmt) 应明确失败，实际：\(String(describing: result))")
            }
            XCTAssertTrue(c.isFinished)
        }
    }

    // MARK: - 迟到回调与清理

    func testLateChunksAfterCompletionAreIgnored() {
        let c = SpeechBufferCollector()
        XCTAssertNil(c.append(chunk(10, value: 1)))
        guard case .completed(let sound) = c.handleZeroFrameBuffer() else { return XCTFail() }
        XCTAssertEqual(sound.samples.count, 10)

        // 完成后的迟到回调不得再写入。
        XCTAssertNil(c.append(chunk(100, value: 9)))
        XCTAssertNil(c.handleZeroFrameBuffer())
        XCTAssertEqual(c.totalFrames, 10)
        XCTAssertEqual(c.chunkCount, 1)
    }

    func testDiscardClearsCollectedAudioAndBlocksLateChunks() {
        let c = SpeechBufferCollector()
        XCTAssertNil(c.append(chunk(50)))
        c.discard()
        XCTAssertTrue(c.isFinished)
        XCTAssertEqual(c.totalFrames, 0)
        XCTAssertNil(c.append(chunk(50)))
        XCTAssertEqual(c.totalFrames, 0)
        XCTAssertNil(c.collectedSound)
    }

    // MARK: - 一次性完成门闸（超时/成功/取消竞争）

    func testCompletionGateOnlyCompletesOnce() {
        let gate = SpeechCompletionGate()
        XCTAssertFalse(gate.isCompleted)
        XCTAssertTrue(gate.tryComplete(), "首次完成成功")
        XCTAssertTrue(gate.isCompleted)
        XCTAssertFalse(gate.tryComplete(), "第二次必须被拒绝")
        XCTAssertFalse(gate.tryComplete())
    }

    func testCompletionGateConcurrentRaceHasSingleWinner() {
        let gate = SpeechCompletionGate()
        let lock = NSLock()
        var wins = 0
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            if gate.tryComplete() {
                lock.lock()
                wins += 1
                lock.unlock()
            }
        }
        XCTAssertEqual(wins, 1, "并发竞争下只有一次完成能胜出")
    }

    // MARK: - 四态结果区分

    func testResultStatesAreDistinct() {
        let completed = SpeechRenderResult.completed(PcmSound(samples: [1], sampleRate: 16000))
        let failed = SpeechRenderResult.failed("x")
        let timedOut = SpeechRenderResult.timedOut
        let cancelled = SpeechRenderResult.cancelled
        XCTAssertNotEqual(completed, failed)
        XCTAssertNotEqual(failed, timedOut)
        XCTAssertNotEqual(timedOut, cancelled)
        XCTAssertNotEqual(completed, timedOut)
    }
}
