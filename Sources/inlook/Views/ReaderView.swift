import SwiftUI
import MyMailCore

/// Subject, people, time, remote-image banner, attachments and the body (contracts/ui.md 阅读区).
struct ReaderView: View {
    @Environment(AppModel.self) private var model
    let messageID: Int64

    @State private var detail: MessageDetail?
    @State private var error: MailError?
    @State private var allowRemote = false
    @State private var hoveredLink = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let detail {
                header(detail)
                Divider()
                if detail.isPartial {
                    HStack {
                        Text("暂时无法下载全文，正在显示已缓存的部分。")
                        Spacer()
                        Button("重试") { Task { await load() } }
                    }
                    .padding(10)
                    .background(.bar)
                }
                if detail.hasRemoteContent && !allowRemote {
                    remoteBanner
                    Divider()
                }
                if !detail.attachments.isEmpty {
                    attachmentList(detail.attachments)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                    Divider()
                }
                MailWebView(html: MailDocument.html(for: detail, allowRemote: allowRemote)) { hoveredLink = $0 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                if !hoveredLink.isEmpty {
                    Text(hoveredLink)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.bar)
                }
            } else if let error {
                ContentUnavailableView {
                    Label(error.userMessage, systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error.advice)
                } actions: {
                    Button("重试") { Task { await load() } }
                }
            } else {
                ProgressView("正在加载…").frame(maxWidth: .infinity, maxHeight: .infinity)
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
        allowRemote = false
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
            Text(d.summary.subject.isEmpty ? "（无主题）" : d.summary.subject)
                .font(.title2.weight(.semibold))
                .lineLimit(3)
                .help(d.summary.subject)
                .textSelection(.enabled)
            HStack(alignment: .firstTextBaseline) {
                Text(d.summary.fromName.isEmpty ? d.summary.fromAddress : "\(d.summary.fromName) <\(d.summary.fromAddress)>")
                    .fontWeight(.medium)
                    .lineLimit(2)
                    .help(d.summary.fromAddress)
                Spacer()
                Text(d.summary.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
            }
            if !d.to.isEmpty { peopleLine("收件人", d.to) }
            if !d.cc.isEmpty { peopleLine("抄送", d.cc) }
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

    private var remoteBanner: some View {
        HStack {
            Image(systemName: "eye.slash")
            Text("已阻止远程图片，以保护你的隐私")
            Spacer()
            Button("显示图片") { allowRemote = true }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.yellow.opacity(0.12))
    }
}
