import SwiftUI

/// 编辑报销记录的弹窗。直接导出模型下记录只能由「导出」生成，
/// 本表单只承担编辑，没有新建入口。
struct CreateGroupSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let group: ReimburseGroup
    private let onSave: (String, String, Date) -> Bool

    @State private var title: String
    @State private var reason: String
    @State private var date: Date
    @FocusState private var focusedField: Field?

    private enum Field {
        case title
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isValid: Bool { !trimmedTitle.isEmpty }

    init(group: ReimburseGroup,
         onSave: @escaping (String, String, Date) -> Bool) {
        self.group = group
        self.onSave = onSave
        _title = State(initialValue: group.title)
        _reason = State(initialValue: group.reason)
        _date = State(initialValue: group.date)
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                title: "编辑记录",
                subtitle: "改动后要重新导出",
                systemImage: "pencil.and.outline"
            )

            Form {
                Section {
                    FormFieldRow(title: "名称") {
                        TextField("", text: $title,
                                  prompt: Text("如：3月差旅"))
                            .focused($focusedField, equals: .title)
                    }
                    FormFieldRow(title: "报销事由") {
                        TextField("", text: $reason, axis: .vertical)
                            .lineLimit(2...4)
                    }
                    DatePicker("报销日期", selection: $date,
                               displayedComponents: .date)
                } header: {
                    Label("记录信息", systemImage: "folder.fill")
                }
            }
            .formStyle(.grouped)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()
            HStack {
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存") {
                    if onSave(
                        trimmedTitle,
                        reason.trimmingCharacters(in: .whitespacesAndNewlines),
                        date
                    ) {
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
            }
            .padding(16)
        }
        .frame(width: 440, height: 410)
        .onAppear { focusedField = .title }
    }
}
