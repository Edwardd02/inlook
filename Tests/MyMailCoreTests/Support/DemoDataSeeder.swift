import Foundation
import Testing
@testable import MyMailCore

/// Fills a data folder with fictional mail for looking at the UI without a real account:
///
///     MYMAIL_SEED_DIR=/tmp/mymail-demo swift test --filter seedDemoData
///     MYMAIL_DATA_DIR=/tmp/mymail-demo build/inlook.app/Contents/MacOS/inlook
///
/// Skipped unless MYMAIL_SEED_DIR is set.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MYMAIL_SEED_DIR"] != nil))
func seedDemoData() async throws {
    let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MYMAIL_SEED_DIR"]!)
    try #require(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("mail.sqlite").path), "请选择空目录")
    let store = try MailStore(directory: dir)
    let account = try AccountDraft(email: "demo@example.com", providerID: "gmail", host: "imap.demo.invalid").validated()
    try await store.insertAccount(account)
    let inbox = try await store.upsertFolder(accountID: account.id, role: .inbox, path: "INBOX", displayName: "收件箱")
    let sent = try await store.upsertFolder(accountID: account.id, role: .sent, path: "[Gmail]/Sent Mail", displayName: "Sent Mail")
    let now = Date()

    func text(_ id: String) -> BodyPartInfo {
        BodyPartInfo(partID: id, type: "text", subtype: "plain", parameters: ["charset": "utf-8"], contentID: nil,
                     encoding: "base64", size: 100, disposition: nil, filename: nil)
    }
    let pdf = BodyPartInfo(partID: "2", type: "application", subtype: "pdf", parameters: [:], contentID: nil,
                           encoding: "base64", size: 1_600_000, disposition: "attachment", filename: "季度报告.pdf")

    let items: [(NewMessage, String?, String?)] = [
        (NewMessage(uid: 4, messageID: nil, date: now.addingTimeInterval(-600), fromName: "王小明", fromAddress: "xiaoming@example.com",
                    to: "demo@example.com", cc: "李雷 <lilei@example.com>", subject: "项目周报：本周进展", seen: false, size: 1_700_000,
                    layout: MessageLayout(textParts: [text("1")], attachments: [pdf]), contentType: "multipart/mixed"),
         nil,
         """
         <div style="font-family:sans-serif"><h2>本周进展</h2><p>报销系统已经上线，详情见附件。</p>
         <p><img src="https://tracker.example.com/open.gif" width="1" height="1">
         <a href="https://example.com/report?id=1">查看在线报告</a></p></div>
         """),
        (NewMessage(uid: 3, messageID: nil, date: now.addingTimeInterval(-7200), fromName: "李雷", fromAddress: "lilei@qq.com",
                    to: "demo@example.com", cc: "", subject: "发票已开具，请查收", seen: false, size: 4000,
                    layout: MessageLayout(textParts: [text("1")], attachments: []), contentType: "text/plain"),
         "你好，\n\n发票已经开具，请在周五前提交报销单。\n链接：https://example.com/invoice\n\n李雷", nil),
        (NewMessage(uid: 2, messageID: nil, date: now.addingTimeInterval(-90_000), fromName: "张伟", fromAddress: "zhangwei@163.com",
                    to: "demo@example.com", cc: "", subject: "会议纪要（第三次）", seen: true, size: 3000,
                    layout: MessageLayout(textParts: [text("1")], attachments: []), contentType: "text/plain"),
         "会议纪要：下周一前提交预算。", nil),
        (NewMessage(uid: 1, messageID: nil, date: now.addingTimeInterval(-86_400 * 40), fromName: "", fromAddress: "newsletter@shop.example",
                    to: "demo@example.com", cc: "", subject: "", seen: true, size: 30000,
                    layout: MessageLayout(textParts: [text("1")], attachments: []), contentType: "text/html"),
         nil, "<p>本周特价</p><img src=\"https://cdn.shop.example/banner.jpg\" width=\"600\">"),
    ]
    var all = items
    if ProcessInfo.processInfo.environment["MYMAIL_SEED_DEBUG"] != nil {
        let html = items[0].2
        all.append((NewMessage(uid: 10, messageID: nil, date: now.addingTimeInterval(-60), fromName: "测试A", fromAddress: "a@example.com",
                               to: "demo@example.com", cc: "", subject: "HTML无附件", seen: false, size: 100,
                               layout: MessageLayout(textParts: [text("1")], attachments: []), contentType: "text/html"), nil, html))
        all.append((NewMessage(uid: 11, messageID: nil, date: now.addingTimeInterval(-30), fromName: "测试B", fromAddress: "b@example.com",
                               to: "demo@example.com", cc: "", subject: "纯文本带附件", seen: false, size: 100,
                               layout: MessageLayout(textParts: [text("1")], attachments: [pdf]), contentType: "multipart/mixed"), "纯文本正文", nil))
    }
    for (m, t, h) in all {
        try await store.insertMessages(folderID: inbox.id, [m])
        let id = try #require(try await store.messagesNeedingText(folderID: inbox.id, limit: 10).first { $0.uid == m.uid }?.messageID)
        try await store.saveText(messageID: id, text: t, html: h, state: .complete)
    }
    try await store.insertMessages(folderID: sent.id, [NewMessage(
        uid: 1, messageID: nil, date: now.addingTimeInterval(-3600), fromName: "Demo", fromAddress: "demo@example.com",
        to: "老板 <boss@example.com>", cc: "", subject: "回复：预算", seen: true, size: 2000,
        layout: MessageLayout(textParts: [text("1")], attachments: []), contentType: "text/plain")])
    let sid = try #require(try await store.messagesNeedingText(folderID: sent.id, limit: 1).first?.messageID)
    try await store.saveText(messageID: sid, text: "预算已更新，请查看。", html: nil, state: .complete)

    // 002: a junk folder for the 主要/其它 switch
    let junk = try await store.upsertFolder(accountID: account.id, role: .junk, path: "[Gmail]/Spam", displayName: "Spam")
    try await store.insertMessages(folderID: junk.id, [NewMessage(
        uid: 1, messageID: nil, date: now.addingTimeInterval(-5000), fromName: "幸运抽奖", fromAddress: "lucky@prize.example",
        to: "demo@example.com", cc: "", subject: "恭喜你中奖了！", seen: false, size: 1500,
        layout: MessageLayout(textParts: [text("1")], attachments: []), contentType: "text/plain")])
    let jid = try #require(try await store.messagesNeedingText(folderID: junk.id, limit: 1).first?.messageID)
    try await store.saveText(messageID: jid, text: "点击领取你的大奖。", html: nil, state: .complete)
}
