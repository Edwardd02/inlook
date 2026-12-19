import Foundation
import Testing
@testable import MyMailCore

@Suite("存档去重键与日期")
struct ArchiveDedupeTests {
    let date = Date(timeIntervalSince1970: 1_600_000_000)

    @Test func messageIDWins() {
        let k = ArchiveDedupe.key(messageID: " <AbC@x.com> ", fromAddress: "a@x.com", date: date, subject: "s", text: "t", rawHash: "h")
        #expect(k == "m:AbC@x.com")
        // Case matters in Message-IDs.
        #expect(k != ArchiveDedupe.key(messageID: "<abc@x.com>", fromAddress: "", date: nil, subject: "", text: "", rawHash: "h"))
    }

    @Test func withoutMessageIDUsesSenderDateSubjectAndText() {
        let a = ArchiveDedupe.key(messageID: nil, fromAddress: "A@X.com", date: date, subject: "主题", text: "正 文", rawHash: "1")
        let b = ArchiveDedupe.key(messageID: "", fromAddress: "a@x.com ", date: date.addingTimeInterval(0.4), subject: "主题 ", text: "正文", rawHash: "2")
        #expect(a.hasPrefix("h:") && a == b)
        let other = ArchiveDedupe.key(messageID: nil, fromAddress: "a@x.com", date: date, subject: "主题", text: "别的正文", rawHash: "1")
        #expect(other != a)
    }

    @Test func notEnoughToTellUsesTheOriginal() {
        #expect(ArchiveDedupe.key(messageID: nil, fromAddress: "", date: date, subject: "s", text: "t", rawHash: "abc") == "r:abc")
        #expect(ArchiveDedupe.key(messageID: nil, fromAddress: "a@x.com", date: nil, subject: "s", text: "t", rawHash: "abc") == "r:abc")
    }

    @Test func overlongMessageIDFallsBack() {
        let k = ArchiveDedupe.key(messageID: String(repeating: "x", count: 2000), fromAddress: "a@x.com", date: date, subject: "", text: "", rawHash: "r")
        #expect(k.hasPrefix("h:") && k.count <= ArchiveDedupe.maxKeyLength)
    }

    @Test func implausibleDatesUseFallbacksAndAreMarked() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(ArchiveDedupe.resolveDate(header: date, fallbacks: [], importedAt: now) == (date, false))
        let fallback = Date(timeIntervalSince1970: 1_500_000_000)
        let epoch = ArchiveDedupe.resolveDate(header: Date(timeIntervalSince1970: 0), fallbacks: [nil, fallback], importedAt: now)
        #expect(epoch.date == fallback && epoch.uncertain)
        let future = ArchiveDedupe.resolveDate(header: now.addingTimeInterval(3 * 86_400), fallbacks: [], importedAt: now)
        #expect(future.date == now && future.uncertain)
        #expect(ArchiveDedupe.resolveDate(header: nil, fallbacks: [], importedAt: now).uncertain)
    }

    @Test func receivedHeaderDate() {
        let raw = Array("Received: from a by b;\r\n Tue, 18 Mar 2008 12:00:00 +0000\r\nReceived: from c; Mon, 17 Mar 2008 12:00:00 +0000\r\nSubject: x\r\n\r\nbody".utf8)
        #expect(ArchiveDedupe.receivedDate(raw) == Date(timeIntervalSince1970: 1_205_841_600))
    }
}
