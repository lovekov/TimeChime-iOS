import SwiftUI

/// 批量添加（对应 Android 批量添加弹窗）：起止时间 + 间隔 + 数量/去重预览。
struct BatchAddSheet: View {
    @EnvironmentObject private var coordinator: ScheduleCoordinator
    @Environment(\.dismiss) private var dismiss

    @State private var startHour = 7
    @State private var startMinute = 0
    @State private var endHour = 20
    @State private var endMinute = 0
    @State private var intervalIndex = 5 // 默认 60 分钟
    @State private var addedCount = 0

    private let intervals: [(Int, String)] = [
        (1, "每 1 分钟"), (5, "每 5 分钟"), (10, "每 10 分钟"),
        (15, "每 15 分钟"), (20, "每 20 分钟"), (30, "每 30 分钟"), (60, "每 60 分钟")
    ]

    private var startMinuteOfDay: Int { startHour * 60 + startMinute }
    private var endMinuteOfDay: Int { endHour * 60 + endMinute }

    private var generated: [(Int, Int)] {
        ChimeTimeMath.generateBulkTimes(startMinute: startMinuteOfDay, endMinute: endMinuteOfDay,
                                        intervalMinutes: intervals[intervalIndex].0)
    }

    private var newCount: Int {
        generated.filter { !ChimeStore.containsTime(coordinator.items, hour: $0.0, minute: $0.1) }.count
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("开始时间") {
                    WheelTimePicker(is12Hour: ChimeSettings.is12HourDisplay(),
                                    hour: $startHour, minute: $startMinute)
                        .listRowInsets(EdgeInsets())
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                Section("结束时间") {
                    WheelTimePicker(is12Hour: ChimeSettings.is12HourDisplay(),
                                    hour: $endHour, minute: $endMinute)
                        .listRowInsets(EdgeInsets())
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                Section("间隔") {
                    Picker("间隔", selection: $intervalIndex) {
                        ForEach(0..<intervals.count, id: \.self) { idx in
                            Text(intervals[idx].1).tag(idx)
                        }
                    }
                    .pickerStyle(.menu)
                }
                Section {
                    Text(previewText)
                        .font(.subheadline)
                } header: {
                    Text("预览")
                } footer: {
                    Text(endMinuteOfDay < startMinuteOfDay
                         ? "结束时间早于开始时间，无法生成。"
                         : "将新增 \(newCount) 条，跳过 \(generated.count - newCount) 条与现有重复的时刻。")
                }
            }
            .navigationTitle("批量添加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加 \(newCount) 条") { save() }
                        .disabled(newCount == 0)
                }
            }
        }
    }

    private var previewText: String {
        ChimeTexts.bulkPreview(generated, is12Hour: ChimeSettings.is12HourDisplay())
    }

    private func save() {
        var added = 0
        for (h, m) in generated {
            if !ChimeStore.containsTime(coordinator.items, hour: h, minute: m) {
                coordinator.items.append(ChimeItem(hour: h, minute: m))
                added += 1
            }
        }
        coordinator.items.sort { $0.minutesOfDay < $1.minutesOfDay }
        addedCount = added
        Task { await coordinator.rescheduleAll(reason: "批量添加") }
        dismiss()
    }
}
