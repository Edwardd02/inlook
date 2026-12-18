import SwiftUI
import UniformTypeIdentifiers
import MyMailCore

enum ComposeField: String, CaseIterable {
    case from = "发件人", to = "收件人", cc = "抄送", bcc = "密送", subject = "主题", body = "正文"

    var title: String { L10n.tr(LocalizedText(rawValue)) }

    func matches(_ value: String) -> Bool {
        value == rawValue || L10n.supportedLanguages.contains {
            L10n.render(LocalizedText(rawValue), language: $0) == value
        }
    }

    static func matching(_ value: String) -> ComposeField? {
        allCases.first { $0.matches(value) }
    }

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
    @State private var dropTargeted = false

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
                        .accessibilityLabel(L10n.tr("正文"))
                        .onDrop(of: [.fileURL], isTargeted: $dropTargeted, perform: importDroppedFiles)
                }
            }
            if editor.draft.incompleteBody {
                HStack {
                    Label(incompleteForward ? L10n.tr("转发原文不完整，请移除引用后发送") : L10n.tr("引用的原文不完整"),
                          systemImage: "exclamationmark.triangle")
                    Spacer()
                    if incompleteForward {
                        Button(L10n.tr("移除引用")) { editor.removeIncompleteQuote() }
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
        .overlay { if dropTargeted { RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 3).allowsHitTesting(false) } }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted, perform: importDroppedFiles)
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
            case .failure: editor.error = L10n.tr("无法打开附件，请重新选择")
            }
        }
    }

    private func importDroppedFiles(_ providers: [NSItemProvider]) -> Bool {
        guard !editor.sending else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                if let url = await DroppedFile.url(from: provider) { urls.append(url) }
                else { editor.error = L10n.tr("部分拖入文件无法读取，请重新选择") }
            }
            editor.addFiles(urls)
        }
        return true
    }

    private func requestFocus() {
        let target = editor.invalidField.flatMap(ComposeField.matching) ?? .initial(for: editor.draft.kind)
        if target == .cc || target == .bcc { expanded = true }
        focus = target
    }

    private var headers: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    row(.from) {
                        Picker(L10n.tr("发件人"), selection: $editor.draft.accountID) {
                            if model.account(editor.draft.accountID) == nil {
                                Text(L10n.tr("请选择发件人")).tag(editor.draft.accountID)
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
                                Label(L10n.tr("收起回复"), systemImage: "xmark")
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .help(L10n.tr("收起回复"))
                        }
                    }
                    row(.to) {
                        address(.to, $editor.draft.to)
                        if editor.draft.cc.isEmpty || editor.draft.bcc.isEmpty {
                            Button(expanded ? L10n.tr("收起空栏") : L10n.tr("抄送 / 密送")) {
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
                        TextField(L10n.tr("主题"), text: $editor.draft.subject, prompt: Text(""))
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
            Text(field.title)
                .foregroundStyle(editor.invalidField.map(field.matches) == true ? Color.red : .secondary)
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
        return AddressField(text: text, title: field.title, placeholder: missing ? L10n.tr("尚未取得回复地址，请手填") : "",
                            focused: focus == field, onFocus: { focus = field }) { query in
            await model.service?.addressSuggestions(query, accountID: editor.draft.accountID) ?? []
        }
        .focused($focus, equals: field)
        .help(L10n.tr("输入姓名或邮箱查找，多个地址用逗号分隔"))
    }

    private var attachments: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(editor.draft.attachments) { file in
                    HStack(spacing: 6) {
                        if file.state == .preparing {
                            ProgressView().controlSize(.mini).accessibilityLabel(L10n.tr("正在准备附件"))
                        } else if file.state == .failed {
                            Text(file.failureReason ?? L10n.tr("无法读取，请重新选择")).foregroundStyle(.red)
                                .lineLimit(1).help(file.failureReason ?? L10n.tr("无法读取，请重新选择"))
                        }
                        Text(file.filename)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 180)
                            .help(file.filename)
                        Button { editor.removeAttachment(file.id) } label: {
                            Label(L10n.tr("移除附件 \(file.filename)"), systemImage: "xmark.circle.fill")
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
        if let notice = editor.signatureNotice { return notice }
        if editor.draft.submissionState == .uncertain { return L10n.tr("发送结果未知，请先检查已发送邮件") }
        if !canSend { return L10n.tr("尚未配置发信，请在账号的写信设置中配置或切换发件人") }
        return nil
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button { choosingFiles = true } label: {
                Label(L10n.tr("添加附件"), systemImage: "paperclip")
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)
            .help(L10n.tr("添加附件"))
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .help(notice)
            }
            Spacer(minLength: 0)
            if editor.sending { ProgressView().controlSize(.small) }
            Button(editor.sending ? L10n.tr("发送中…") : L10n.tr("发送")) { editor.send() }
                .buttonStyle(.borderedProminent)
                .fixedSize()
                .disabled(!canSend || incompleteForward)
        }
        .padding(.horizontal, 14)
        .frame(height: inline ? 44 : 52)
    }
}

@MainActor private enum DroppedFile {
    static func url(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data { continuation.resume(returning: URL(dataRepresentation: data, relativeTo: nil)) }
                else if let url = item as? URL { continuation.resume(returning: url) }
                else { continuation.resume(returning: nil) }
            }
        }
    }
}
