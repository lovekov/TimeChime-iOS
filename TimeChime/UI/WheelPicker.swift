import SwiftUI

/// 时间滚轮（对应 Android `ChimeTimeWheel`/`WheelView` 的 iOS 版）：
/// 自绘小时/分钟滚轮，12 小时制下 0 点显示「凌晨12」、12 点显示「中午12」，
/// 与语音播报完全同口径，消除系统 DatePicker「上午12点」的歧义。
struct WheelTimePicker: View {
    let is12Hour: Bool
    @Binding var hour: Int
    @Binding var minute: Int

    var body: some View {
        HStack(spacing: 0) {
            WheelColumn(labels: ChimeTexts.hourWheelLabels(is12Hour: is12Hour),
                        selection: $hour, width: 110)
            Text("点")
                .font(.headline)
                .frame(width: 30)
            WheelColumn(labels: ChimeTexts.minuteWheelLabels,
                        selection: $minute, width: 84)
            Text("分")
                .font(.headline)
                .frame(width: 30)
        }
        .frame(height: 180)
    }
}

/// 单列滚轮： UIPickerView 封装（惯性滚动 + 选中行放大，行为与 Android 滚轮一致）。
struct WheelColumn: UIViewRepresentable {
    let labels: [String]
    @Binding var selection: Int
    let width: CGFloat

    final class Coordinator: NSObject, UIPickerViewDataSource, UIPickerViewDelegate {
        let labels: [String]
        @Binding var selection: Int
        var suppressCallback = false

        init(labels: [String], selection: Binding<Int>) {
            self.labels = labels
            self._selection = selection
        }

        func numberOfComponents(in pickerView: UIPickerView) -> Int { 1 }
        func pickerView(_ pickerView: UIPickerView, numberOfRowsInComponent component: Int) -> Int {
            // 首尾各加一圈假数据实现无限循环观感：外圈总数 = 100 × rows，初始停在中间圈。
            labels.count * 100
        }

        func pickerView(_ pickerView: UIPickerView, viewForRow row: Int,
                        forComponent component: Int, reusing view: UIView?) -> UIView {
            let label: UILabel = view as? UILabel ?? UILabel()
            label.textAlignment = .center
            label.font = .systemFont(ofSize: 24, weight: .medium)
            label.adjustsFontSizeToFitWidth = true
            label.text = labels[row % labels.count]
            return label
        }

        func pickerView(_ pickerView: UIPickerView, rowHeightForComponent component: Int) -> CGFloat { 40 }

        func pickerView(_ pickerView: UIPickerView, didSelectRow row: Int, inComponent component: Int) {
            let value = row % labels.count
            guard !suppressCallback else { return }
            selection = value
        }

        /// 把无限滚轮的当前行归位到中间圈（避免越滚越远），不触发回调。
        func normalize(_ pickerView: UIPickerView) {
            let rows = labels.count
            let current = pickerView.selectedRow(inComponent: 0)
            let base = rows * 50 + (current % rows)
            if current != base {
                suppressCallback = true
                pickerView.selectRow(base, inComponent: 0, animated: false)
                suppressCallback = false
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(labels: labels, selection: $selection)
    }

    func makeUIView(context: Context) -> UIPickerView {
        let picker = UIPickerView()
        picker.dataSource = context.coordinator
        picker.delegate = context.coordinator
        // 初始定位到中间圈的当前值。
        picker.selectRow(labels.count * 50 + selection, inComponent: 0, animated: false)
        return picker
    }

    func updateUIView(_ picker: UIPickerView, context: Context) {
        let rows = labels.count
        let current = picker.selectedRow(inComponent: 0) % rows
        if current != selection {
            picker.selectRow(rows * 50 + selection, inComponent: 0, animated: true)
        }
    }
}
