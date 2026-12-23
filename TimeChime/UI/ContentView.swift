import AVFoundation
import SwiftUI

/// 主界面（对应 Android `MainActivity` 的老人友好大字版布局）：
/// 顶部状态卡（总开关/下次报时/通知权限）、报时列表、底部添加栏、设置入口、测试报时。
struct ContentView: View {
    @EnvironmentObject private var coordinator: ScheduleCoordinator
    @Environment(\.scenePhase) private var scenePhase

    @State private var showEditor = false
    @State private var editingItem: ChimeItem?
    @State private var showBatch = false
    @State private var showSettings = false
    @State private var nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
    @State private var nextRefresh = Date()
    @State private var countdownTimer: Timer?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    statusCard
                    if !coordinator.missedRecords.isEmpty {
                        missedCard
                    }
                    if coordinator.authAssessment.capability == .blocked
                        || coordinator.authAssessment.capability == .notDetermined
                        || coordinator.authAssessment.capability == .unknown {
                        permissionCard
                    }
                    if coordinator.masterEnabled, needsAuthWarningCard {
                        authWarningCard
                    }
                    itemsCard
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 90)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("准点报时")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    testChimeMenu
                }
            }
            .safeAreaInset(edge: .bottom) {
                addBar
            }
            .sheet(isPresented: $showEditor, onDismiss: { editingItem = nil }) {
                ItemEditorSheet(item: editingItem)
                    .environmentObject(coordinator)
            }
            .sheet(isPresented: $showBatch) {
                BatchAddSheet()
                    .environmentObject(coordinator)
            }
            .sheet(isPresented: $showSettings) {
                SettingsSheet()
                    .environmentObject(coordinator)
            }
            .onAppear {
                startCountdownTimer()
            }
            .onDisappear {
                countdownTimer?.invalidate()
            }
            .alert("提示", isPresented: Binding(
                get: { coordinator.lastError != nil },
                set: { if !$0 { coordinator.lastError = nil } }
            )) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text(coordinator.lastError ?? "")
            }
        }
    }

    // MARK: - 状态卡

    private var statusCard: some View {
        Theme.Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("报时总开关", systemImage: "bell.badge")
                        .font(.headline)
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { coordinator.masterEnabled },
                        set: { coordinator.toggleMaster($0) }
                    ))
                    .labelsHidden()
                    .accessibilityLabel("报时总开关")
                }
                Divider()
                if coordinator.masterEnabled, let next = coordinator.nextUpcoming() {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("下次报时")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text(ChimeTexts.formatDisplayTime(hour: next.item.hour, minute: next.item.minute,
                                                              is12Hour: ChimeSettings.is12HourDisplay()))
                                .font(.system(size: 44, weight: .bold, design: .rounded))
                                .contentTransition(.numericText())
                            Text("\(next.item.daysDisplayText()) · \(ChimeTexts.dayLabel(nowMillis: nowMillis, triggerMillis: next.atMillis, zone: ChimeSettings.zone()))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(ChimeTexts.countdownText(nowMillis: nowMillis, targetMillis: next.atMillis))
                            .font(.subheadline)
                            .foregroundStyle(.tint)
                    }
                } else if !coordinator.masterEnabled {
                    Text("报时已关闭")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 8)
                } else if coordinator.items.isEmpty {
                    Text("还没有报时计划，点下方「添加报时」开始")
                        .foregroundStyle(.secondary)
                } else {
                    // 有计划但当前没有任何「会真正生成通知」的触发（如计划全部落在静默时段内）。
                    Text("当前时段没有生效的报时计划（静默时段内的计划不触发）")
                        .foregroundStyle(.secondary)
                }
                if coordinator.masterEnabled, !coordinator.failedItemIds.isEmpty {
                    Divider()
                    Label("有 \(coordinator.failedItemIds.count) 条报时未成功安排系统通知，点此查看原因",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .onTapGesture {
                            coordinator.lastError = coordinator.lastScheduleReport?.summaryText()
                                ?? "部分报时未能安排系统通知"
                        }
                }
            }
        }
    }

    // MARK: - 漏报卡

    private var missedCard: some View {
        let confirmed = coordinator.missedRecords.filter { $0.status == .confirmed }
        let possibly = coordinator.missedRecords.filter { $0.status == .possibly }
        let title: String = {
            if !confirmed.isEmpty && !possibly.isEmpty {
                return "确定漏报 \(confirmed.count) 条 · 可能漏报 \(possibly.count) 条"
            }
            if !confirmed.isEmpty { return "确定漏报 \(confirmed.count) 条" }
            return "可能漏报 \(possibly.count) 条（证据不足，未确认）"
        }()
        return Theme.Card {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: "exclamationmark.triangle")
                    .font(.headline)
                    .foregroundStyle(.orange)
                ForEach(coordinator.missedRecords.suffix(3)) { record in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("· [\(record.status.displayName)] \(record.summary)（\(ChimeTexts.formatMinuteOfDay(minuteOfDay(from: record.scheduledAtMillis), is12Hour: ChimeSettings.is12HourDisplay()))）")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text(record.evidence)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                    }
                }
                HStack {
                    Button("知道了，全部已读") {
                        MissedChimeStore.clear()
                        coordinator.missedRecords = []
                        coordinator.clearDeliveredNotifications()
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func minuteOfDay(from millis: Int64) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = ChimeSettings.zone()
        let comps = cal.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: Double(millis) / 1000))
        return (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
    }

    // MARK: - 权限卡

    /// 需要提示授权受限（provisional / 声音被关闭 / 时间敏感关闭等）但不阻断调度。
    private var needsAuthWarningCard: Bool {
        let a = coordinator.authAssessment
        switch a.capability {
        case .provisionalQuiet, .soundDisabled:
            return true
        case .fullSound, .blocked, .notDetermined, .unknown:
            return !a.warnings.isEmpty
        }
    }

    private var permissionCard: some View {
        let a = coordinator.authAssessment
        return Theme.Card {
            VStack(alignment: .leading, spacing: 8) {
                Label(a.title, systemImage: a.capability == .blocked ? "bell.slash" : "bell.badge")
                    .font(.headline)
                    .foregroundStyle(a.capability == .blocked ? .red : .orange)
                Text(a.message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if a.shouldRequestPermission {
                    Button("启用报时通知") {
                        Task { await coordinator.requestNotificationPermission() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                if a.requiresSettingsEntry {
                    Button("打开系统设置") { openSystemSettings() }
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    private var authWarningCard: some View {
        let a = coordinator.authAssessment
        return Theme.Card {
            VStack(alignment: .leading, spacing: 8) {
                Label(a.title, systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.orange)
                Text(a.message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                ForEach(a.warnings, id: \.self) { warning in
                    Text("· \(warning)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if a.requiresSettingsEntry {
                    Button("打开系统设置") { openSystemSettings() }
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    // MARK: - 列表

    private var itemsCard: some View {
        Theme.Card {
            VStack(spacing: 0) {
                if coordinator.items.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "clock.badge.plus")
                            .font(.system(size: 40))
                            .foregroundStyle(.tertiary)
                        Text("暂无报时计划")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
                } else {
                    ForEach(coordinator.items) { item in
                        ItemRow(item: item)
                            .contentShape(Rectangle())
                            .onTapGesture { editingItem = item; showEditor = true }
                        if item.id != coordinator.items.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    // MARK: - 底部添加栏

    private var addBar: some View {
        HStack(spacing: 12) {
            Button {
                showBatch = true
            } label: {
                Label("批量添加", systemImage: "list.number")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            Button {
                editingItem = nil
                showEditor = true
            } label: {
                Label("添加报时", systemImage: "plus")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: - 测试报时

    private var testChimeMenu: some View {
        Menu {
            Button {
                Task {
                    let at = await coordinator.scheduleTestChime()
                    if at > 0 {
                        coordinator.lastError = "测试报时已预约：\(ChimeTexts.formatDisplayTime(hour: hourOf(at), minute: minuteOf(at), is12Hour: ChimeSettings.is12HourDisplay()))（\(ChimeTimeMath.formatTestCountdown(triggerAtMillis: at, nowMillis: Int64(Date().timeIntervalSince1970 * 1000)))后）"
                    }
                }
            } label: {
                Label("预约测试报时（约 2 分钟后）", systemImage: "stopwatch")
            }
            if coordinator.testScheduledAt > 0 {
                Button(role: .destructive) {
                    coordinator.cancelTestChime()
                } label: {
                    Label("取消测试预约", systemImage: "xmark.circle")
                }
            }
        } label: {
            Image(systemName: "stopwatch")
        }
        .disabled(!coordinator.masterEnabled)
    }

    private func hourOf(_ millis: Int64) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = ChimeSettings.zone()
        return cal.component(.hour, from: Date(timeIntervalSince1970: Double(millis) / 1000))
    }

    private func minuteOf(_ millis: Int64) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = ChimeSettings.zone()
        return cal.component(.minute, from: Date(timeIntervalSince1970: Double(millis) / 1000))
    }

    private func startCountdownTimer() {
        countdownTimer?.invalidate()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        }
    }
}

// MARK: - 列表行

private struct ItemRow: View {
    @EnvironmentObject private var coordinator: ScheduleCoordinator
    let item: ChimeItem

    var body: some View {
        HStack(spacing: 14) {
            Text(ChimeTexts.formatDisplayTime(hour: item.hour, minute: item.minute,
                                              is12Hour: ChimeSettings.is12HourDisplay()))
                .font(.system(.title2, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .frame(minWidth: 110, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.label.isEmpty
                     ? ChimeTexts.defaultText(hour: item.hour, minute: item.minute,
                                              zoneName: ChimeSettings.isFollowSystemTimezone()
                                              ? "" : ChimeTexts.zoneDisplayName(ChimeSettings.zoneIdText()))
                     : item.label)
                    .font(.subheadline)
                    .lineLimit(1)
                Text(item.daysDisplayText())
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if coordinator.failedItemIds.contains(item.id) {
                    Label("预约未完全生效", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
            // 试听按钮：立即在应用内播放当前渲染效果。
            PreviewButton(item: item)
        }
        .padding(.vertical, 10)
        .swipeActions {
            Button(role: .destructive) {
                coordinator.remove(item)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }
}

/// 行内试听按钮：渲染当前条目的完整提示音并立即播放（对应 Android 试听）。
private struct PreviewButton: View {
    @EnvironmentObject private var coordinator: ScheduleCoordinator
    let item: ChimeItem
    @State private var isPlaying = false

    var body: some View {
        Button {
            guard !isPlaying else { return }
            isPlaying = true
            Task {
                defer { isPlaying = false }
                let zoneName = ChimeSettings.isFollowSystemTimezone()
                    ? "" : ChimeTexts.zoneDisplayName(ChimeSettings.zoneIdText())
                var settings = RenderSettings.current(zoneName: zoneName)
                settings.customText = item.label
                let outcome = await SpeechRenderer().render(hour: item.hour, minute: item.minute,
                                                            settings: settings, purpose: .preview)
                guard case .success(let rendered) = outcome else {
                    if case .failure(let failure) = outcome {
                        coordinator.lastError = "试听失败：\(failure.userMessage)"
                    } else {
                        coordinator.lastError = "试听渲染失败"
                    }
                    return
                }
                PreviewFileTracker.begin(rendered.soundFileName)
                defer { PreviewFileTracker.end(rendered.soundFileName) }
                guard let dir = SpeechRenderer.soundsDirectory() else { return }
                let url = dir.appendingPathComponent(rendered.soundFileName)
                await InAppPlayer.shared.play(url: url)
                // 试听结束：该预览文件已不再使用，交给生命周期清理回收。
                await coordinator.cleanupUnreferencedSounds()
            }
        } label: {
            Image(systemName: isPlaying ? "waveform.circle.fill" : "play.circle")
                .font(.title3)
                .foregroundStyle(.tint)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("试听")
    }
}

/// 应用内播放器（测试/试听共用）。
@MainActor
final class InAppPlayer: ObservableObject {
    static let shared = InAppPlayer()
    private var player: AVAudioPlayer?

    func play(url: URL) async {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, options: [.duckOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            player = try AVAudioPlayer(contentsOf: url)
            player?.play()
            DiagLog.log("应用内播放：\(url.lastPathComponent)")
            // 等待播完（时长上限 30s）。
            if let duration = player?.duration {
                try? await Task.sleep(nanoseconds: UInt64((duration + 0.3) * 1_000_000_000))
            }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            DiagLog.log("应用内播放失败：\(error)")
        }
    }
}
