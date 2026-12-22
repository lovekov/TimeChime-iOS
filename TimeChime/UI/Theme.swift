import SwiftUI

/// 通用界面组件（对应 Android 的玻璃卡片/行组件的 iOS 原生表达）。
enum Theme {
    /// 卡片容器。
    struct Card<Content: View>: View {
        let content: Content
        init(@ViewBuilder content: () -> Content) {
            self.content = content()
        }
        var body: some View {
            content
                .padding(16)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    /// 设置行（图标 + 标题 + 值/控件）。
    struct Row<Trailing: View>: View {
        let icon: String
        let title: String
        var subtitle: String? = nil
        @ViewBuilder var trailing: Trailing

        var body: some View {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .frame(width: 26)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let subtitle {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                trailing
            }
        }
    }

    /// 星期选择 chip（对应 Android 的启用日快捷项）。
    struct DayChip: View {
        let name: String
        let selected: Bool
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                Text(name)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(selected ? Color.accentColor.opacity(0.22) : Color(.secondarySystemFill),
                                in: Capsule())
                    .overlay(Capsule().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1))
                    .foregroundStyle(selected ? Color.accentColor : .primary)
            }
            .buttonStyle(.plain)
        }
    }

    /// 档位选择行（横排分段按钮，对应 Android 的选项弹窗）。
    struct OptionRow: View {
        let title: String
        let options: [(Int, String)]
        @Binding var selection: Int

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.subheadline)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(options, id: \.0) { value, label in
                            Button {
                                selection = value
                            } label: {
                                Text(label)
                                    .font(.footnote)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(selection == value
                                                ? Color.accentColor.opacity(0.22)
                                                : Color(.secondarySystemFill),
                                                in: Capsule())
                                    .overlay(Capsule().strokeBorder(selection == value ? Color.accentColor : .clear, lineWidth: 1))
                                    .foregroundStyle(selection == value ? Color.accentColor : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}
