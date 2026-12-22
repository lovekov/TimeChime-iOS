import Foundation

/// 报时前的「叮咚」提示音（与 Android 同一音源：Mixkit「Modern classic door bell sound」，
/// Mixkit Sound Effects Free License；应用内嵌入报时流程使用）。
///
/// 音源以 `chime_ding.wav` 随 App 打包（16000Hz 单声道 16-bit PCM，28000 采样 ≈ 1750ms，
/// 由 Android 工程的 `assets/chime_ding.pcm` 加标准 WAV 头生成）。
enum ChimeDing {
    static let sampleRate = 16000
    static let durationMillis = 1750
    static let assetName = "chime_ding.wav"

    private static var cached: PcmSound?

    /// 取得缓存的提示音 PCM（首次从 Bundle 加载并解析 WAV）。
    static func samples() -> PcmSound? {
        if let cached { return cached }
        guard let url = Bundle.main.url(forResource: "chime_ding", withExtension: "wav"),
              let data = try? Data(contentsOf: url),
              let pcm = PcmKit.decodeWav(data) else {
            DiagLog.log("ChimeDing 提示音资源加载失败")
            return nil
        }
        cached = pcm
        return pcm
    }

    /// 把提示音重采样到目标采样率（拼接前统一采样率用）。
    static func samples(resampledTo targetRate: Int) -> PcmSound? {
        guard let base = samples() else { return nil }
        if base.sampleRate == targetRate { return base }
        return PcmSound(samples: PcmKit.resample(base.samples, from: base.sampleRate, to: targetRate),
                        sampleRate: targetRate)
    }
}
