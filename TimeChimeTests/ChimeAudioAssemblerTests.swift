import XCTest
@testable import TimeChime

/// 通知音频组装 / 29 秒安全阈值 / 整遍移除单测（手册 §7）。
final class ChimeAudioAssemblerTests: XCTestCase {

    private let rate = 8000
    private let gapMs = PcmKit.repeatGapMs // 2000ms

    private func pass(seconds: Double) -> [Int16] {
        let count = Int(Double(rate) * seconds)
        // 每个采样值不同，便于校验内容没有被截断/错位。
        return (0..<count).map { Int16($0 % 30000) }
    }

    private func assertFailure(_ result: Result<AudioFitResult, AudioFitError>,
                               file: StaticString = #filePath, line: UInt = #line) -> AudioFitError? {
        switch result {
        case .success(let r):
            XCTFail("期望失败，实际成功（时长 \(r.durationMillis)ms）", file: file, line: line)
            return nil
        case .failure(let e):
            return e
        }
    }

    func testSingleRepeatDuration() {
        let single = pass(seconds: 5)
        guard case .success(let fit) = ChimeAudioAssembler.assemble(singlePass: single, sampleRate: rate,
                                                                     requestedRepeats: 1, gapMs: gapMs) else {
            return XCTFail("单遍 5s 应通过")
        }
        XCTAssertEqual(fit.keptRepeats, 1)
        XCTAssertEqual(fit.removedRepeats, 0)
        XCTAssertEqual(fit.durationMillis, 5000)
        XCTAssertEqual(fit.samples.count, single.count)
        XCTAssertEqual(fit.channelCount, 1)
        XCTAssertEqual(fit.sampleRate, rate)
        XCTAssertEqual(fit.wavByteCount, 44 + single.count * 2)
        XCTAssertEqual(fit.limitMillis, 29_000)
    }

    func testTwoAndFiveRepeatsDurations() {
        let single = pass(seconds: 5)
        // 2 遍：5+2+5 = 12s < 29s。
        guard case .success(let two) = ChimeAudioAssembler.assemble(singlePass: single, sampleRate: rate,
                                                                     requestedRepeats: 2, gapMs: gapMs) else {
            return XCTFail("2 遍应通过")
        }
        XCTAssertEqual(two.durationMillis, 12_000)
        XCTAssertEqual(two.keptRepeats, 2)
        XCTAssertEqual(two.removedRepeats, 0)
        XCTAssertEqual(two.samples, PcmKit.repeatWithGaps(single, times: 2, sampleRate: rate, gapMs: gapMs))

        // 5 遍原始时长 5*5+4*2 = 33s > 29s → 整遍移除 1 遍 → 4 遍 = 26s。
        guard case .success(let five) = ChimeAudioAssembler.assemble(singlePass: single, sampleRate: rate,
                                                                      requestedRepeats: 5, gapMs: gapMs) else {
            return XCTFail("5 遍应裁剪后通过")
        }
        XCTAssertEqual(five.requestedRepeats, 5)
        XCTAssertEqual(five.keptRepeats, 4)
        XCTAssertEqual(five.removedRepeats, 1)
        XCTAssertEqual(five.durationMillis, 26_000)
        XCTAssertLessThan(five.durationMillis, ChimeSettings.safeNotificationSoundSeconds * 1000)
        XCTAssertEqual(five.samples, PcmKit.repeatWithGaps(single, times: 4, sampleRate: rate, gapMs: gapMs),
                       "必须保持完整遍的拼接，不能裁切句子中间")
    }

    func testRemovesMultipleRepeatsUntilUnderSafeLimit() {
        let single = pass(seconds: 10)
        // 原始 5 遍：5*10+4*2=58s；4 遍=46s；3 遍=34s；2 遍=22s < 29s。
        guard case .success(let fit) = ChimeAudioAssembler.assemble(singlePass: single, sampleRate: rate,
                                                                     requestedRepeats: 5, gapMs: gapMs) else {
            return XCTFail("应移除多遍后通过")
        }
        XCTAssertEqual(fit.keptRepeats, 2)
        XCTAssertEqual(fit.removedRepeats, 3)
        XCTAssertEqual(fit.durationMillis, 22_000)
        XCTAssertEqual(fit.samples, PcmKit.repeatWithGaps(single, times: 2, sampleRate: rate, gapMs: gapMs))
        // 最后一遍完整保留到句尾。
        XCTAssertEqual(Array(fit.samples.suffix(single.count)), single)
        XCTAssertEqual(fit.samples.last, single.last)
    }

    func testExactlyBelowLimitBoundary() {
        // 单遍 5.5s：5 遍 = 35.5s，4 遍 = 4*5.5+3*2 = 28s < 29s。
        let single = pass(seconds: 5.5)
        guard case .success(let fit) = ChimeAudioAssembler.assemble(singlePass: single, sampleRate: rate,
                                                                     requestedRepeats: 5, gapMs: gapMs) else {
            return XCTFail("应通过")
        }
        XCTAssertEqual(fit.keptRepeats, 4)
        XCTAssertEqual(fit.durationMillis, 28_000)
        XCTAssertLessThan(fit.durationMillis, 29_000)

        // 严格小于 29s：恰好 29.000s 不通过，少 1 个采样（28.999875s → 28999ms）通过。
        let exact29 = [Int16](repeating: 100, count: rate * 29)
        guard let exactError = assertFailure(ChimeAudioAssembler.assemble(singlePass: exact29, sampleRate: rate,
                                                                           requestedRepeats: 1, gapMs: gapMs)) else {
            return
        }
        XCTAssertEqual(exactError, .singlePassTooLong(durationMillis: 29_000, limitMillis: 29_000))

        let justUnder = Array(exact29.dropLast())
        guard case .success(let under) = ChimeAudioAssembler.assemble(singlePass: justUnder, sampleRate: rate,
                                                                       requestedRepeats: 1, gapMs: gapMs) else {
            return XCTFail("28.999875s 应通过")
        }
        XCTAssertEqual(under.durationMillis, 28_999)
        XCTAssertLessThan(under.durationMillis, 29_000)
    }

    func testSinglePassTooLongReturnsExplicitError() {
        // 单遍 31s，无论重复几次都超限；只剩一遍仍超限 → 明确报错，绝不生成截断音频。
        let single = pass(seconds: 31)
        guard let error = assertFailure(ChimeAudioAssembler.assemble(singlePass: single, sampleRate: rate,
                                                                      requestedRepeats: 3, gapMs: gapMs)) else {
            return
        }
        XCTAssertEqual(error, .singlePassTooLong(durationMillis: 31_000, limitMillis: 29_000))
    }

    func testEmptyAndInvalidInputRejected() {
        guard case .failure(let e1) = ChimeAudioAssembler.assemble(singlePass: [], sampleRate: rate,
                                                                     requestedRepeats: 2, gapMs: gapMs),
              case .invalidInput = e1 else {
            return XCTFail("空语音应返回 invalidInput")
        }
        guard case .failure(let e2) = ChimeAudioAssembler.assemble(singlePass: [1, 2, 3], sampleRate: 0,
                                                                     requestedRepeats: 2, gapMs: gapMs),
              case .invalidInput = e2 else {
            return XCTFail("非法采样率应返回 invalidInput")
        }
    }

    func testRequestedZeroTreatedAsOne() {
        let single = pass(seconds: 2)
        guard case .success(let fit) = ChimeAudioAssembler.assemble(singlePass: single, sampleRate: rate,
                                                                     requestedRepeats: 0, gapMs: gapMs) else {
            return XCTFail("应通过")
        }
        XCTAssertEqual(fit.requestedRepeats, 1)
        XCTAssertEqual(fit.keptRepeats, 1)
        XCTAssertEqual(fit.durationMillis, 2000)
    }

    func testLastCompleteSentenceIsNeverCut() {
        // 单遍末尾放哨兵采样，验证任何裁剪都只整遍移除、不会切掉句尾。
        var single = [Int16](repeating: 500, count: rate * 12 - 1)
        single.append(12345)
        guard case .success(let fit) = ChimeAudioAssembler.assemble(singlePass: single, sampleRate: rate,
                                                                     requestedRepeats: 3, gapMs: gapMs) else {
            return XCTFail("应通过")
        }
        // 3 遍：3*12+2*2 = 40s > 29 → 2 遍：26s < 29。
        XCTAssertEqual(fit.keptRepeats, 2)
        XCTAssertEqual(Array(fit.samples.suffix(single.count)), single)
        XCTAssertEqual(fit.samples.last, 12345, "最后一句的句尾必须完整保留")
    }
}
