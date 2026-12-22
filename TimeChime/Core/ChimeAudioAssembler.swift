import Foundation

/// 通知音频时长适配错误（手册 §7：单遍完整语音仍超限时必须明确报错，不得生成截断语音）。
enum AudioFitError: Error, Equatable {
    case invalidInput(String)
    /// 单遍完整语音本身已不满足安全阈值（毫秒）。
    case singlePassTooLong(durationMillis: Int, limitMillis: Int)
}

/// 通知音频组装结果（含诊断统计：遍数、时长、采样率、声道、文件字节数）。
struct AudioFitResult: Equatable {
    var samples: [Int16]
    var sampleRate: Int
    var channelCount: Int
    var requestedRepeats: Int
    var keptRepeats: Int
    var removedRepeats: Int
    var gapMs: Int
    var durationMillis: Int
    var limitMillis: Int
    var wavByteCount: Int
}

/// 本地通知音频组装器（手册 §7）：
/// - 系统自定义提示音硬上限 30 秒，这里统一按安全阈值（< 29 秒）严格收紧，不把 30 秒当作可用边界；
/// - 超限时**整遍**移除重复段，绝不裁切单句内部（避免最后一句话被截断）；
/// - 每移除一遍后重新计算总时长，直到满足阈值或只剩一遍；
/// - 单遍仍超限时返回 `.singlePassTooLong`，由调用方明确提示用户调整设置。
enum ChimeAudioAssembler {

    /// 系统硬上限（仅作注释/诊断参考，不用于通过判定）。
    static let notificationSystemMaxSeconds = 30

    /// 把单遍语音按 requestedRepeats 组装（遍间 gapMs 静音），保证总时长严格小于安全阈值。
    static func assemble(singlePass: [Int16], sampleRate: Int,
                         requestedRepeats: Int, gapMs: Int = PcmKit.repeatGapMs,
                         limitSeconds: Int = ChimeSettings.safeNotificationSoundSeconds)
        -> Result<AudioFitResult, AudioFitError> {
        guard sampleRate > 0 else {
            return .failure(.invalidInput("采样率非法：\(sampleRate)"))
        }
        guard !singlePass.isEmpty else {
            return .failure(.invalidInput("单遍语音为空"))
        }
        let requested = max(1, requestedRepeats)
        let safeSeconds = max(1, limitSeconds)
        let limitMillis = safeSeconds * 1000
        // 严格小于安全阈值（采样数 < rate * limitSeconds，即时长 < limitMillis）。
        let maxExclusiveSamples = sampleRate * safeSeconds
        let effectiveGapMs = max(0, gapMs)

        var times = requested
        while times >= 1 {
            let built = PcmKit.repeatWithGaps(singlePass, times: times, sampleRate: sampleRate, gapMs: effectiveGapMs)
            if built.count < maxExclusiveSamples {
                let durationMillis = built.count * 1000 / sampleRate
                return .success(AudioFitResult(
                    samples: built,
                    sampleRate: sampleRate,
                    channelCount: 1,
                    requestedRepeats: requested,
                    keptRepeats: times,
                    removedRepeats: requested - times,
                    gapMs: effectiveGapMs,
                    durationMillis: durationMillis,
                    limitMillis: limitMillis,
                    wavByteCount: 44 + built.count * 2))
            }
            if times == 1 {
                let singleMillis = singlePass.count * 1000 / sampleRate
                return .failure(.singlePassTooLong(durationMillis: singleMillis, limitMillis: limitMillis))
            }
            // 整遍移除：保留前面完整的若干遍（不裁切任何一句）。
            times -= 1
        }
        return .failure(.invalidInput("无法组裝语音"))
    }
}
