import Foundation

/// 一段单声道 16-bit PCM 音频与采样率（对应 Android `WavPcm.PcmSound`）。
struct PcmSound: Equatable {
    var samples: [Int16]
    var sampleRate: Int

    /// 时长（毫秒）。
    var durationMillis: Int {
        sampleRate > 0 ? samples.count * 1000 / sampleRate : 0
    }
}

/// WAV 文件头/结构信息（用于写入前后自检与诊断）。
struct WavInfo: Equatable {
    var formatTag: Int
    var channels: Int
    var sampleRate: Int
    var bitsPerSample: Int
    var frameCount: Int
    var dataByteCount: Int
    var fileByteCount: Int
    var durationMillis: Int
}

/// PCM 音频统计（手册 §9：峰值 / RMS / 削波样本比例，用于听感评估与诊断；
/// 仅测量，不引入额外 DSP/软限幅——是否引入须以真机听感为准）。
struct PcmStats: Equatable {
    var sampleCount: Int
    /// 绝对峰值（0…32768）。
    var peak: Int
    var peakDbfs: Double
    var rmsDbfs: Double
    /// |样本| ≥ 32767 视为削波样本。
    var clippedSamples: Int
    var clippedRatio: Double
}

/// PCM 剪辑 / 拼接 / 循环 / 增益 / 线性重采样 / WAV 读写（移植自 Android
/// `PcmEdit.kt`、`WavPcm.kt`、`ChimeDing.buildLoopedSamples`、`TtsAudioPlayer` 的重复遍逻辑）。
enum PcmKit {

    /// 静音判定阈值（16-bit 幅值绝对值 ≤ 此值视为静音，默认 300 ≈ -41dBFS）。
    static let defaultSilenceThreshold = 300
    /// 裁静音时首尾保留的边缘长度（毫秒）。
    static let edgeKeepMs = 5
    /// 拼接处淡入/淡出时长（毫秒）。
    static let fadeMs = 4
    /// 提前响铃循环截断处的余弦淡出时长（毫秒）。
    static let loopFadeMs = 120
    /// 相邻两遍播报之间的停顿（毫秒，v3.1.31 终值 2 秒）。
    static let repeatGapMs = 2000

    // ---------- 裁静音 ----------

    /// 裁掉首尾静音（幅值绝对值 ≤ threshold），首尾各保留 keepEdgeMs 毫秒。
    /// 整段都低于阈值时原样返回，绝不清空有效语音。
    static func trimSilence(_ samples: [Int16], sampleRate: Int,
                            threshold: Int = defaultSilenceThreshold, keepEdgeMs: Int = edgeKeepMs) -> [Int16] {
        precondition(sampleRate > 0)
        if samples.isEmpty { return samples }
        let th = max(0, threshold)
        var start = 0
        while start < samples.count && abs(Int(samples[start])) <= th { start += 1 }
        if start == samples.count { return samples }
        var end = samples.count - 1
        while end > start && abs(Int(samples[end])) <= th { end -= 1 }
        let keep = max(1, sampleRate * keepEdgeMs / 1000)
        let from = max(0, start - keep)
        let to = min(samples.count, end + keep + 1)
        if from == 0 && to == samples.count { return samples }
        return Array(samples[from..<to])
    }

    // ---------- 拼接 ----------

    /// n 个静音采样。
    static func silence(_ count: Int) -> [Int16] { Array(repeating: 0, count: max(0, count)) }

    /// 把 a、b 两段 PCM 以 pauseSamples 个静音采样拼接：a 末尾 fadeMs 线性淡出、b 开头 fadeMs 线性淡入。
    static func stitch(_ a: [Int16], _ b: [Int16], pauseSamples: Int, sampleRate: Int, fadeMs: Int = fadeMs) -> [Int16] {
        precondition(sampleRate > 0)
        let pause = max(0, pauseSamples)
        var ac = a
        var bc = b
        let fade = max(0, sampleRate * fadeMs / 1000)
        if fade > 0 {
            let fa = min(fade, ac.count)
            if fa > 0 {
                for i in 0..<fa {
                    let gain = 1.0 - Double(i + 1) / Double(fa)
                    ac[ac.count - fa + i] = Int16((Double(ac[ac.count - fa + i]) * gain).rounded())
                }
            }
            let fb = min(fade, bc.count)
            if fb > 0 {
                for i in 0..<fb {
                    let gain = Double(i + 1) / Double(fb)
                    bc[i] = Int16((Double(bc[i]) * gain).rounded())
                }
            }
        }
        return ac + silence(pause) + bc
    }

    // ---------- 重复遍（v3.1.31：每遍之间 2 秒静音） ----------

    /// 把单段 PCM 重复 repeat 遍，每两遍之间插入 repeatGapMs 静音；单遍不加停顿。
    static func repeatWithGaps(_ samples: [Int16], times: Int, sampleRate: Int, gapMs: Int = repeatGapMs) -> [Int16] {
        let total = max(1, times)
        if total == 1 { return samples }
        let gap = silence(sampleRate * gapMs / 1000)
        var out: [Int16] = []
        out.reserveCapacity(samples.count * total + gap.count * (total - 1))
        for i in 0..<total {
            out += samples
            if i < total - 1 { out += gap }
        }
        return out
    }

    // ---------- 叮咚循环（对应 ChimeDing.buildLoopedSamples） ----------

    /// 把单遍提示音 base 循环填充到恰好 totalSamples 个采样：
    /// 整遍重复拼接，最后不足一遍的余量截取 base 开头并对截断尾段做约 loopFadeMs 余弦淡出。
    static func loopDing(_ base: [Int16], totalSamples: Int, sampleRate: Int) -> [Int16] {
        if totalSamples <= 0 || base.isEmpty { return [] }
        var out = [Int16](repeating: 0, count: totalSamples)
        var written = 0
        while written < totalSamples {
            let n = min(base.count, totalSamples - written)
            out.replaceSubrange(written..<(written + n), with: base[0..<n])
            written += n
        }
        var partialLen: Int
        if totalSamples < base.count {
            partialLen = totalSamples
        } else if totalSamples % base.count == 0 {
            partialLen = 0
        } else {
            partialLen = totalSamples % base.count
        }
        if partialLen > 0 {
            let fadeLen = min(partialLen, sampleRate * loopFadeMs / 1000)
            if fadeLen > 0 {
                for j in 0..<fadeLen {
                    let factor = 0.5 * (1.0 + cos(Double.pi * Double(j) / Double(fadeLen)))
                    let idx = totalSamples - fadeLen + j
                    out[idx] = Int16((Double(out[idx]) * factor).rounded())
                }
            }
        }
        return out
    }

    // ---------- 响度增益（对应 Android LoudnessEnhancer 0/+3/+6dB） ----------

    /// 对 PCM 施加 gainDb 增益（10^(dB/20)），饱和钳制到 int16 范围；gainDb == 0 时原样返回。
    static func applyGainDb(_ samples: [Int16], gainDb: Double) -> [Int16] {
        if gainDb == 0 || samples.isEmpty { return samples }
        let factor = pow(10.0, gainDb / 20.0)
        return samples.map { s in
            let v = (Double(s) * factor).rounded()
            if v > 32767 { return Int16(32767) }
            if v < -32768 { return Int16(-32768) }
            return Int16(v)
        }
    }

    /// 计算 PCM 统计（峰值 / RMS / 削波比例），保存增强前后的统计用于听感评估与诊断（手册 §9.7）。
    static func stats(_ samples: [Int16]) -> PcmStats {
        guard !samples.isEmpty else {
            return PcmStats(sampleCount: 0, peak: 0, peakDbfs: -120, rmsDbfs: -120,
                            clippedSamples: 0, clippedRatio: 0)
        }
        var peak = 0
        var clipped = 0
        var sumSquares = 0.0
        for s in samples {
            let v = abs(Int(s))
            if v > peak { peak = v }
            if v >= 32767 { clipped += 1 }
            sumSquares += Double(s) * Double(s)
        }
        let rms = (sumSquares / Double(samples.count)).squareRoot()
        func dbfs(_ v: Double) -> Double {
            v <= 0 ? -120 : 20 * log10(v / 32768.0)
        }
        return PcmStats(sampleCount: samples.count,
                        peak: peak,
                        peakDbfs: dbfs(Double(peak)),
                        rmsDbfs: dbfs(rms),
                        clippedSamples: clipped,
                        clippedRatio: Double(clipped) / Double(samples.count))
    }

    /// 统计的诊断摘要（渲染日志用）。
    static func statsSummary(_ s: PcmStats) -> String {
        String(format: "峰值 %d（%.1f dBFS）RMS %.1f dBFS 削波 %d/%d（%.3f%%）",
               s.peak, s.peakDbfs, s.rmsDbfs, s.clippedSamples, s.sampleCount, s.clippedRatio * 100)
    }

    // ---------- 线性重采样（拼接前把不同采样率的段统一） ----------

    /// 线性插值重采样（语音场景质量足够；同采样率原样返回）。
    static func resample(_ samples: [Int16], from sourceRate: Int, to targetRate: Int) -> [Int16] {
        precondition(sourceRate > 0 && targetRate > 0)
        if sourceRate == targetRate || samples.isEmpty { return samples }
        let outCount = Int((Int64(samples.count) * Int64(targetRate)) / Int64(sourceRate))
        if outCount <= 0 { return [] }
        var out = [Int16](repeating: 0, count: outCount)
        let step = Double(sourceRate) / Double(targetRate)
        for i in 0..<outCount {
            let pos = Double(i) * step
            let i0 = Int(pos)
            let i1 = min(i0 + 1, samples.count - 1)
            let frac = pos - Double(i0)
            let v = Double(samples[i0]) * (1.0 - frac) + Double(samples[i1]) * frac
            out[i] = Int16(v.rounded())
        }
        return out
    }

    // ---------- WAV 编解码 ----------

    /// 编码为标准 44 字节头的 WAV（Linear PCM 16-bit 单声道小端）。
    static func encodeWav(_ samples: [Int16], sampleRate: Int) -> Data {
        let channels = 1
        let bits = 16
        let byteRate = sampleRate * channels * bits / 8
        let blockAlign = channels * bits / 8
        let dataSize = samples.count * 2
        var data = Data()
        data.append("RIFF".data(using: .ascii)!)
        data.appendLE(UInt32(36 + dataSize))
        data.append("WAVE".data(using: .ascii)!)
        data.append("fmt ".data(using: .ascii)!)
        data.appendLE(UInt32(16))
        data.appendLE(UInt16(1)) // PCM
        data.appendLE(UInt16(channels))
        data.appendLE(UInt32(sampleRate))
        data.appendLE(UInt32(byteRate))
        data.appendLE(UInt16(blockAlign))
        data.appendLE(UInt16(bits))
        data.append("data".data(using: .ascii)!)
        data.appendLE(UInt32(dataSize))
        for s in samples {
            data.appendLE(UInt16(bitPattern: s))
        }
        return data
    }

    /// 校验并读取 WAV 结构信息（不分配采样数组）：检查 RIFF/WAVE 头、fmt 块、data 块完整性。
    /// 返回 nil 表示不是合法/完整的 PCM WAV（头损坏、data 截断、非法参数等）。
    static func inspectWav(_ bytes: Data) -> WavInfo? {
        let b = [UInt8](bytes)
        guard b.count >= 44 else { return nil }
        guard tag(b, 0, "RIFF"), tag(b, 8, "WAVE") else { return nil }
        let riffSize = le32(b, 4)
        guard riffSize >= 36, 8 + riffSize <= b.count else { return nil }

        var format = 0, channels = 0, sampleRate = 0, bits = 0
        var dataOffset = -1
        var declaredDataLength = 0

        var pos = 12
        while pos + 8 <= b.count {
            let size = le32(b, pos + 4)
            if size < 0 { return nil }
            let contentStart = pos + 8
            let remaining = b.count - contentStart
            if tag(b, pos, "fmt ") {
                guard remaining >= 16, size >= 16 else { return nil }
                format = le16(b, contentStart)
                channels = le16(b, contentStart + 2)
                sampleRate = le32(b, contentStart + 4)
                bits = le16(b, contentStart + 14)
                if format == 0xFFFE && size >= 40 && remaining >= 40 {
                    format = le16(b, contentStart + 24) // WAVE_FORMAT_EXTENSIBLE 子格式
                }
            } else if tag(b, pos, "data") {
                guard size > 0, size <= remaining else { return nil }
                dataOffset = contentStart
                declaredDataLength = size
                break
            }
            let advance = 8 + size + (size % 2)
            if advance <= 0 { break }
            let next = pos + advance
            if next >= b.count { break }
            pos = next
        }

        guard format == 1,
              channels >= 1 && channels <= 2,
              sampleRate >= 4_000 && sampleRate <= 96_000,
              bits == 16 || bits == 8,
              dataOffset >= 0, declaredDataLength > 0 else { return nil }
        let frameBytes = (bits / 8) * channels
        let frames = declaredDataLength / frameBytes
        guard frames > 0 else { return nil }
        return WavInfo(formatTag: format,
                       channels: channels,
                       sampleRate: sampleRate,
                       bitsPerSample: bits,
                       frameCount: frames,
                       dataByteCount: declaredDataLength,
                       fileByteCount: b.count,
                       durationMillis: frames * 1000 / sampleRate)
    }

    /// 解析 WAV → 单声道 16-bit PCM（支持 16/8-bit、单/双声道混单；仅 PCM 格式）。
    static func decodeWav(_ bytes: Data) -> PcmSound? {
        let b = [UInt8](bytes)
        guard b.count >= 44 else { return nil }
        guard tag(b, 0, "RIFF"), tag(b, 8, "WAVE") else { return nil }

        var format = 0, channels = 0, sampleRate = 0, bits = 0
        var dataOffset = -1
        var dataLength = 0

        var pos = 12
        while pos + 8 <= b.count {
            let size = le32(b, pos + 4)
            if size < 0 { return nil }
            let contentStart = pos + 8
            let remaining = b.count - contentStart
            if tag(b, pos, "fmt ") {
                guard remaining >= 16 else { return nil }
                format = le16(b, contentStart)
                channels = le16(b, contentStart + 2)
                sampleRate = le32(b, contentStart + 4)
                bits = le16(b, contentStart + 14)
                if format == 0xFFFE && remaining >= 26 {
                    format = le16(b, contentStart + 24) // WAVE_FORMAT_EXTENSIBLE
                }
            } else if tag(b, pos, "data") {
                dataOffset = contentStart
                dataLength = (size <= 0 || size > remaining) ? remaining : size
                break
            }
            let advance = 8 + size + (size % 2)
            if advance <= 0 { break }
            let next = pos + advance
            if next >= b.count { break }
            pos = next
        }

        guard format == 1, channels >= 1 && channels <= 2,
              sampleRate >= 4_000 && sampleRate <= 96_000,
              bits == 16 || bits == 8,
              dataOffset >= 0, dataLength > 0 else { return nil }

        let bytesPerSample = bits / 8
        let frameBytes = bytesPerSample * channels
        let frames = dataLength / frameBytes
        guard frames > 0 else { return nil }

        var samples = [Int16](repeating: 0, count: frames)
        for i in 0..<frames {
            let base = dataOffset + i * frameBytes
            if channels == 1 {
                samples[i] = decodeSample(b, base, bits)
            } else {
                let l = Int(decodeSample(b, base, bits))
                let r = Int(decodeSample(b, base + bytesPerSample, bits))
                samples[i] = Int16((l + r) / 2)
            }
        }
        return PcmSound(samples: samples, sampleRate: sampleRate)
    }

    private static func decodeSample(_ b: [UInt8], _ offset: Int, _ bits: Int) -> Int16 {
        if bits == 16 {
            // 小端 16-bit：65535 这类位型必须经 bitPattern 截断，
            // 直接 Int16(v) 遇到超过 Int16.max 的值会 fatal（Not enough bits）。
            let raw = Int(b[offset + 1]) << 8 | Int(b[offset])
            return Int16(bitPattern: UInt16(raw & 0xFFFF))
        }
        // 8-bit 无符号 → 16-bit
        let v = Int(b[offset]) - 128
        return Int16(clamping: v << 8)
    }

    private static func tag(_ b: [UInt8], _ offset: Int, _ tag: String) -> Bool {
        guard offset + 4 <= b.count else { return false }
        let chars = Array(tag.utf8)
        return (0..<4).allSatisfy { Int(b[offset + $0]) == Int(chars[$0]) }
    }

    private static func le16(_ b: [UInt8], _ offset: Int) -> Int {
        Int(b[offset]) | (Int(b[offset + 1]) << 8)
    }
    private static func le32(_ b: [UInt8], _ offset: Int) -> Int {
        Int(b[offset]) | (Int(b[offset + 1]) << 8) | (Int(b[offset + 2]) << 16) | (Int(b[offset + 3]) << 24)
    }
}

private extension Data {
    mutating func appendLE(_ v: UInt16) {
        append(UInt8(v & 0xFF))
        append(UInt8((v >> 8) & 0xFF))
    }
    mutating func appendLE(_ v: UInt32) {
        append(UInt8(v & 0xFF))
        append(UInt8((v >> 8) & 0xFF))
        append(UInt8((v >> 16) & 0xFF))
        append(UInt8((v >> 24) & 0xFF))
    }
}
