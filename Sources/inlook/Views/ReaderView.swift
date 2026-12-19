import SwiftUI
import MyMailCore

/// Subject, people, time, remote-image banner, attachments and the body (contracts/ui.md 阅读区).
struct ReaderView: View {
    @Environment(AppModel.self) private var model
    let messageID: Int64

    @State private var detail: MessageDetail?
    @State private var error: MailError?
    @State private var allowRemote = true
    @State private var hoveredLink = ""
    /// data-model.md 偏好: remote images show unless the user chose to block them (FR-113).
    @AppStorage("blockRemoteImages") private var blockRemoteImages = false

    private var reply: ComposeModel? {
        guard model.selectedMessageID == messageID else { return nil }
        return model.inlineEditor
    }

    var body: some View {
        GeometryReader { space in
            VStack(spacing: 0) {
                reader
                if let reply {
                    Divider()
                    ComposeView(editor: reply, inline: true)
                        .id(reply.draft.id)
                        .frame(height: min(360, max(220, space.size.height * 0.48)))
                }
            }
        }
    }

    private var reader: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let detail {
                if reply == nil {
                    header(detail)
                } else {
                    ScrollView { header(detail) }.frame(height: 62)
                }
                Divider()
                if detail.isPartial {
                    HStack {
                        Text(L10n.tr("暂时无法下载全文，正在显示已缓存的部分。"))
                        Spacer()
                        Button(L10n.tr("重试")) { Task { await load() } }
                    }
                    .padding(10)
                    .background(.bar)
                }
                if detail.hasRemoteContent && !allowRemote {
                    remoteBanner
                    Divider()
                }
                if !detail.attachments.isEmpty && reply == nil {
                    attachmentList(detail.attachments)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                    Divider()
                }
                MailWebView(html: MailDocument.html(for: detail, allowRemote: allowRemote)) { hoveredLink = $0 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                    // Floats over the body and ignores the mouse: inserting it into the layout used to push the
                    // body up, move the link out from under the cursor and flicker (research.md R107).
                    .overlay(alignment: .bottomLeading) {
                        if !hoveredLink.isEmpty {
                            Text(hoveredLink)
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
                                .padding(6)
                                .frame(maxWidth: 520, alignment: .leading)
                                .allowsHitTesting(false)
                        }
                    }
            } else if let error {
                ContentUnavailableView {
                    Label(error.userMessage, systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error.advice)
                } actions: {
                    Button(L10n.tr("重试")) { Task { await load() } }
                }
            } else {
                ProgressView(L10n.tr("正在加载…")).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: messageID) { await load() }
    }

    @ViewBuilder private func attachmentList(_ attachments: [AttachmentInfo]) -> some View {
        // Keep the reading area usable even when a message includes dozens of files.
        if attachments.count > 3 {
            ScrollView { AttachmentBar(attachments: attachments) }
                .frame(height: 100)
        } else {
            AttachmentBar(attachments: attachments)
        }
    }

    private func load() async {
        guard let service = model.service else { return }
        error = nil
        allowRemote = !blockRemoteImages
        hoveredLink = ""
        do {
            detail = try await service.message(messageID)
        } catch let e as MailError {
            detail = nil
            error = e
        } catch {
            detail = nil
            self.error = .server(error.localizedDescription)
        }
    }

    private func header(_ d: MessageDetail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(d.summary.subject.isEmpty ? L10n.tr("（无主题）") : d.summary.subject)
                .font(.title2.weight(.semibold))
                .lineLimit(3)
                    .help(d.summary.subject)
                    .textSelection(.enabled)
                Spacer()
                if model.preparingReply == messageID { ProgressView().controlSize(.small) }
                Button(L10n.tr("回复")) { model.compose(.reply, sourceID: messageID) }
                    .disabled(model.preparingReply != nil)
                Menu {
                    Button(L10n.tr("回复全部")) { model.compose(.replyAll, sourceID: messageID) }
                    Button(L10n.tr("转发")) { model.compose(.forward, sourceID: messageID) }
                } label: {
                    Label(L10n.tr("更多操作"), systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            HStack(alignment: .firstTextBaseline) {
                Text(d.summary.fromName.isEmpty ? d.summary.fromAddress : "\(d.summary.fromName) <\(d.summary.fromAddress)>")
                    .fontWeight(.medium)
                    .lineLimit(2)
                    .help(d.summary.fromAddress)
                Spacer()
                Text(d.summary.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                    .help(d.dateUncertain ? L10n.tr("原邮件没有可信的日期，这里显示的是推断的日期。") : "")
            }
            if let archive = d.archiveName {
                HStack(spacing: 10) {
                    Label(L10n.tr("存档 · \(archive)"), systemImage: "archivebox")
                    if d.dateUncertain { Label(L10n.tr("日期不确定"), systemImage: "calendar.badge.exclamationmark") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if d.summary.folderRole == .junk {
                Label(L10n.tr("来自垃圾箱"), systemImage: "xmark.bin")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !d.to.isEmpty { peopleLine(L10n.tr("收件人"), d.to) }
            if !d.cc.isEmpty { peopleLine(L10n.tr("抄送"), d.cc) }
        }
        .textSelection(.enabled)
        .padding(16)
    }

    private func peopleLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            Text(value).lineLimit(2)
        }
        .font(.callout)
    }

    /// Shown only when the user chose to block remote images; neutral, not alarming (contracts/ui.md 阅读区).
    private var remoteBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
            Text(L10n.tr("远程图片已按你的设置阻止"))
                .foregroundStyle(.secondary)
            Spacer()
            Button(L10n.tr("显示图片")) { allowRemote = true }
                .controlSize(.small)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.5))
    }
}
