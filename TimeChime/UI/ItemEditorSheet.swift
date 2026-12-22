import SwiftUI

/// 添加 / 编辑报时条目（对应 Android `ChimeDialogs` 的添加与编辑弹窗）：
/// 时间滚轮 + 自定义播报文本 + 启用日 chips + 试听，保存前拦截重复时刻。
struct ItemEditorSheet: View {
    @EnvironmentObject private var coordinator: ScheduleCoordinator
    @Environment(\.dismiss) private var dismiss

    /// nil = 新增；非 nil = 编辑该条目。
    let item: ChimeItem?

    @State private var hour: Int
    @State private var minute: Int
    @State private var label: String
    @State private var daysMask: Int

    init(item: ChimeItem?) {
        self.item = item
        _hour = State(initialValue: item?.hour ?? 7)
        _minute = State(initialValue: item?.minute ?? 0)
        _label = State(initialValue: item?.label ?? "")
        _daysMask = State(initialValue: item?.daysOfWeek ?? ChimeItem.allDaysMask)
    }

    private var isEditing: Bool { item != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section("时间") {
                    WheelTimePicker(is12Hour: ChimeSettings.is12HourDisplay(),
                                    hour: $hour, minute: $minute)
                        .listRowInsets(EdgeInsets())
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                Section {
                    TextField("自定义播报文本（可选，留空用默认模板）", text: $label, axis: .vertical)
                        .lineLimit(1...3)
                } header: {
                    Text("播报内容")
                } footer: {
                    Text(previewText)
                }
                Section("启用日") {
                    quickDayButtons
                    dayChips
                }
                Section {
                    Button {
                        Task { await preview() }
                    } label: {
                        Label("试听", systemImage: "play.circle")
                    }
                } footer: {
                    Text("试听会用当前语速/停顿/响度设置渲染一次并立即播放（约几秒）。")
                }
            }
            .navigationTitle(isEditing ? "编辑报时" : "添加报时")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                }
            }
            if isEditing {
                // 编辑态提供删除（对应 Android 长按菜单删除确认）。
                Button(role: .destructive) {
                    if let item {
                        coordinator.remove(item)
                    }
                    dismiss()
                } label: {
                    Label("删除这条报时", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .padding(.bottom, 20)
            }
        }
    }

    private var previewText: String {
        let zoneName = ChimeSettings.isFollowSystemTimezone()
            ? "" : ChimeTexts.zoneDisplayName(ChimeSettings.zoneIdText())
        let raw = label.isEmpty
            ? ChimeTexts.defaultText(hour: hour, minute: minute, zoneName: zoneName)
            : label
        return "播报预览：\(ChimeSettings.prefix())\(raw)"
    }

    private var quickDayButtons: some View {
        HStack(spacing: 8) {
            quickChip("每天", mask: ChimeItem.allDaysMask)
            quickChip("仅工作日", mask: ChimeItem.weekdayMask)
            quickChip("仅周末", mask: ChimeItem.weekendMask)
        }
    }

    private func quickChip(_ name: String, mask: Int) -> some View {
        Button {
            daysMask = mask
        } label: {
            Text(name)
                .font(.footnote)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(daysMask == mask ? Color.accentColor.opacity(0.22) : Color(.secondarySystemFill), in: Capsule())
                .foregroundStyle(daysMask == mask ? Color.accentColor : .primary)
        }
        .buttonStyle(.plain)
    }

    private var dayChips: some View {
        HStack(spacing: 6) {
            ForEach(0..<7, id: \.self) { index in
                Theme.DayChip(name: ChimeItem.dayNames[index],
                              selected: ChimeItem.isEnabledDay(daysMask, index + 1)) {
                    let bit = 1 << index
                    daysMask ^= bit
                    if daysMask == 0 { daysMask = 1 << index } // 至少保留一天
                }
            }
        }
    }

    private func save() {
        var target = item ?? ChimeItem(hour: hour, minute: minute)
        target.hour = hour
        target.minute = minute
        target.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        target.daysOfWeek = daysMask
        if isEditing {
            coordinator.update(target)
        } else {
            coordinator.add(target)
        }
        dismiss()
    }

    private func preview() async {
        let zoneName = ChimeSettings.isFollowSystemTimezone()
            ? "" : ChimeTexts.zoneDisplayName(ChimeSettings.zoneIdText())
        var settings = RenderSettings.current(zoneName: zoneName)
        settings.customText = label
        let outcome = await SpeechRenderer().render(hour: hour, minute: minute,
                                                    settings: settings, purpose: .preview)
        guard case .success(let rendered) = outcome else {
            if case .failure(let failure) = outcome {
                coordinator.lastError = "试听失败：\(failure.userMessage)"
            }
            return
        }
        PreviewFileTracker.begin(rendered.soundFileName)
        defer { PreviewFileTracker.end(rendered.soundFileName) }
        guard let dir = SpeechRenderer.soundsDirectory() else { return }
        await InAppPlayer.shared.play(url: dir.appendingPathComponent(rendered.soundFileName))
        await coordinator.cleanupUnreferencedSounds()
    }
}
