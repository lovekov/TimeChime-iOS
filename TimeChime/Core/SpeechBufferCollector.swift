import Foundation

/// 音频块格式描述（已经单声道化之后的逻辑格式）。
struct SpeechAudioFormat: Equatable {
    var sampleRate: Int
    var channels: Int
    var bitsPerSample: Int
}

/// 一段从 TTS 回调收集到的单声道 16-bit PCM 音频块。
struct SpeechPcmChunk: Equatable {
    var samples: [Int16]
    var format: SpeechAudioFormat
}

/// 一次离线语音合成的结果：成功 / 失败 / 超时 / 取消 四态，不再把异常都映射成空 Data。
enum SpeechRenderResult: Equatable {
    case completed(PcmSound)
    case failed(String)
    case timedOut
    case cancelled
}

/// 多 Buffer 收集器：按顺序拼接 `AVSpeechSynthesizer.write` 的全部非空回调缓冲。
///
/// 关键语义（对应 AVSpeechSynthesizer.write 的 API 行为）：
/// - 合成音频可能分多次回调，必须全部收集，不能只取第一次；
/// - 合成结束（或取消）时回调一个 `frameLength == 0` 的零帧缓冲作为结束标记，结束标记本身不写入音频；
/// - 部分系统版本在首个数据缓冲前会先回调一个只带格式的零帧缓冲，此时不能误判为已结束；
/// - 不同回调的格式可能变化（如采样率不同），必须转换到统一目标格式后再拼接；
/// - 完成后（含失败）到达的迟到回调一律丢弃。
final class SpeechBufferCollector {

    static let minSampleRate = 4_000
    static let maxSampleRate = 96_000
    /// 连续零帧缓冲达到该次数且始终没有音频数据 → 判定「合成未产生音频」。
    static let maxLeadingEmptyMarkers = 2

    private(set) var isFinished = false
    private(set) var chunkCount = 0
    private(set) var leadingEmptyCount = 0
    private(set) var targetFormat: SpeechAudioFormat?
    private var samples: [Int16] = []

    var totalFrames: Int { samples.count }

    /// 当前已收集到的完整音频（仅格式合法且有数据时有值）。
    var collectedSound: PcmSound? {
        guard let fmt = targetFormat, !samples.isEmpty else { return nil }
        return PcmSound(samples: samples, sampleRate: fmt.sampleRate)
    }

    /// 追加一块非空音频。
    /// - Returns: `nil` 表示继续等待；非 nil 表示进入终态（当前仅为 `.failed`）。
    func append(_ chunk: SpeechPcmChunk) -> SpeechRenderResult? {
        if isFinished { return nil } // 迟到回调：完成后一律丢弃
        guard !chunk.samples.isEmpty else { return nil } // 空数据块不算数、也不结束
        guard Self.isValid(chunk.format) else {
            isFinished = true
            return .failed("非法的音频格式（\(chunk.format.sampleRate)Hz/\(chunk.format.channels)ch/\(chunk.format.bitsPerSample)bit）")
        }
        if targetFormat == nil { targetFormat = chunk.format }
        let target = targetFormat!
        var chunkSamples = chunk.samples
        if chunk.format.sampleRate != target.sampleRate {
            chunkSamples = PcmKit.resample(chunkSamples,
                                           from: chunk.format.sampleRate,
                                           to: target.sampleRate)
            if chunkSamples.isEmpty {
                isFinished = true
                return .failed("跨采样率转换失败")
            }
        }
        samples.append(contentsOf: chunkSamples)
        chunkCount += 1
        return nil
    }

    /// 处理一个零帧缓冲（结束标记 / 前置格式空包）。
    /// - Returns: `nil` 表示前置空包、继续等待；非 nil 为终态结果。
    func handleZeroFrameBuffer() -> SpeechRenderResult? {
        if isFinished { return nil }
        if samples.isEmpty {
            leadingEmptyCount += 1
            if leadingEmptyCount >= Self.maxLeadingEmptyMarkers {
                isFinished = true
                return .failed("合成未产生任何音频数据")
            }
            return nil // 前置空包：不误判为提前结束
        }
        return completeWithCollected()
    }

    /// 主动结束（调用方确认合成已结束）。
    func finish() -> SpeechRenderResult {
        if isFinished {
            return collectedSound.map { .completed($0) } ?? .failed("合成已结束且无音频数据")
        }
        guard !samples.isEmpty else {
            isFinished = true
            return .failed("合成未产生任何音频数据")
        }
        return completeWithCollected()
    }

    /// 放弃已收集数据（超时/取消/失败后调用，释放内存并阻止迟到回调写入）。
    func discard() {
        isFinished = true
        samples.removeAll()
        chunkCount = 0
    }

    private func completeWithCollected() -> SpeechRenderResult {
        isFinished = true
        guard let fmt = targetFormat else { return .failed("缺少音频格式信息") }
        return .completed(PcmSound(samples: samples, sampleRate: fmt.sampleRate))
    }

    static func isValid(_ f: SpeechAudioFormat) -> Bool {
        (minSampleRate...maxSampleRate).contains(f.sampleRate)
            && (1...2).contains(f.channels)
            && f.bitsPerSample == 16
    }
}

/// 一次性完成门闸：超时、成功结束、取消、异常竞争时保证 continuation 只恢复一次。
final class SpeechCompletionGate {
    private let lock = NSLock()
    private var completed = false

    var isCompleted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return completed
    }

    /// 首次调用返回 true（调用方负责恢复 continuation），之后恒 false。
    func tryComplete() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if completed { return false }
        completed = true
        return true
    }
}
