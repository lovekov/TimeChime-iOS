import XCTest
@testable import TimeChime

/// PCM 统计（PcmKit.stats / statsSummary）单测（手册 §9：测量峰值/RMS/削波比例，不扩 DSP）。
final class PcmStatsTests: XCTestCase {

    // MARK: - 空与静音

    func testEmptyInputReturnsFloorStats() {
        let s = PcmKit.stats([])
        XCTAssertEqual(s.sampleCount, 0)
        XCTAssertEqual(s.peak, 0)
        XCTAssertEqual(s.peakDbfs, -120, accuracy: 1e-9)
        XCTAssertEqual(s.rmsDbfs, -120, accuracy: 1e-9)
        XCTAssertEqual(s.clippedSamples, 0)
        XCTAssertEqual(s.clippedRatio, 0, accuracy: 1e-9)
    }

    func testAllZeroSignalIsSilence() {
        let s = PcmKit.stats([Int16](repeating: 0, count: 100))
        XCTAssertEqual(s.sampleCount, 100)
        XCTAssertEqual(s.peak, 0)
        XCTAssertEqual(s.rmsDbfs, -120, accuracy: 1e-9)
        XCTAssertEqual(s.clippedSamples, 0)
    }

    // MARK: - 峰值与 RMS

    func testSquareWaveRmsEqualsPeak() {
        // 方波 ±10000：RMS == 峰值 == 10000。
        let samples: [Int16] = [10000, -10000, 10000, -10000, 10000, -10000, 10000, -10000]
        let s = PcmKit.stats(samples)
        XCTAssertEqual(s.sampleCount, 8)
        XCTAssertEqual(s.peak, 10000)
        XCTAssertEqual(s.rmsDbfs, s.peakDbfs, accuracy: 1e-9)
        let expectedDbfs = 20.0 * log10(10000.0 / 32768.0)
        XCTAssertEqual(s.peakDbfs, expectedDbfs, accuracy: 1e-9)
    }

    func testSineRmsIsPeakOverSqrt2() {
        // 一个完整周期的正弦波（幅值 20000，1000 采样）：RMS ≈ A/√2。
        let n = 1000
        let amplitude = 20000.0
        var samples = [Int16](repeating: 0, count: n)
        for i in 0..<n {
            samples[i] = Int16((amplitude * sin(2.0 * .pi * Double(i) / Double(n))).rounded())
        }
        let s = PcmKit.stats(samples)
        XCTAssertTrue(abs(s.peak - 20000) <= 1, "正弦波峰值应接近幅值（实际 \(s.peak)）")
        let expectedRmsDbfs = 20.0 * log10((amplitude / 2.0.squareRoot()) / 32768.0)
        XCTAssertEqual(s.rmsDbfs, expectedRmsDbfs, accuracy: 0.5, "整周期正弦 RMS 应接近 A/√2")
        XCTAssertEqual(s.clippedSamples, 0)
    }

    // MARK: - 削波判定

    func testClippingThresholdBoundary() {
        // |样本| ≥ 32767 计削波：32766 不算，32767 / -32768 算。
        let s = PcmKit.stats([32766, 32767, -32768, 100])
        XCTAssertEqual(s.clippedSamples, 2)
        XCTAssertEqual(s.clippedRatio, 0.5, accuracy: 1e-9)
        XCTAssertEqual(s.peak, 32768, "-32768 的绝对值是 32768")
    }

    func testSingleLoudSampleClipsFully() {
        let s = PcmKit.stats([32767])
        XCTAssertEqual(s.clippedSamples, 1)
        XCTAssertEqual(s.clippedRatio, 1.0, accuracy: 1e-9)
    }

    func testQuietSignalHasNoClipping() {
        let s = PcmKit.stats([1000, -1000, 2000, -2000, 0])
        XCTAssertEqual(s.clippedSamples, 0)
        XCTAssertEqual(s.clippedRatio, 0, accuracy: 1e-9)
        XCTAssertEqual(s.peak, 2000)
    }

    // MARK: - statsSummary 诊断格式

    func testStatsSummaryContainsKeyFigures() {
        let s = PcmKit.stats([16000, -16000, 32767, 0])
        let text = PcmKit.statsSummary(s)
        XCTAssertTrue(text.contains("峰值 32767"), "summary 应包含峰值数字：\(text)")
        XCTAssertTrue(text.contains("dBFS"))
        XCTAssertTrue(text.contains("削波 1/4"), "summary 应包含削波比例：\(text)")
        XCTAssertTrue(text.contains("25.000%"), "削波百分比应保留三位小数：\(text)")
    }

    // MARK: - 增益前后对比（手册 §9 测试：+3dB / +6dB / 低峰值 / 高峰值）

    func testGain6dBOnLoudSignalIntroducesClipping() {
        // 高峰值信号（峰 24000）+6dB → 理论 47886 超上限 → 渲染增益后必然削波。
        var samples: [Int16] = (0..<100).map { i in
            Int16((24000.0 * sin(2.0 * .pi * Double(i) / 100.0)).rounded())
        }
        samples[0] = 24000 // 保证峰值精确
        let before = PcmKit.stats(samples)
        XCTAssertEqual(before.clippedSamples, 0)

        let boosted = PcmKit.applyGainDb(samples, gainDb: 6)
        let after = PcmKit.stats(boosted)
        XCTAssertGreaterThan(after.clippedSamples, 0, "+6dB 叠加到高峰值语音应出现削波样本")
        XCTAssertEqual(after.peak, 32768, "钳制后峰值应为 -32768…32767 边界的最大绝对值")
        XCTAssertGreaterThan(after.peakDbfs, before.peakDbfs - 0.01, "削波钳制后 dBFS 仍不应低于增强前")
    }

    func testGain6dBOnQuietSignalDoesNotClip() {
        // 低峰值信号（峰 8000）+6dB → 8000×1.9953 ≈ 15962 < 32767 → 不削波。
        let samples: [Int16] = [8000, -8000, 4000, -4000, 0]
        let before = PcmKit.stats(samples)
        XCTAssertEqual(before.clippedSamples, 0)

        let boosted = PcmKit.applyGainDb(samples, gainDb: 6)
        let after = PcmKit.stats(boosted)
        XCTAssertEqual(after.clippedSamples, 0, "低峰值语音 +6dB 不应削波")
        XCTAssertTrue(abs(after.peak - 15962) <= 2, "增益后峰值应接近 8000×10^(6/20)（实际 \(after.peak)）")
        XCTAssertGreaterThan(after.rmsDbfs, before.rmsDbfs + 5.0, "RMS 应显著抬升（约 +6dB）")
    }

    func testGain3dBOnMidSignalRaisesRmsAbout3dB() {
        let samples: [Int16] = [12000, -12000, 12000, -12000]
        let before = PcmKit.stats(samples)
        let boosted = PcmKit.applyGainDb(samples, gainDb: 3)
        let after = PcmKit.stats(boosted)
        XCTAssertEqual(after.clippedSamples, 0)
        XCTAssertEqual(after.rmsDbfs - before.rmsDbfs, 3.0, accuracy: 0.6, "+3dB 增益后 RMS 抬升应接近 3dB")
    }

    func testZeroGainLeavesStatsUnchanged() {
        let samples: [Int16] = [123, -456, 789]
        let before = PcmKit.stats(samples)
        let boosted = PcmKit.applyGainDb(samples, gainDb: 0)
        XCTAssertEqual(PcmKit.stats(boosted), before, "0dB 增益不改变信号与统计")
    }
}
