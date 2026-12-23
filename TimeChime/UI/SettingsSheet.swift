import SwiftUI
import UIKit
import UserNotifications

/// 设置面板（对应 Android `SettingsSheet`，分组与文案保持一致口径）。
struct SettingsSheet: View {
    @EnvironmentObject private var coordinator: ScheduleCoordinator
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var speechRate: Int = ChimeSettings.speechRateTwentieths()
    @State private var emphasisPause: Int = ChimeSettings.emphasisPauseMs()
    @State private var emphasisSlow: Int = ChimeSettings.emphasisSlowHundredths()
    @State private var repeatCount: Int = ChimeSettings.chimeRepeat()
    @State private var prefixText: String = ChimeSettings.prefix()
    @State private var is12Hour: Bool = ChimeSettings.is12HourDisplay()
    @State private var largeFont: Bool = ChimeSettings.isLargeFont()
    @State private var dingMode: Int = ChimeSettings.dingMode()
    @State private var loudness: Int = ChimeSettings.loudnessGainMb()
    @State private var channelMode: Int = ChimeSettings.channelMode().rawValue
    @State private var quietEnabled: Bool = ChimeSettings.isQuietEnabled()
    @State private var quietStartHour: Int = ChimeSettings.quietStart() / 60
    @State private var quietStartMinute: Int = ChimeSettings.quietStart() % 60
    @State private var quietEndHour: Int = ChimeSettings.quietEnd() / 60
    @State private var quietEndMinute: Int = ChimeSettings.quietEnd() % 60
    @State private var useSystemTz: Bool = ChimeSettings.isFollowSystemTimezone()
    @State private var zoneText: String = ChimeSettings.zoneIdText()
    @State private var showDiag = false

    private let commonZones = [
        "Asia/Shanghai", "Asia/Tokyo", "Asia/Seoul", "Asia/Singapore", "Asia/Dubai",
        "Europe/London", "Europe/Paris", "Europe/Berlin", "America/New_York",
        "America/Chicago", "America/Los_Angeles", "Australia/Sydney", "UTC"
    ]

    var body: some View {
        NavigationStack {
            Form {
                speechSection
                dingSection
                channelSection
                if VolumeGuidance.shouldShowGuidance(
                    osMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion) {
                    volumeGuidanceSection
                }
                loudnessSection
                quietSection
                timezoneSection
                displaySection
                diagSection
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showDiag) {
                DiagSheet()
            }
        }
    }

    // MARK: - 播报设置

    private var speechSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("语速")
                    Spacer()
                    Text("\(ChimeSettings.formatSpeechRate(speechRate))x")
                        .foregroundStyle(.tint)
                        .monospacedDigit()
                }
                Slider(value: Binding(
                    get: { Double(speechRate) },
                    set: { speechRate = Int($0.rounded()); apply() }
                ), in: Double(ChimeSettings.minSpeechRateTwentieths)...Double(ChimeSettings.maxSpeechRateTwentieths), step: 1)
                Text("默认 0.85x，比常速慢约 15%，对老人更友好；不同引擎对同一数值的实际放慢幅度不同，以试听为准。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Theme.OptionRow(title: "时间前停顿（整点强调）", options: ChimeSettings.emphasisPauseOptions,
                            selection: Binding(get: { emphasisPause }, set: { emphasisPause = $0; apply() }))
            if emphasisPause > 0 {
                Theme.OptionRow(title: "时间部分放慢", options: ChimeSettings.emphasisSlowOptions,
                                selection: Binding(get: { emphasisSlow }, set: { emphasisSlow = $0; apply() }))
            }
            Stepper("播报次数：\(repeatCount) 遍（遍间约 2 秒）", value: Binding(
                get: { repeatCount },
                set: { repeatCount = $0; apply() }
            ), in: ChimeSettings.minChimeRepeat...ChimeSettings.maxChimeRepeat)
            TextField("播报前缀（可选，如「爸，」）", text: Binding(
                get: { prefixText },
                set: { prefixText = $0; apply() }
            ))
        } header: {
            Text("播报设置")
        }
    }

    // MARK: - 提示音

    private var dingSection: some View {
        Section {
            Picker("提示音", selection: Binding(get: { dingMode }, set: { dingMode = $0; apply() })) {
                Text("关闭").tag(ChimeSettings.dingModeOff)
                Text("立即（先叮咚再播报）").tag(ChimeSettings.dingModeOn)
                Text("提前 10 秒响铃").tag(10)
                Text("提前 30 秒响铃").tag(30)
                Text("提前 60 秒响铃").tag(60)
            }
            .pickerStyle(.menu)
        } header: {
            Text("提示音")
        } footer: {
            Text("「立即」会把叮咚音拼在语音最前；「提前响铃」会在整点前 N 秒先响一次门铃音（iOS 上响一次约 1.75 秒，不循环填满）。")
        }
    }

    // MARK: - 报时通道（手册 §10.4）

    private var channelSection: some View {
        Section {
            Picker("后台报时方式", selection: Binding(
                get: { channelMode },
                set: { channelMode = $0; apply() }
            )) {
                ForEach(ChimeChannelMode.allCases, id: \.rawValue) { mode in
                    Text(mode.displayName).tag(mode.rawValue)
                }
            }
            .pickerStyle(.menu)
        } header: {
            Text("报时通道")
        } footer: {
            Text("普通通知报时通过本地通知播放声音，受通知权限、静音和专注设置影响。闹钟级报时使用系统 AlarmKit（需 iOS 26+），显示系统闹钟界面、可能突破静音或专注设置，频繁报时打扰程度更高，需自行确认后选择。闹钟级能力尚待真机验证，当前选择后仍按普通通知执行，并在日志与提示中如实说明。")
        }
    }

    // MARK: - iOS 27 音量说明（最新复审手册 §6.3：仅说明与系统设置入口，无 App 内假滑块）

    private var volumeGuidanceSection: some View {
        Section {
            Text(VolumeGuidance.guidanceTitle)
                .font(.subheadline.weight(.medium))
            Text(VolumeGuidance.notificationsPathNote)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(VolumeGuidance.alarmKitPathNote)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(VolumeGuidance.shortcutsNote)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let url = URL(string: UIApplication.openSettingsURLString) {
                Button(VolumeGuidance.settingsEntryTitle) {
                    openURL(url)
                }
            }
            Text(VolumeGuidance.settingsEntryNote)
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text(VolumeGuidance.sectionTitle)
        }
    }

    // MARK: - 响度

    private var loudnessSection: some View {
        Section {
            Theme.OptionRow(title: "语音响度增强（实验功能）", options: ChimeSettings.loudnessOptions,
                            selection: Binding(get: { loudness }, set: { loudness = $0; apply() }))
        } header: {
            Text("响度")
        } footer: {
            Text("iOS 上在渲染语音文件时直接叠加增益（+3dB/+6dB），过强会轻微削顶失真，建议试听后选择。")
        }
    }

    // MARK: - 静默时段

    private var quietSection: some View {
        Section {
            Toggle("启用静默时段", isOn: Binding(get: { quietEnabled }, set: { quietEnabled = $0; apply() }))
            if quietEnabled {
                VStack(alignment: .leading, spacing: 4) {
                    Text("开始")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    WheelTimePicker(is12Hour: ChimeSettings.is12HourDisplay(),
                                    hour: $quietStartHour, minute: $quietStartMinute)
                        .frame(maxHeight: 130)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("结束")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    WheelTimePicker(is12Hour: ChimeSettings.is12HourDisplay(),
                                    hour: $quietEndHour, minute: $quietEndMinute)
                        .frame(maxHeight: 130)
                }
            }
        } header: {
            Text("静默时段")
        } footer: {
            Text("静默区间内的报时时刻不会响铃（当前 \(quietRangeText())）。")
        }
    }

    private func quietRangeText() -> String {
        let s = quietStartHour * 60 + quietStartMinute
        let e = quietEndHour * 60 + quietEndMinute
        let is12 = ChimeSettings.is12HourDisplay()
        return "\(ChimeTexts.formatMinuteOfDay(s, is12Hour: is12)) – \(ChimeTexts.formatMinuteOfDay(e, is12Hour: is12))"
    }

    // MARK: - 时区

    private var timezoneSection: some View {
        Section {
            Toggle("跟随系统时区", isOn: Binding(get: { useSystemTz }, set: { useSystemTz = $0; apply() }))
            if !useSystemTz {
                Picker("报时时区", selection: Binding(
                    get: { zoneText },
                    set: { zoneText = $0; apply() }
                )) {
                    ForEach(commonZones, id: \.self) { z in
                        Text("\(ChimeTexts.zoneDisplayName(z))（\(z)）").tag(z)
                    }
                }
                .pickerStyle(.menu)
            }
        } header: {
            Text("时区")
        } footer: {
            Text("关闭「跟随系统」后，报时时刻按固定时区的本地时间解释，出差旅行也按约定时区准点报时。")
        }
    }

    // MARK: - 显示

    private var displaySection: some View {
        Section("显示") {
            Toggle("12 小时制（时段词与播报一致）", isOn: Binding(get: { is12Hour }, set: { is12Hour = $0; apply() }))
            Toggle("大字号", isOn: Binding(get: { largeFont }, set: { largeFont = $0; apply() }))
        }
    }

    // MARK: - 诊断

    private var diagSection: some View {
        Section("通用") {
            HStack {
                Text("通知权限")
                Spacer()
                Text(authText)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("待处理通知")
                Spacer()
                Text("\(coordinator.pendingCount) 条")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Button("查看诊断日志") { showDiag = true }
            Button("版本：\(AppInfo.versionString)") {}
                .disabled(true)
        }
    }

    private var authText: String {
        // 手册 §8：按实际授权 + 声音/时间敏感设置描述，provisional/声音关闭不得写成「已允许」。
        switch coordinator.authAssessment.capability {
        case .fullSound: return "已允许（声音开）"
        case .soundDisabled: return "已允许（声音关，报时可能无声）"
        case .provisionalQuiet: return "临时授权（安静投递）"
        case .blocked: return "已拒绝（去系统设置打开）"
        case .notDetermined: return "未询问"
        case .unknown: return "无法读取"
        }
    }

    /// 设置统一落盘 + 触发去抖重排。
    private func apply() {
        ChimeSettings.setSpeechRate(speechRate)
        ChimeSettings.setEmphasisPauseMs(emphasisPause)
        ChimeSettings.setEmphasisSlowHundredths(emphasisSlow)
        ChimeSettings.setChimeRepeat(repeatCount)
        ChimeSettings.setPrefix(prefixText.trimmingCharacters(in: .whitespaces))
        ChimeSettings.set12HourDisplay(is12Hour)
        ChimeSettings.setLargeFont(largeFont)
        ChimeSettings.setDingMode(dingMode)
        ChimeSettings.setLoudnessGainMb(loudness)
        ChimeSettings.setChannelMode(ChimeChannelMode(rawValue: channelMode) ?? .normalNotification)
        ChimeSettings.setQuietEnabled(quietEnabled)
        ChimeSettings.setQuietRange(start: quietStartHour * 60 + quietStartMinute,
                                    end: quietEndHour * 60 + quietEndMinute)
        ChimeSettings.setTimezone(useSystem: useSystemTz, zoneIdText: zoneText)
        coordinator.settingsChanged()
    }
}

/// 诊断日志查看（对应 Android 诊断页：版本行 + 日志列表 + 清除）。
struct DiagSheet: View {
    @State private var entries: [String] = DiagLog.entries()

    var body: some View {
        NavigationStack {
            List(entries.reversed(), id: \.self) { line in
                Text(line)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            .navigationTitle("诊断日志（\(entries.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismissEnvironment() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("清除") {
                        DiagLog.clear()
                        entries = []
                    }
                }
            }
        }
    }

    private func dismissEnvironment() {}
}

/// 版本信息。
enum AppInfo {
    static let versionString = "iOS 1.0.0 (1) · 数据口径与 Android v5.1.0 对齐"
}
