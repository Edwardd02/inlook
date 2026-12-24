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
    private var rowHeight: CGFloat { inline ? 30 : 36 }
    private static let headerFields: [ComposeField] = [.from, .to, .cc, .bcc, .subject]

    var body: some View {
        VStack(spacing: 0) {
            // Constrain only the headers. Even a short reply pane retains a writable body.
            GeometryReader { space in
                let rows = 3 + (showCC ? 1 : 0) + (showBCC ? 1 : 0)
                VStack(spacing: 0) {
                    headers
                        .frame(height: min(CGFloat(rows) * rowHeight, max(rowHeight, space.size.height - 65)))
                    Rectangle().fill(Color.primary.opacity(0.2)).frame(height: 1)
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
                            .modifier(FieldBox(focused: focus == .subject, invalid: isInvalid(.subject)))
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
            // As wide as the widest label in the current language, so none wraps and all inputs line up (FR-1001).
            ZStack(alignment: .trailing) {
                ForEach(Self.headerFields, id: \.self) { Text($0.title).fontWeight(.semibold).hidden() }
                Text(field.title)
                    .fontWeight(focus == field ? .semibold : .regular)
                    .foregroundStyle(isInvalid(field) ? Color.red : focus == field ? Color.accentColor : ListStyle.secondary)
            }
            .lineLimit(1)
            .fixedSize()
            .accessibilityHidden(true)
            content()
        }
        .frame(height: rowHeight)
        .padding(.horizontal, 14)
        .id(field)
    }

    private func isInvalid(_ field: ComposeField) -> Bool { editor.invalidField.map(field.matches) == true }

    private func address(_ field: ComposeField, _ text: Binding<String>) -> some View {
        let missing = field == .to && editor.draft.missingReplyAddress
        return AddressField(text: text, title: field.title, placeholder: missing ? L10n.tr("尚未取得回复地址，请手填") : "",
                            focused: focus == field, onFocus: { focus = field }) { query in
            await model.service?.addressSuggestions(query, accountID: editor.draft.accountID) ?? []
        }
        .focused($focus, equals: field)
        .modifier(FieldBox(focused: focus == field, invalid: isInvalid(field)))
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

    /// Why 发送 is off, or whether the text is safe (FR-1003, FR-1004).
    private var status: String {
        if !editor.draft.hasRecipients { return L10n.tr("填写收件人后才能发送") + " · " + saveText }
        return saveText
    }

    private var saveText: String {
        switch editor.saveState {
        case .untouched: return L10n.tr("输入后自动保存到本机")
        case .saving: return L10n.tr("正在保存…")
        case .saved(let date): return L10n.tr("已保存到本机 \(date.formatted(date: .omitted, time: .shortened))")
        case .failed: return L10n.tr("未保存")
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button { choosingFiles = true } label: {
                Label(L10n.tr("添加附件"), systemImage: "paperclip")
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)
            .help(L10n.tr("添加附件"))
            Button { Task { await editor.discard() } } label: {
                Label(L10n.tr("丢弃草稿"), systemImage: "trash")
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)
            .help(L10n.tr("丢弃草稿（可在主窗口撤销）"))
            // A standing problem must not hide whether the text is safe.
            VStack(alignment: .leading, spacing: 1) {
                if let notice {
                    Text(notice)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                        .help(notice)
                }
                Text(notice == nil ? status : saveText)
                    .font(notice == nil ? .callout : .system(size: 11))
                    .foregroundStyle(ListStyle.secondary)
                    .lineLimit(notice == nil ? 2 : 1)
                    .help(status)
            }
            .padding(.vertical, 4)
            Spacer(minLength: 0)
            if editor.sending { ProgressView().controlSize(.small) }
            Button(editor.sending ? L10n.tr("发送中…") : L10n.tr("发送")) { editor.send() }
                .buttonStyle(.borderedProminent)
                .fixedSize()
                .disabled(!canSend || incompleteForward || !editor.draft.hasRecipients)
                .help(editor.draft.hasRecipients ? L10n.tr("发送") : L10n.tr("填写收件人后才能发送"))
        }
        .padding(.horizontal, 14)
        .frame(minHeight: inline ? 44 : 52)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A visible edge around an input, stronger where the user is typing (FR-1002).
private struct FieldBox: ViewModifier {
    let focused: Bool
    let invalid: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(invalid ? Color.red : focused ? Color.accentColor : Color.primary.opacity(0.25),
                                  lineWidth: focused || invalid ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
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
