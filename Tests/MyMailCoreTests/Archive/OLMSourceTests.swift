import Foundation
import Testing
@testable import MyMailCore

@Suite("OLM 来源与导入")
struct OLMSourceTests {
    typealias Mail = ArchiveFixtures.OLMMail

    func school() -> [(String, [Mail])] {
        var withFile = Mail(folders: ["Inbox", "Projects"], subject: "附件邮件", messageID: "<3@s>")
        withFile.attachments = [("报告.pdf", "application/pdf", "", Array("%PDF".utf8))]
        return [("me@school.edu", [
            Mail(folders: ["Inbox"], subject: "第一封", messageID: "<1@s>"),
            Mail(folders: ["Inbox"], subject: "第二封", messageID: "<2@s>", read: "0", flag: "1"),
            withFile,
            Mail(folders: ["已发送邮件"], subject: "我发的", messageID: "<4@s>"),
        ])]
    }

    @Test func recognitionRules() throws {
        let dir = makeTempDirectory()
        #expect(throws: ArchiveSourceError.pst) { try ArchiveSources.open([ArchiveFixtures.write([1], to: dir.appendingPathComponent("a.pst"))]) }
        let plainZip = dir.appendingPathComponent("photos.olm")
        try ArchiveFixtures.writeZip([.init(name: "a.jpg", data: [1])], to: plainZip)
        #expect(throws: ArchiveSourceError.unrecognized) { try ArchiveSources.open([plainZip]) }
        let empty = dir.appendingPathComponent("empty.olm")
        try ArchiveFixtures.writeZip([.init(name: "Accounts/a/com.microsoft.__Messages/Inbox/readme.txt", data: [1])], to: empty)
        #expect(throws: ArchiveSourceError.noMailInOLM) { try ArchiveSources.open([empty]) }
        #expect(throws: ArchiveSourceError.missing) { try ArchiveSources.open([dir.appendingPathComponent("nope.olm")]) }
    }

    @Test func scanCountsMailboxesFoldersAndSkippedItems() async throws {
        let h = try ArchiveHarness()
        let url = try ArchiveFixtures.makeOLM(at: h.file("school.olm"), mailboxes: school() + [("other@x.com", [Mail(folders: ["Inbox"], subject: "另一个")])],
                                               nonMail: ["Contacts.xml", "Calendar.xml"])
        let scan = try await h.service.scanArchive([url])
        #expect(scan.format == .olm && scan.messageCount == 5 && scan.nonMailItems == 2)
        #expect(scan.mailboxes.map(\.name) == ["me@school.edu", "other@x.com"])
        #expect(scan.mailboxes[0].folders == [.init(path: ["Inbox"], count: 2), .init(path: ["Inbox", "Projects"], count: 1),
                                              .init(path: ["已发送邮件"], count: 1)])
        #expect(scan.bytesNeeded > 0)
        #expect(MailService.defaultArchiveName(scan, mailbox: "me@school.edu") == "me@school.edu")
    }

    @Test(arguments: [false, true]) func importsWholeMailboxWithFoldersAndState(zip64: Bool) async throws {
        let h = try ArchiveHarness()
        let url = try ArchiveFixtures.makeOLM(at: h.file("school.olm"), mailboxes: school(), nonMail: ["Contacts.xml"], zip64: zip64)
        let scan = try await h.service.scanArchive([url])
        let id = try await h.importArchive([url], name: MailService.defaultArchiveName(scan))
        let job = try #require(await h.latestImport(id))
        #expect(job.state == .completed && job.imported == 4 && job.skippedNonMail == 1 && job.failed == 0)
        #expect(await h.folderPaths(id) == ["Inbox": 2, "Inbox/Projects": 1, "已发送邮件": 1])
        let archive = try #require(await h.service.accounts().first { $0.id == id })
        #expect(archive.displayName == "me@school.edu" && archive.email == "me@school.edu")
        let list = try await h.messages(id)
        let second = try #require(list.first { $0.subject == "第二封" })
        #expect(!second.seen && second.pinnedAt != nil)
        let attached = try #require(list.first { $0.subject == "附件邮件" })
        #expect(attached.hasAttachments)
    }

    @Test func severalMailboxesSeparateOrMerged() async throws {
        let h = try ArchiveHarness()
        let boxes: [(String, [Mail])] = [("a@x.com", [Mail(folders: ["Inbox"], subject: "A")]), ("b@x.com", [Mail(folders: ["Inbox"], subject: "B")])]
        let url = try ArchiveFixtures.makeOLM(at: h.file("two.olm"), mailboxes: boxes, nonMail: ["Notes.xml"])
        let scan = try await h.service.scanArchive([url])
        let separate = try await h.service.startArchiveImport(ArchiveImportRequest(scan: scan, target: .newArchive(name: MailService.defaultArchiveName(scan)),
                                                                                    separateArchives: true))
        await h.service.waitForArchiveImports()
        #expect(separate.count == 2)
        let names = await h.service.accounts().filter(\.isArchive).map(\.displayName).sorted()
        #expect(names == ["a@x.com", "b@x.com"])
        let skipped = await h.service.archiveImports().map(\.skippedNonMail).reduce(0, +)
        #expect(skipped == 1)

        let merged = try await h.importArchive([url], name: "合并", separate: false)
        #expect(await h.folderPaths(merged) == ["a@x.com": 0, "a@x.com/Inbox": 1, "b@x.com": 0, "b@x.com/Inbox": 1])
        let only = try await h.importArchive([url], name: "只要 B", mailboxes: ["b@x.com"])
        #expect(try await h.messages(only).map(\.subject) == ["B"])
    }

    @Test func badEntriesFailOneByOne() async throws {
        let h = try ArchiveHarness()
        var broken = Mail(folders: ["Inbox"], subject: "坏")
        broken.rawXML = "<emails><email><OPFMessageCopySubject>坏"
        var missing = Mail(folders: ["Inbox"], subject: "缺附件", messageID: "<m@x>")
        missing.attachments = [("没了.pdf", "application/pdf", "", nil)]
        let url = try ArchiveFixtures.makeOLM(at: h.file("bad.olm"), mailboxes: [("me@x.com", [Mail(folders: ["Inbox"], subject: "好", messageID: "<g@x>"), broken, missing])])
        let id = try await h.importArchive([url])
        let job = try #require(await h.latestImport(id))
        #expect(job.imported == 2 && job.failed == 1 && job.partial == 1)
        let failures = await h.service.archiveFailures(importID: job.id)
        #expect(Set(failures.map(\.reason)) == [.unreadable, .missingAttachment])
        let bad = try #require(failures.first { $0.reason == .unreadable })
        #expect(bad.location.hasPrefix("olm:Accounts/me@x.com/com.microsoft.__Messages/Inbox/message_"))
        let raw = try await h.service.archiveFailureContent(bad)
        #expect(String(decoding: raw, as: UTF8.self).contains("坏"))
    }
}
