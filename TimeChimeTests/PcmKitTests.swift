import XCTest
@testable import TimeChime

/// PCM 处理单测（对应 Android `PcmEditTest` / `WavPcmTest` / 循环响铃 / 增益 / 重采样）。
final class PcmKitTests: XCTestCase {

    private let rate = 1000 // 测试用 1kHz 采样率，便于按毫秒算采样数

    func testTrimSilence() {
        // 5ms 静音 + 100ms 有效 + 5ms 静音：阈值内首尾全裁（保留 5ms 边缘）。
        var samples = [Int16](repeating: 0, count: rate * 50 / 1000)
        for i in 0..<(rate * 100 / 1000) { samples.append(1000) }
        samples += [Int16](repeating: 0, count: rate * 50 / 1000)
        let trimmed = PcmKit.trimSilence(samples, sampleRate: rate)
        XCTAssertEqual(trimmed.count, rate * 100 / 1000 + 2 * max(1, rate * 5 / 1000),
                       "有效语音 + 首尾边缘保留")
        // 整段静音原样返回（不清空有效语音）。
        let silence = [Int16](repeating: 0, count: 100)
        XCTAssertEqual(PcmKit.trimSilence(silence, sampleRate: rate), silence)
    }

    func testStitchPause() {
        let a = [Int16](repeating: 100, count: 10)
        let b = [Int16](repeating: -100, count: 10)
        let out = PcmKit.stitch(a, b, pauseSamples: 5, sampleRate: rate, fadeMs: 0)
        XCTAssertEqual(out.count, 25)
        XCTAssertEqual(Array(out[10..<15]), [Int16](repeating: 0, count: 5))
    }

    func testRepeatWithGaps() {
        let one = [Int16](repeating: 50, count: 10)
        let out = PcmKit.repeatWithGaps(one, times: 3, sampleRate: rate, gapMs: 2000)
        // 3 × 10 + 2 × (1000×2/1000 = 2000)
        XCTAssertEqual(out.count, 30 + 4000)
        XCTAssertEqual(out[10], 0, "第一遍结束后是静音")
        XCTAssertEqual(out[2010], 50, "停顿后开始第二遍")
    }

    func testLoopDing() {
        let base = [Int16](repeating: 500, count: 10)
        // 整数倍：无淡出。
        let exact = PcmKit.loopDing(base, totalSamples: 30, sampleRate: rate)
        XCTAssertEqual(exact, base + base + base)
        // 非整数倍：尾部截断 + 淡出（淡出区不再等于满幅值）。
        let partial = PcmKit.loopDing(base, totalSamples: 25, sampleRate: rate)
        XCTAssertEqual(partial.count, 25)
        XCTAssertLessThan(abs(Int(partial[24])), 500)
    }

    func testApplyGainDb() {
        let input: [Int16] = [1000, -1000, 32767, -32768]
        XCTAssertEqual(PcmKit.applyGainDb(input, gainDb: 0), input, "0dB 原样返回")
        let boosted = PcmKit.applyGainDb(input, gainDb: 6)
        XCTAssertEqual(boosted[0], Int16((1000.0 * pow(10, 0.3)).rounded()))
        XCTAssertEqual(boosted[2], 32767, "正向饱和钳制")
        XCTAssertEqual(boosted[3], -32768, "负向饱和钳制")
    }

    func testResample() {
        // 16000 → 8000：长度减半。
        let input = [Int16](repeating: 100, count: 160)
        let out = PcmKit.resample(input, from: 16000, to: 8000)
        XCTAssertEqual(out.count, 80)
        // 同采样率原样返回。
        XCTAssertEqual(PcmKit.resample(input, from: 16000, to: 16000).count, 160)
    }

    func testWavRoundtrip() {
        let samples: [Int16] = [0, 1000, -1000, 32767, -32768]
        let wav = PcmKit.encodeWav(samples, sampleRate: 16000)
        XCTAssertEqual(wav.count, 44 + samples.count * 2)
        let parsed = PcmKit.decodeWav(wav)
        XCTAssertEqual(parsed?.sampleRate, 16000)
        XCTAssertEqual(parsed?.samples, samples)
        // 双声道混单：L=R=100 → 100。
        var stereo = PcmKit.encodeWav([100, 100], sampleRate: 16000)
        stereo[22] = 2 // channels = 2
        let parsed2 = PcmKit.decodeWav(stereo)
        XCTAssertEqual(parsed2?.samples, [100])
    }

    func testSoundDurationCap() {
        // 22050Hz × 30s = 661500 采样上限（常量在 Core 层，Linux 可测）。
        XCTAssertEqual(22050 * ChimeSettings.maxNotificationSoundSeconds, 661_500)
        // 手册 §7：安全阈值严格小于 29 秒，不把 30 秒当作可用边界。
        XCTAssertEqual(ChimeSettings.safeNotificationSoundSeconds, 29)
        XCTAssertLessThan(ChimeSettings.safeNotificationSoundSeconds,
                          ChimeSettings.maxNotificationSoundSeconds)
        XCTAssertEqual(ChimeAudioAssembler.notificationSystemMaxSeconds, 30)
    }

    func testInspectWavValidFile() {
        let samples = [Int16](repeating: 500, count: 16000) // 1 秒 @16kHz
        let wav = PcmKit.encodeWav(samples, sampleRate: 16000)
        let info = PcmKit.inspectWav(wav)
        XCTAssertEqual(info?.formatTag, 1)
        XCTAssertEqual(info?.channels, 1)
        XCTAssertEqual(info?.sampleRate, 16000)
        XCTAssertEqual(info?.bitsPerSample, 16)
        XCTAssertEqual(info?.frameCount, 16000)
        XCTAssertEqual(info?.dataByteCount, 32000)
        XCTAssertEqual(info?.fileByteCount, 44 + 32000)
        XCTAssertEqual(info?.durationMillis, 1000)
    }

    func testInspectWavRejectsCorruptedFiles() {
        let samples = [Int16](repeating: 10, count: 1000)
        let wav = PcmKit.encodeWav(samples, sampleRate: 16000)
        // 截断 data 区 → 声明长度大于剩余字节。
        XCTAssertNil(PcmKit.inspectWav(Data(wav.prefix(wav.count - 10))))
        // 破坏 RIFF 头。
        var badHead = wav
        badHead[0] = 0x58
        XCTAssertNil(PcmKit.inspectWav(badHead))
        // 过短文件。
        XCTAssertNil(PcmKit.inspectWav(Data([0x52, 0x49, 0x46, 0x46])))
        // data 长度为 0。
        var zeroData = wav
        zeroData[40] = 0; zeroData[41] = 0; zeroData[42] = 0; zeroData[43] = 0
        XCTAssertNil(PcmKit.inspectWav(zeroData))
    }
}
