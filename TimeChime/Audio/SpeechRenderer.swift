import AVFoundation
import Foundation

/// 一段待合成的语音（整点强调模式下会拆成「引导段 + 时间段」两段）。
struct SpeechSegment {
    var text: String
    /// 相对语速倍率（1.0 = 正常；时间段放慢时 < 1.0）。
    var rateMultiplier: Double
}

/// 渲染用途与命名空间（手册 §6.1/§6.6）：
/// - 正式报时条目 → `chime-<itemId>-<内容哈希>.wav`
/// - 已预约测试通知 → `test-<内容哈希>.wav`
/// - 试听临时文件 → `preview-<内容哈希>.wav`（永不提交给系统通知）
enum RenderPurpose: Equatable {
    case item(Int64)
    case scheduledTest
    case preview
}

/// 一次渲染的产物（含诊断统计：时长/采样率/声道/文件大小/遍数）。
struct RenderedChime: Equatable {
    /// 已写入 Library/Sounds 的文件名（按用途 + 内容哈希版本化）。
    var soundFileName: String
    /// 音频时长（毫秒）。
    var durationMillis: Int
    var sampleRate: Int
    var byteCount: Int
    /// 实际保留的完整遍数。
    var repeatCount: Int
    /// 为满足 29 秒安全阈值而整遍移除的遍数。
    var removedRepeats: Int
}

/// 渲染失败原因（明确返回给调用方提示用户，不静默变成 nil/空音频）。
enum RenderFailure: Error, Equatable {
    case synthesisFailed(String)
    case timedOut
    case cancelled
    case emptySpeech
    /// 单遍完整语音仍超过通知音频安全阈值：拒绝生成截断音频（手册 §7）。
    case singlePassTooLong(durationMillis: Int, limitMillis: Int)
    case wavCheckFailed(String)
    case writeFailed(String)
    case directoryUnavailable

    var userMessage: String {
        switch self {
        case .synthesisFailed(let reason):
            return "语音合成失败（\(reason)）"
        case .timedOut:
            return "语音合成超时，请重试"
        case .cancelled:
            return "语音合成已取消"
        case .emptySpeech:
            return "语音合成结果为空"
        case .singlePassTooLong(let durationMillis, let limitMillis):
            let seconds = String(format: "%.1f", Double(durationMillis) / 1000.0)
            return "单遍完整语音约 \(seconds) 秒，超过通知音频安全上限 \(limitMillis / 1000) 秒；未生成截断音频。请调快语速、缩短播报文本或减少重复遍数"
        case .wavCheckFailed(let reason):
            return "音频文件校验失败（\(reason)）"
        case .writeFailed(let reason):
            return "音频文件写入失败（\(reason)）"
        case .directoryUnavailable:
            return "无法访问提示音目录"
        }
    }
}

/// 渲染结果四态之外的业务结果：成功带产物，失败带明确原因。
enum RenderOutcome: Equatable {
    case success(RenderedChime)
    case failure(RenderFailure)

    var rendered: RenderedChime? {
        if case .success(let r) = self { return r }
        return nil
    }
    var failure: RenderFailure? {
        if case .failure(let f) = self { return f }
        return nil
    }
}

/// 正在试听的预览文件登记表（清理时保护正在播放的预览文件不被删除）。
enum PreviewFileTracker {
    private static let lock = NSLock()
    private static var active: Set<String> = []

    static func begin(_ fileName: String) {
        lock.lock()
        active.insert(fileName)
        lock.unlock()
    }

    static func end(_ fileName: String) {
        lock.lock()
        active.remove(fileName)
        lock.unlock()
    }

    static func activeFiles() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return active
    }
}

/// 报时语音渲染器（对应 Android `TtsProvider` + `PcmEdit` + `TtsAudioPlayer` 的合成/拼接链路）。
///
/// iOS 与 Android 的根本差异：通知触发时 App 进程往往不运行，无法像 Android 那样
/// 到点实时 TTS。因此 iOS 版把「语音」在**调度时**渲染成音频文件，作为本地通知的
/// 自定义提示音（`UNNotificationSound`）由系统在到点直接播放——锁屏、免打扰外、
/// 重启后均有效。
///
/// 渲染流程（与 Android v5.0.6+ 语义对齐，并按手册 P1 加固）：
/// 1. 组装播报文本（前缀 + 默认模板/自定义文本）；
/// 2. 整点强调开启时按 `ChimeTexts.splitAnnounce` 拆两段，时间段放慢；关闭时整句一次合成；
/// 3. 提示音模式「立即」时把叮咚音拼在最前；
/// 4. `ChimeAudioAssembler` 按遍数重复并把总时长收紧到 **< 29 秒**（超限整遍移除，单遍超限明确报错）；
/// 5. 按响度档位叠加增益（+3/+6dB，饱和钳制）；
/// 6. 按用途生成带内容哈希的版本化文件名（`chime-<id>-<hash>.wav` / `test-<hash>.wav` / `preview-<hash>.wav`）；
/// 7. 写入 WAV（落盘前后各做一次 WAV 结构自检 + 读回字节全等校验）。
final class SpeechRenderer {

    /// 保留旧静态名以兼容既有调用（实际安全阈值见 `ChimeSettings.safeNotificationSoundSeconds`）。
    static let maxSoundSeconds = ChimeSettings.safeNotificationSoundSeconds

    /// 渲染一条报时的完整提示音并落盘。
    /// - Parameters:
    ///   - hour/minute: 触发时刻（用于默认文案；自定义文本时仅用于显示）
    ///   - settings: 各项播报设置
    ///   - purpose: 渲染用途（决定命名空间与文件名，防止试听/测试/正式音频互相覆盖或误删）
    @MainActor
    func render(hour: Int, minute: Int, settings: RenderSettings, purpose: RenderPurpose) async -> RenderOutcome {
        let zoneName = settings.zoneName
        let rawText = settings.customText.isEmpty
            ? ChimeTexts.defaultText(hour: hour, minute: minute, zoneName: zoneName)
            : settings.customText
        let finalText = settings.prefix.isEmpty ? rawText : settings.prefix + rawText

        // 组装语音段：整点强调开启且能拆两段时拆分（时间段放慢）。
        var segments: [SpeechSegment] = []
        let overallRate = ChimeSettings.speechRate(settings.speechRateTwentieths)
        if settings.emphasisPauseMs > 0, let split = ChimeTexts.splitAnnounce(finalText) {
            let slow = Double(settings.emphasisSlowHundredths) / 100.0
            segments = [
                SpeechSegment(text: split.head, rateMultiplier: overallRate),
                SpeechSegment(text: split.tail, rateMultiplier: overallRate * slow)
            ]
        } else {
            segments = [SpeechSegment(text: finalText, rateMultiplier: overallRate)]
        }

        // 逐段合成 PCM（多 Buffer 收集，四态结果分别处理）。
        var rendered: [PcmSound] = []
        for seg in segments {
            switch await synthesize(text: seg.text, rateMultiplier: seg.rateMultiplier) {
            case .completed(let pcm):
                rendered.append(pcm)
            case .failed(let reason):
                DiagLog.log("TTS 合成失败：\(seg.text.prefix(12))…（\(reason)）")
                return .failure(.synthesisFailed(reason))
            case .timedOut:
                DiagLog.log("TTS 合成超时（单次 \(Int(SpeechRenderSession.defaultTimeoutSeconds))s，冷启动重试 1 次后仍超时）：\(seg.text.prefix(12))…")
                return .failure(.timedOut)
            case .cancelled:
                DiagLog.log("TTS 合成已取消：\(seg.text.prefix(12))…")
                return .failure(.cancelled)
            }
        }
        guard let first = rendered.first else { return .failure(.emptySpeech) }

        // 统一采样率到第一段。
        let baseRate = first.sampleRate
        let parts: [PcmSound] = rendered.map {
            PcmSound(samples: PcmKit.resample($0.samples, from: $0.sampleRate, to: baseRate),
                     sampleRate: baseRate)
        }

        // 裁静音 + 强调停顿拼接（对应 PcmEdit）。
        var speech: [Int16]
        if parts.count == 2 {
            let head = PcmKit.trimSilence(parts[0].samples, sampleRate: baseRate)
            let tail = PcmKit.trimSilence(parts[1].samples, sampleRate: baseRate)
            let pause = PcmKit.silence(baseRate * settings.emphasisPauseMs / 1000)
            speech = PcmKit.stitch(head, tail, pauseSamples: pause.count, sampleRate: baseRate)
        } else {
            speech = PcmKit.trimSilence(parts[0].samples, sampleRate: baseRate)
        }
        guard !speech.isEmpty else {
            DiagLog.log("TTS 合成结果为空（裁静音后无有效采样）")
            return .failure(.emptySpeech)
        }

        // 提示音「立即」模式：叮咚拼在最前。
        if settings.dingMode == ChimeSettings.dingModeOn, let ding = ChimeDing.samples(resampledTo: baseRate) {
            speech = PcmKit.stitch(ding.samples, speech, pauseSamples: 0, sampleRate: baseRate, fadeMs: 0)
        }

        // 重复遍数 + 29 秒安全阈值（整遍移除，绝不裁切单句；单遍超限明确报错）。
        let fit: AudioFitResult
        switch ChimeAudioAssembler.assemble(singlePass: speech,
                                            sampleRate: baseRate,
                                            requestedRepeats: settings.repeatCount,
                                            gapMs: PcmKit.repeatGapMs,
                                            limitSeconds: ChimeSettings.safeNotificationSoundSeconds) {
        case .success(let result):
            fit = result
        case .failure(.invalidInput(let reason)):
            DiagLog.log("音频组装失败：\(reason)")
            return .failure(.emptySpeech)
        case .failure(.singlePassTooLong(let durationMillis, let limitMillis)):
            DiagLog.log("单遍语音 \(durationMillis)ms 超过通知音频安全上限 \(limitMillis)ms，拒绝生成截断音频")
            return .failure(.singlePassTooLong(durationMillis: durationMillis, limitMillis: limitMillis))
        }
        if fit.removedRepeats > 0 {
            DiagLog.log("提示音超过 \(fit.limitMillis / 1000) 秒安全阈值：整遍移除 \(fit.removedRepeats) 遍，保留 \(fit.keptRepeats)/\(fit.requestedRepeats) 遍，时长 \(fit.durationMillis)ms")
        }

        // 响度增强（渲染时叠加增益，对应 Android LoudnessEnhancer）。
        // 手册 §9.7：保存增强前后峰值/RMS/削波统计便于诊断；只测量不扩 DSP——
        // 是否引入软限幅须以真机听感为准，默认增强关闭，不得自动改系统音量。
        var finalSamples = fit.samples
        if settings.loudnessGainMb > 0 {
            let db = Double(settings.loudnessGainMb) / 100.0
            let before = PcmKit.stats(finalSamples)
            finalSamples = PcmKit.applyGainDb(finalSamples, gainDb: db)
            let after = PcmKit.stats(finalSamples)
            DiagLog.log("响度增强 +\(db)dB 已在渲染时叠加：增强前[\(PcmKit.statsSummary(before))]→增强后[\(PcmKit.statsSummary(after))]")
        }

        // 命名空间 + 内容哈希版本化文件名（防止覆盖仍被旧通知引用的文件）。
        let fileName: String
        switch purpose {
        case .item(let itemId):
            fileName = SoundNaming.chimeFileName(itemId: itemId, samples: finalSamples, sampleRate: baseRate)
        case .scheduledTest:
            fileName = SoundNaming.testFileName(samples: finalSamples, sampleRate: baseRate)
        case .preview:
            fileName = SoundNaming.previewFileName(samples: finalSamples, sampleRate: baseRate)
        }
        guard let url = Self.soundsDirectory()?.appendingPathComponent(fileName) else {
            DiagLog.log("无法访问提示音目录，渲染中止")
            return .failure(.directoryUnavailable)
        }

        // 写入前校验 WAV 头：采样率/声道/位深/帧数/文件大小必须与 PCM 完全一致。
        let wavData = PcmKit.encodeWav(finalSamples, sampleRate: baseRate)
        guard let expectedInfo = PcmKit.inspectWav(wavData),
              expectedInfo.formatTag == 1,
              expectedInfo.channels == 1,
              expectedInfo.bitsPerSample == 16,
              expectedInfo.sampleRate == baseRate,
              expectedInfo.frameCount == finalSamples.count,
              expectedInfo.fileByteCount == 44 + finalSamples.count * 2 else {
            DiagLog.log("WAV 写入前自检失败：文件头与 PCM 参数不一致")
            return .failure(.wavCheckFailed("写入前文件头与 PCM 参数不一致"))
        }
        do {
            try wavData.write(to: url, options: .atomic)
        } catch {
            DiagLog.log("WAV 写入失败：\(error)")
            return .failure(.writeFailed(error.localizedDescription))
        }
        // 写入后读回校验（防止磁盘写入截断或旧缓存残留）：结构 + 字节完全一致。
        guard let onDisk = try? Data(contentsOf: url),
              let diskInfo = PcmKit.inspectWav(onDisk),
              diskInfo == expectedInfo,
              onDisk == wavData else {
            DiagLog.log("WAV 落盘校验失败：读回的文件头/长度/字节与预期不一致")
            return .failure(.wavCheckFailed("落盘读回校验不一致"))
        }
        let durationMillis = PcmSound(samples: finalSamples, sampleRate: baseRate).durationMillis
        let finalStats = PcmKit.stats(finalSamples)
        DiagLog.log("已渲染 \(fileName)：\(baseRate)Hz，1 声道，16bit，\(finalSamples.count) 采样，时长 \(durationMillis)ms（<\(ChimeSettings.safeNotificationSoundSeconds)s 安全阈值），文件 \(onDisk.count) 字节，保留 \(fit.keptRepeats)/\(fit.requestedRepeats) 遍，最终[\(PcmKit.statsSummary(finalStats))]")
        return .success(RenderedChime(soundFileName: fileName,
                                      durationMillis: durationMillis,
                                      sampleRate: baseRate,
                                      byteCount: onDisk.count,
                                      repeatCount: fit.keptRepeats,
                                      removedRepeats: fit.removedRepeats))
    }

    /// 单段文本 → PCM（AVSpeechSynthesizer.write 离线渲染，多 Buffer 收集）。
    /// 每次合成使用独立的 AVSpeechSynthesizer 会话：超时/取消调用的 stopSpeaking 只影响本次会话，
    /// 不会误停后续合成。
    ///
    /// 冷启动容错：新装设备或刚启动的模拟器首次调用系统语音服务时，中文语音资源加载可能超过单次超时
    ///（真机冷启动或 CI 模拟器上可超过 12s，而预热后的合成通常 < 1s）。首次超时后用全新会话自动重试一次，
    /// 取消/失败不重试；重试仍超时则如实返回 `.timedOut`，由上层提示用户。
    @MainActor
    private func synthesize(text: String, rateMultiplier: Double) async -> SpeechRenderResult {
        let first = await synthesizeOnce(text: text, rateMultiplier: rateMultiplier)
        guard case .timedOut = first, !Task.isCancelled else { return first }
        DiagLog.log("TTS 首次合成超时（单次 \(Int(SpeechRenderSession.defaultTimeoutSeconds))s），冷启动自动重试一次：\(text.prefix(12))…")
        return await synthesizeOnce(text: text, rateMultiplier: rateMultiplier)
    }

    /// 单次合成会话（不做重试）：每次使用独立的 AVSpeechSynthesizer 与会话封装。
    @MainActor
    private func synthesizeOnce(text: String, rateMultiplier: Double) async -> SpeechRenderResult {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        // AVSpeech 语速：0.5 = 正常语速；线性映射倍率（0.85x → 0.425）。
        let mapped = Float(0.5 * max(0.05, min(2.0, rateMultiplier)))
        utterance.rate = min(max(mapped, AVSpeechUtteranceMinimumSpeechRate),
                             AVSpeechUtteranceMaximumSpeechRate)
        let session = SpeechRenderSession(synthesizer: AVSpeechSynthesizer(), utterance: utterance)
        return await session.run()
    }

    /// AVAudioPCMBuffer → 单声道 Int16。
    /// 正确处理交错/非交错数据（交错时全部声道样本都在 channel[0] 里按帧步进），
    /// 支持 float32 / int16 / int32 三种常见 PCM 格式；不支持的格式返回 nil（由调用方明确报错）。
    static func pcm16Samples(from buffer: AVAudioPCMBuffer) -> [Int16]? {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return [] }
        let fmt = buffer.format
        let channels = Int(fmt.channelCount)
        guard channels >= 1 else { return nil }
        let interleaved = fmt.isInterleaved
        var out = [Int16](repeating: 0, count: frames)

        func clampSample(_ v: Double) -> Int16 {
            let r = v.rounded()
            if r > 32767 { return 32767 }
            if r < -32768 { return -32768 }
            return Int16(r)
        }

        switch fmt.commonFormat {
        case .pcmFormatFloat32:
            guard let data = buffer.floatChannelData else { return nil }
            if channels == 1 {
                let src = data[0]
                for i in 0..<frames { out[i] = clampSample(Double(src[i]) * 32767.0) }
            } else if interleaved {
                let src = data[0]
                for i in 0..<frames {
                    let base = i * channels
                    var sum = 0.0
                    for c in 0..<channels { sum += Double(src[base + c]) }
                    out[i] = clampSample(sum / Double(channels) * 32767.0)
                }
            } else {
                for i in 0..<frames {
                    var sum = 0.0
                    for c in 0..<channels { sum += Double(data[c][i]) }
                    out[i] = clampSample(sum / Double(channels) * 32767.0)
                }
            }
        case .pcmFormatInt16:
            guard let data = buffer.int16ChannelData else { return nil }
            if channels == 1 {
                let src = data[0]
                for i in 0..<frames { out[i] = src[i] }
            } else if interleaved {
                let src = data[0]
                for i in 0..<frames {
                    let base = i * channels
                    var sum = 0
                    for c in 0..<channels { sum += Int(src[base + c]) }
                    out[i] = Int16(clamping: sum / channels)
                }
            } else {
                for i in 0..<frames {
                    var sum = 0
                    for c in 0..<channels { sum += Int(data[c][i]) }
                    out[i] = Int16(clamping: sum / channels)
                }
            }
        case .pcmFormatInt32:
            guard let data = buffer.int32ChannelData else { return nil }
            let scale = 1.0 / 65536.0
            if channels == 1 {
                let src = data[0]
                for i in 0..<frames { out[i] = clampSample(Double(src[i]) * scale) }
            } else if interleaved {
                let src = data[0]
                for i in 0..<frames {
                    let base = i * channels
                    var sum = 0.0
                    for c in 0..<channels { sum += Double(src[base + c]) }
                    out[i] = clampSample(sum / Double(channels) * scale)
                }
            } else {
                for i in 0..<frames {
                    var sum = 0.0
                    for c in 0..<channels { sum += Double(data[c][i]) }
                    out[i] = clampSample(sum / Double(channels) * scale)
                }
            }
        default:
            return nil
        }
        return out
    }

    /// 通知提示音目录（Library/Sounds，不存在则创建）。
    static func soundsDirectory() -> URL? {
        guard let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("Sounds", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                DiagLog.log("Library/Sounds 创建失败：\(error)")
                return nil
            }
        }
        return dir
    }

    /// 清理 Library/Sounds 下本应用命名空间内未被引用的旧文件（手册 §6）：
    /// 仅删除 `chime-` / `test-` / `preview-` 命名空间中不在 keep 集合里的文件；
    /// 对被引用但磁盘缺失（或小于等于 44 字节 WAV 头）的文件与删除失败逐条记录诊断。
    @discardableResult
    static func cleanupSounds(keeping keep: Set<String>) -> SoundCleanupReport {
        var report = SoundCleanupReport()
        guard let dir = soundsDirectory() else {
            report.failed["<Library/Sounds>"] = "无法访问提示音目录"
            return report
        }
        let allFiles: [String]
        do {
            allFiles = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        } catch {
            DiagLog.log("读取提示音目录失败：\(error)")
            report.failed["<Library/Sounds>"] = error.localizedDescription
            return report
        }
        // 有效文件 = 本应用命名空间且文件大小 > 44 字节（空/损坏 WAV 不算有效存在）。
        let validOwned = allFiles.filter { name in
            guard SoundNaming.isOwnedSoundFile(name) else { return false }
            let path = dir.appendingPathComponent(name).path
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = attrs[.size] as? NSNumber else { return false }
            return size.intValue > 44
        }
        report.missingReferenced = SoundLifecycle.missingReferenced(existingValidFiles: validOwned, referenced: keep)
        for name in report.missingReferenced {
            DiagLog.log("诊断：被通知引用的音频文件 \(name) 在磁盘上不存在、为空或损坏")
        }
        for name in SoundLifecycle.deletableFiles(allFiles: allFiles, referenced: keep) {
            let url = dir.appendingPathComponent(name)
            do {
                try FileManager.default.removeItem(at: url)
                report.removed.append(name)
            } catch {
                DiagLog.log("清理音频文件 \(name) 失败：\(error)")
                report.failed[name] = error.localizedDescription
            }
        }
        if !report.removed.isEmpty {
            DiagLog.log("音频生命周期清理：删除 \(report.removed.count) 个未被引用文件（\(report.removed.joined(separator: ", "))）")
        }
        return report
    }
}

/// 单次离线合成的会话封装：管理 `AVSpeechSynthesizer.write` 的多 Buffer 回调、
/// 结束标记、超时、取消与一次性完成门闸。
///
/// 线程模型：`write` 的回调在任意线程到达；所有 collector 访问都在 `lock` 内，
/// 完成门闸保证 continuation 只恢复一次；完成/失败/超时/取消后到达的迟到回调直接丢弃。
final class SpeechRenderSession: @unchecked Sendable {

    /// 单段合成最长等待时间（秒）。
    static let defaultTimeoutSeconds: TimeInterval = 12

    private let lock = NSLock()
    private let collector = SpeechBufferCollector()
    private let gate = SpeechCompletionGate()
    private let synthesizer: AVSpeechSynthesizer
    private let utterance: AVSpeechUtterance
    private let timeoutSeconds: TimeInterval
    private var timeoutWorkItem: DispatchWorkItem?
    private var continuation: CheckedContinuation<SpeechRenderResult, Never>?

    init(synthesizer: AVSpeechSynthesizer, utterance: AVSpeechUtterance,
         timeoutSeconds: TimeInterval = SpeechRenderSession.defaultTimeoutSeconds) {
        self.synthesizer = synthesizer
        self.utterance = utterance
        self.timeoutSeconds = timeoutSeconds
    }

    @MainActor
    func run() async -> SpeechRenderResult {
        if Task.isCancelled { return .cancelled }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<SpeechRenderResult, Never>) in
                lock.lock()
                if gate.isCompleted {
                    lock.unlock()
                    cont.resume(returning: .cancelled)
                    return
                }
                continuation = cont
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    if self.finish(.timedOut) {
                        self.stopSynthesis()
                    }
                }
                timeoutWorkItem = item
                lock.unlock()
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutSeconds, execute: item)
                synthesizer.write(utterance) { [weak self] buffer in
                    self?.handle(buffer)
                }
            }
        } onCancel: {
            if self.finish(.cancelled) {
                self.stopSynthesis()
            }
        }
    }

    /// 同步取消（供外部主动取消时使用）。
    func cancel() {
        if finish(.cancelled) {
            stopSynthesis()
        }
    }

    /// 停止本次会话的合成器（回到主线程调用，避免跨线程操作 AVSpeechSynthesizer）。
    private func stopSynthesis() {
        let synth = synthesizer
        DispatchQueue.main.async {
            synth.stopSpeaking(at: .immediate)
        }
    }

    private func handle(_ buffer: AVAudioBuffer) {
        lock.lock()
        let stopped = collector.isFinished
        lock.unlock()
        if stopped { return } // 完成/失败/超时/取消后的迟到回调：不再写入

        guard let pcm = buffer as? AVAudioPCMBuffer else {
            finish(.failed("TTS 回调对象不是 AVAudioPCMBuffer"))
            return
        }
        let frames = Int(pcm.frameLength)
        if frames == 0 {
            // 零帧缓冲：结束标记（或前置格式空包，由 collector 判定）。
            lock.lock()
            let result = collector.handleZeroFrameBuffer()
            lock.unlock()
            if let result { finish(result) }
            return
        }

        let fmt = pcm.format
        guard fmt.sampleRate > 0, fmt.channelCount >= 1 else {
            finish(.failed("TTS 回调音频格式非法（采样率 \(fmt.sampleRate)，声道 \(fmt.channelCount)）"))
            return
        }
        guard let samples = SpeechRenderer.pcm16Samples(from: pcm), !samples.isEmpty else {
            finish(.failed("TTS 回调音频格式不受支持（format=\(fmt.commonFormat.rawValue)，\(fmt.channelCount)ch，\(Int(fmt.sampleRate))Hz）"))
            return
        }
        let format = SpeechAudioFormat(sampleRate: Int(fmt.sampleRate.rounded()),
                                       channels: Int(fmt.channelCount),
                                       bitsPerSample: 16)
        lock.lock()
        let failure = collector.append(SpeechPcmChunk(samples: samples, format: format))
        lock.unlock()
        if let failure { finish(failure) }
    }

    /// 一次性完成：门闸保证只有第一个终态生效；非成功结果立即释放已收集缓冲。
    /// - Returns: 本次调用是否真正完成了会话（false = 已被更早的终态抢先）。
    @discardableResult
    private func finish(_ result: SpeechRenderResult) -> Bool {
        var cont: CheckedContinuation<SpeechRenderResult, Never>?
        var item: DispatchWorkItem?
        var won = false
        lock.lock()
        if gate.tryComplete() {
            won = true
            cont = continuation
            continuation = nil
            item = timeoutWorkItem
            timeoutWorkItem = nil
            if case .completed = result {
                // 保留 collector 中的采样供结果使用
            } else {
                collector.discard()
            }
        }
        lock.unlock()
        item?.cancel()
        cont?.resume(returning: result)
        return won
    }
}

/// 渲染所需的设置快照（避免渲染中途设置变化）。
struct RenderSettings {
    var speechRateTwentieths: Int
    var emphasisPauseMs: Int
    var emphasisSlowHundredths: Int
    var repeatCount: Int
    var prefix: String
    var customText: String
    var dingMode: Int
    var loudnessGainMb: Int
    var zoneName: String

    /// 从当前设置读取快照。
    static func current(zoneName: String = "") -> RenderSettings {
        RenderSettings(
            speechRateTwentieths: ChimeSettings.speechRateTwentieths(),
            emphasisPauseMs: ChimeSettings.emphasisPauseMs(),
            emphasisSlowHundredths: ChimeSettings.emphasisSlowHundredths(),
            repeatCount: ChimeSettings.chimeRepeat(),
            prefix: ChimeSettings.prefix(),
            customText: "",
            dingMode: ChimeSettings.dingMode(),
            loudnessGainMb: ChimeSettings.loudnessGainMb(),
            zoneName: zoneName
        )
    }
}
