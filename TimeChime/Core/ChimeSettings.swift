import Foundation

/// 设置存储（移植自 Android `ChimeSettings.kt`，键名与默认值保持一致口径）。
///
/// iOS 平台差异（与 Android 的对照见 README-iOS）：
/// - `autoMaxVolume` / `restoreVolumeAfterChime`：iOS 通知提示音音量跟随系统铃音量，
///   应用无法在通知触发时改系统音量，这两项无对应实现；
/// - 静默时段改为「调度时判定」：落在静默区间内的时刻不排通知（Android 是触发时判定后跳过），
///   用户可见行为一致（静默时段不响）。
enum ChimeSettings {

    static let defaults = UserDefaults.standard

    private static let keyMasterEnabled = "master_enabled"
    private static let keyTzUseSystem = "tz_use_system"
    private static let keyTzId = "tz_zone_id"
    private static let keyQuietEnabled = "quiet_enabled"
    private static let keyQuietStart = "quiet_start"
    private static let keyQuietEnd = "quiet_end"
    private static let keyChimeRepeat = "chime_repeat"
    private static let keyDisplay12H = "display_12_hour"
    private static let keyLargeFont = "large_font"
    private static let keyDingMode = "ding_mode"
    private static let keySpeechRateTwentieths = "speech_rate_twentieths"
    private static let keyEmphasisPauseMs = "emphasis_pause_ms"
    private static let keyEmphasisSlowHundredths = "emphasis_slow_hundredths"
    private static let keyPrefix = "broadcast_prefix"
    private static let keyLoudnessGainMb = "loudness_enhancer_gain_mb"
    private static let keyChannelMode = "alarm_channel_mode"
    private static let keyDataVersion = "data_version"
    private static let keyDiagLog = "diag_log_v1"
    private static let keyMissedRecords = "missed_chime_records_v1"
    private static let keyNextFirePrefix = "next_fire_"

    // ---------- 默认值（与 Android v5.1.0 一致） ----------

    static let defaultQuietStart = 21 * 60
    static let defaultQuietEnd = 6 * 60
    static let defaultChimeRepeat = 2
    static let minChimeRepeat = 1
    static let maxChimeRepeat = 5
    static let defaultSpeechRateTwentieths = 17 // 0.85x
    static let minSpeechRateTwentieths = 4
    static let maxSpeechRateTwentieths = 30
    static let emphasisPauseOff = 0
    static let emphasisPauseRecommendedMs = 400
    static let emphasisPauseDefaultMs = emphasisPauseOff
    static let emphasisSlowDefaultHundredths = 85
    /// 提示音模式：-1 关闭，0 立即（先叮咚再语音），>0 提前 N 秒响铃。
    static let dingModeOff = -1
    static let dingModeOn = 0
    static let defaultDingMode = dingModeOn
    static let maxDingAdvanceSeconds = 120
    /// iOS 本地通知自定义提示音的系统硬上限（秒）：仅作参考，**不当作可用边界**。
    static let maxNotificationSoundSeconds = 30
    /// 通知音频安全阈值（秒）：渲染结果必须严格小于该值（手册 §7：留安全余量，目标 < 29 秒）。
    static let safeNotificationSoundSeconds = 29

    /// 停顿档位（毫秒）：关闭/0.2s/0.4s(推荐)/0.6s/0.8s/1.0s。
    static let emphasisPauseOptions: [(Int, String)] = [
        (0, "关闭"), (200, "0.2 秒"), (400, "0.4 秒（推荐）"),
        (600, "0.6 秒"), (800, "0.8 秒"), (1000, "1.0 秒")
    ]
    /// 时间放慢档位（百分之一）。
    static let emphasisSlowOptions: [(Int, String)] = [
        (85, "放慢 15%（推荐）"), (75, "放慢 25%")
    ]
    /// 响度档位（mB，1dB=100mB）。
    static let loudnessOptions: [(Int, String)] = [
        (0, "关闭（默认）"), (300, "轻度增强（+3dB）"), (600, "增强（+6dB）")
    ]

    // ---------- 读写 ----------

    static func isMasterEnabled(_ d: UserDefaults = defaults) -> Bool {
        d.object(forKey: keyMasterEnabled) == nil ? true : d.bool(forKey: keyMasterEnabled)
    }
    static func setMasterEnabled(_ v: Bool, _ d: UserDefaults = defaults) { d.set(v, forKey: keyMasterEnabled) }

    static func isFollowSystemTimezone(_ d: UserDefaults = defaults) -> Bool {
        d.object(forKey: keyTzUseSystem) == nil ? true : d.bool(forKey: keyTzUseSystem)
    }
    static func zoneIdText(_ d: UserDefaults = defaults) -> String { d.string(forKey: keyTzId) ?? "" }

    /// 固定时区模式返回所选时区；跟随系统模式（或配置非法）返回 nil。
    /// 通知触发器据此区分两种模式：固定模式显式写入 TimeZone，跟随模式留空由系统动态解析。
    static func fixedZone(_ d: UserDefaults = defaults) -> TimeZone? {
        if isFollowSystemTimezone(d) { return nil }
        let text = zoneIdText(d)
        guard !text.isEmpty, let tz = TimeZone(identifier: text) else { return nil }
        return tz
    }

    /// 当前生效时区：跟随系统 → TimeZone.current；固定 → 配置的 ID（非法回退当前）。
    static func zone(_ d: UserDefaults = defaults) -> TimeZone {
        fixedZone(d) ?? .current
    }

    static func setTimezone(useSystem: Bool, zoneIdText text: String, _ d: UserDefaults = defaults) {
        d.set(useSystem, forKey: keyTzUseSystem)
        d.set(text, forKey: keyTzId)
    }

    static func isQuietEnabled(_ d: UserDefaults = defaults) -> Bool {
        d.object(forKey: keyQuietEnabled) == nil ? true : d.bool(forKey: keyQuietEnabled)
    }
    static func setQuietEnabled(_ v: Bool, _ d: UserDefaults = defaults) { d.set(v, forKey: keyQuietEnabled) }

    static func quietStart(_ d: UserDefaults = defaults) -> Int { d.integer(forKey: keyQuietStart) == 0 && d.object(forKey: keyQuietStart) == nil ? defaultQuietStart : d.integer(forKey: keyQuietStart) }
    static func quietEnd(_ d: UserDefaults = defaults) -> Int { d.object(forKey: keyQuietEnd) == nil ? defaultQuietEnd : d.integer(forKey: keyQuietEnd) }
    static func setQuietRange(start: Int, end: Int, _ d: UserDefaults = defaults) {
        d.set(start, forKey: keyQuietStart)
        d.set(end, forKey: keyQuietEnd)
    }

    static func chimeRepeat(_ d: UserDefaults = defaults) -> Int {
        d.object(forKey: keyChimeRepeat) == nil ? defaultChimeRepeat : d.integer(forKey: keyChimeRepeat)
    }
    static func setChimeRepeat(_ v: Int, _ d: UserDefaults = defaults) {
        d.set(min(maxChimeRepeat, max(minChimeRepeat, v)), forKey: keyChimeRepeat)
    }

    static func is12HourDisplay(_ d: UserDefaults = defaults) -> Bool {
        d.object(forKey: keyDisplay12H) == nil ? false : d.bool(forKey: keyDisplay12H)
    }
    static func set12HourDisplay(_ v: Bool, _ d: UserDefaults = defaults) { d.set(v, forKey: keyDisplay12H) }

    static func isLargeFont(_ d: UserDefaults = defaults) -> Bool {
        d.object(forKey: keyLargeFont) == nil ? false : d.bool(forKey: keyLargeFont)
    }
    static func setLargeFont(_ v: Bool, _ d: UserDefaults = defaults) { d.set(v, forKey: keyLargeFont) }

    /// 提示音模式：-1 关闭 / 0 立即 / >0 提前 N 秒响铃。
    static func dingMode(_ d: UserDefaults = defaults) -> Int {
        d.object(forKey: keyDingMode) == nil ? defaultDingMode : d.integer(forKey: keyDingMode)
    }
    static func setDingMode(_ v: Int, _ d: UserDefaults = defaults) { d.set(v, forKey: keyDingMode) }

    /// 提前响铃秒数（模式为提前时 >0，否则 0）。
    static func dingLeadSeconds(_ d: UserDefaults = defaults) -> Int {
        let m = dingMode(d)
        return m > 0 ? m : 0
    }

    static func speechRateTwentieths(_ d: UserDefaults = defaults) -> Int {
        let raw = d.object(forKey: keySpeechRateTwentieths) == nil
            ? defaultSpeechRateTwentieths : d.integer(forKey: keySpeechRateTwentieths)
        return clampSpeechRateTwentieths(raw)
    }
    static func setSpeechRate(_ twentieths: Int, _ d: UserDefaults = defaults) {
        d.set(clampSpeechRateTwentieths(twentieths), forKey: keySpeechRateTwentieths)
    }
    static func clampSpeechRateTwentieths(_ twentieths: Int) -> Int {
        min(maxSpeechRateTwentieths, max(minSpeechRateTwentieths, twentieths))
    }
    /// 语速倍率（0.2–1.5）。
    static func speechRate(_ twentieths: Int) -> Double { Double(twentieths) / 20.0 }
    /// 展示文本：整 0.1 档一位小数，0.05 档两位。
    static func formatSpeechRate(_ twentieths: Int) -> String {
        let tw = clampSpeechRateTwentieths(twentieths)
        return tw % 2 == 0
            ? String(format: "%.1f", Double(tw) / 20.0)
            : String(format: "%.2f", Double(tw) / 20.0)
    }

    static func emphasisPauseMs(_ d: UserDefaults = defaults) -> Int {
        d.object(forKey: keyEmphasisPauseMs) == nil ? emphasisPauseDefaultMs : d.integer(forKey: keyEmphasisPauseMs)
    }
    static func setEmphasisPauseMs(_ v: Int, _ d: UserDefaults = defaults) { d.set(v, forKey: keyEmphasisPauseMs) }

    static func emphasisSlowHundredths(_ d: UserDefaults = defaults) -> Int {
        d.object(forKey: keyEmphasisSlowHundredths) == nil ? emphasisSlowDefaultHundredths : d.integer(forKey: keyEmphasisSlowHundredths)
    }
    static func setEmphasisSlowHundredths(_ v: Int, _ d: UserDefaults = defaults) { d.set(v, forKey: keyEmphasisSlowHundredths) }

    static func prefix(_ d: UserDefaults = defaults) -> String { d.string(forKey: keyPrefix) ?? "" }
    static func setPrefix(_ v: String, _ d: UserDefaults = defaults) { d.set(v, forKey: keyPrefix) }

    /// 响度增强档位（mB）：0 关闭 / 300 = +3dB / 600 = +6dB（渲染时叠加增益）。
    static func loudnessGainMb(_ d: UserDefaults = defaults) -> Int {
        d.object(forKey: keyLoudnessGainMb) == nil ? 0 : d.integer(forKey: keyLoudnessGainMb)
    }
    static func setLoudnessGainMb(_ v: Int, _ d: UserDefaults = defaults) { d.set(v, forKey: keyLoudnessGainMb) }

    /// 报时后台通道模式（手册 §10.4）：默认普通通知；闹钟级需用户明确选择，
    /// 且在 AlarmKit 真机验证清单完成前实际仍按普通通知执行（见 AlarmKitScheduler）。
    static func channelMode(_ d: UserDefaults = defaults) -> ChimeChannelMode {
        let raw = d.object(forKey: keyChannelMode) == nil
            ? ChimeChannelMode.normalNotification.rawValue : d.integer(forKey: keyChannelMode)
        return ChimeChannelMode(rawValue: raw) ?? .normalNotification
    }
    static func setChannelMode(_ mode: ChimeChannelMode, _ d: UserDefaults = defaults) {
        d.set(mode.rawValue, forKey: keyChannelMode)
    }

    static func dataVersion(_ d: UserDefaults = defaults) -> Int {
        d.object(forKey: keyDataVersion) == nil ? 1 : d.integer(forKey: keyDataVersion)
    }

    // ---------- 漏报审计记录（对应 Android next_fire_<id>） ----------

    static func nextFireKey(_ id: Int64) -> String { keyNextFirePrefix + String(id) }
    static func nextFire(for id: Int64, _ d: UserDefaults = defaults) -> Int64 {
        let v = d.double(forKey: nextFireKey(id))
        return v > 0 ? Int64(v) : 0
    }
    static func setNextFire(_ millis: Int64, for id: Int64, _ d: UserDefaults = defaults) {
        d.set(Double(millis), forKey: nextFireKey(id))
    }
    static func removeNextFire(for id: Int64, _ d: UserDefaults = defaults) {
        d.removeObject(forKey: nextFireKey(id))
    }
}
