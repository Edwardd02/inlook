import SwiftUI
import UniformTypeIdentifiers
import MyMailCore

enum ComposeField: String {
    case from = "发件人", to = "收件人", cc = "抄送", bcc = "密送", subject = "主题", body = "正文"

    static func initial(for kind: ComposeKind) -> ComposeField {
        kind.isReply ? .body : .to
    }

    static func completingAddress(_ value: String) -> String {
        let text = value.trimmingCharacters(in: .whitespaces)
        guard let last = text.last, !",;，；".contains(last) else { return value }
        return text + ", "
    }
}

/// One editor for the reading pane and detached compose windows. The model outlives the view.
struct ComposeView: View {
    @Environment(AppModel.self) private var model
    @Bindable var editor: ComposeModel
    let inline: Bool

    @FocusState private var focus: ComposeField?
    @State private var selection: TextSelection?
    @State private var expanded = false
    @State private var choosingFiles = false

    private var showCC: Bool { expanded || focus == .cc || !editor.draft.cc.isEmpty }
    private var showBCC: Bool { expanded || focus == .bcc || !editor.draft.bcc.isEmpty }
    private var incompleteForward: Bool { editor.draft.incompleteBody && editor.draft.kind == .forward }
    private var canSend: Bool { model.account(editor.draft.accountID)?.canSend == true }
    private var rowHeight: CGFloat { inline ? 27 : 35 }

    var body: some View {
        VStack(spacing: 0) {
            // Constrain only the headers. Even a short reply pane retains a writable body.
            GeometryReader { space in
                let rows = 3 + (showCC ? 1 : 0) + (showBCC ? 1 : 0)
                VStack(spacing: 0) {
                    headers
                        .frame(height: min(CGFloat(rows) * rowHeight, max(rowHeight, space.size.height - 64)))
                    TextEditor(text: $editor.draft.body, selection: $selection)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .focused($focus, equals: .body)
                        .accessibilityLabel("正文")
                }
            }
            if editor.draft.incompleteBody {
                HStack {
                    Label(incompleteForward ? "转发原文不完整，请移除引用后发送" : "引用的原文不完整",
                          systemImage: "exclamationmark.triangle")
                    Spacer()
                    if incompleteForward {
                        Button("移除引用") { editor.removeIncompleteQuote() }
                            .controlSize(.small)
                    }
                }
                .font(.callout)
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
            }
            if !editor.draft.attachments.isEmpty { attachments }
            Divider()
            footer
        }
        .background(.background)
        .disabled(editor.sending)
        .submitScope()
        .onAppear {
            // The editable quoted text is already in the body. Never select or overwrite it.
            selection = TextSelection(insertionPoint: editor.draft.body.startIndex)
            focus = ComposeField.initial(for: editor.draft.kind)
        }
        .onChange(of: editor.focusRequest) { requestFocus() }
        .onChange(of: editor.sending ? nil : editor.invalidField) {
            if editor.invalidField != nil { requestFocus() }
        }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let files): editor.addFiles(files)
            case .failure: editor.error = "无法打开附件，请重新选择"
            }
        }
    }

    private func requestFocus() {
        let target = editor.invalidField.flatMap(ComposeField.init(rawValue:)) ?? .initial(for: editor.draft.kind)
        if target == .cc || target == .bcc { expanded = true }
        focus = target
    }

    private var headers: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    row(.from) {
                        Picker("发件人", selection: $editor.draft.accountID) {
                            if model.account(editor.draft.accountID) == nil {
                                Text("请选择发件人").tag(editor.draft.accountID)
                            }
                            ForEach(model.accounts) { account in
                                Text(account.email).tag(account.id)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .buttonStyle(.borderless)
                        .focused($focus, equals: .from)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if inline {
                            Button { editor.closeInline() } label: {
                                Label("收起回复", systemImage: "xmark")
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .help("收起回复")
                        }
                    }
                    row(.to) {
                        address(.to, $editor.draft.to)
                        if editor.draft.cc.isEmpty || editor.draft.bcc.isEmpty {
                            Button(expanded ? "收起空栏" : "抄送 / 密送") {
                                expanded.toggle()
                                focus = expanded ? (editor.draft.cc.isEmpty ? .cc : .bcc) : .to
                            }
                            .buttonStyle(.link)
                            .font(.callout)
                            .fixedSize()
                        }
                    }
                    if showCC { row(.cc) { address(.cc, $editor.draft.cc) } }
                    if showBCC { row(.bcc) { address(.bcc, $editor.draft.bcc) } }
                    row(.subject) {
                        TextField("主题", text: $editor.draft.subject, prompt: Text(""))
                            .focused($focus, equals: .subject)
                            .onSubmit { focus = .body }
                    }
                }
                .textFieldStyle(.plain)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: focus) {
                if let focus, focus != .body { proxy.scrollTo(focus) }
            }
        }
    }

    private func row<Content: View>(_ field: ComposeField, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(field.rawValue)
                .foregroundStyle(editor.invalidField == field.rawValue ? Color.red : .secondary)
                .frame(width: 44, alignment: .leading)
            content()
        }
        .frame(height: rowHeight)
        .overlay(alignment: .bottom) { Divider() }
        .padding(.horizontal, 14)
        .id(field)
    }

    private func address(_ field: ComposeField, _ text: Binding<String>) -> some View {
        let missing = field == .to && editor.draft.missingReplyAddress
        return TextField(field.rawValue, text: text, prompt: Text(missing ? "尚未取得回复地址，请手填" : ""))
            .focused($focus, equals: field)
            .autocorrectionDisabled()
            .help("多个地址用逗号或回车分隔")
            .onSubmit {
                let completed = ComposeField.completingAddress(text.wrappedValue)
                if completed != text.wrappedValue { text.wrappedValue = completed }
                focus = field
            }
    }

    private var attachments: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(editor.draft.attachments) { file in
                    HStack(spacing: 6) {
                        if file.state == .preparing {
                            ProgressView().controlSize(.mini).accessibilityLabel("正在准备附件")
                        } else if file.state == .failed {
                            Text("无法读取").foregroundStyle(.red)
                        }
                        Text(file.filename)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 180)
                            .help(file.filename)
                        Button { editor.removeAttachment(file.id) } label: {
                            Label("移除附件 \(file.filename)", systemImage: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .labelStyle(.iconOnly)
                    }
                    .font(.callout)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.quaternary, in: Capsule())
                }
            }
            .padding(.horizontal, 14)
        }
        .frame(height: 33)
    }

    private var notice: String? {
        if let error = editor.error { return error }
        if editor.draft.submissionState == .uncertain { return "发送结果未知，请先检查已发送邮件" }
        if !canSend { return "此账号无法发信，请切换发件人" }
        return nil
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button { choosingFiles = true } label: {
                Label("添加附件", systemImage: "paperclip")
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)
            .help("添加附件")
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .help(notice)
            }
            Spacer(minLength: 0)
            if editor.sending { ProgressView().controlSize(.small) }
            Button(editor.sending ? "发送中…" : "发送") { editor.send() }
                .buttonStyle(.borderedProminent)
                .fixedSize()
                .disabled(!canSend || incompleteForward)
        }
        .padding(.horizontal, 14)
        .frame(height: inline ? 44 : 52)
    }
}
