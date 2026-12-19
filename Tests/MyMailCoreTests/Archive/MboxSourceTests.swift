import Foundation
import Testing
@testable import MyMailCore

@Suite("mbox 来源")
struct MboxSourceTests {
    let dir = makeTempDirectory()

    func items(_ url: URL, from position: Int64 = 0) throws -> [ImportItem] {
        let source = try #require(try ArchiveSources.open([url]) as? MboxSource)
        var cursor = try source.cursor(from: position, options: ArchiveImportOptions())
        var out: [ImportItem] = []
        while let item = try cursor.next() { out.append(item) }
        return out
    }

    func raw(_ item: ImportItem) -> String {
        if case .mail(let bytes) = item.content { return String(decoding: bytes, as: UTF8.self) }
        return ""
    }

    @Test func splitsOnlyAtSeparatorsAndUnquotesOneLevel() throws {
        let body = "第一行\n\nFrom here on it is text\n>From quoted\n>>From twice"
        let url = try ArchiveFixtures.write(ArchiveFixtures.mbox([
            ArchiveFixtures.message(subject: "一", id: "1@x", body: body),
            ArchiveFixtures.message(subject: "二", id: "2@x", extraHeaders: ["Content-Length: 3"]),
        ]), to: dir.appendingPathComponent("box.mbox"))
        let list = try items(url)
        #expect(list.count == 2)
        let first = raw(list[0])
        #expect(first.contains("\nFrom here on it is text\n"))
        #expect(first.contains("\n>From quoted\n") && first.contains("\n>>From twice"))
        #expect(!first.hasPrefix("From "))
        #expect(MIMEParser.parse(Array(raw(list[1]).utf8)).headers.subject == "二") // Content-Length is ignored
    }

    @Test func fromInsideTextWithoutBlankLineDoesNotSplit() throws {
        let text = "From a@b Tue Mar 18 12:00:00 2008\nSubject: one\n\nline\nFrom b@c Tue Mar 18 12:00:00 2008\nstill one\n"
        let url = try ArchiveFixtures.write(Array(text.utf8), to: dir.appendingPathComponent("loose"))
        #expect(try items(url).count == 1)
    }

    @Test func separatorAcrossChunkBoundary() throws {
        let big = String(repeating: "x", count: 64 * 1024 - 40)
        let url = try ArchiveFixtures.write(ArchiveFixtures.mbox([
            ArchiveFixtures.message(subject: "大", id: "big@x", body: big),
            ArchiveFixtures.message(subject: "小", id: "small@x"),
        ]), to: dir.appendingPathComponent("chunk.mbox"))
        let list = try items(url)
        #expect(list.map { MIMEParser.parse(Array(raw($0).utf8)).headers.subject } == ["大", "小"])
    }

    @Test func statusHeadersAndSeparatorDate() throws {
        let url = try ArchiveFixtures.write(ArchiveFixtures.mbox([
            ArchiveFixtures.message(subject: "a", id: "a@x", extraHeaders: ["Status: RO"]),
            ArchiveFixtures.message(subject: "b", id: "b@x", extraHeaders: ["Status: O", "X-Status: F"]),
            ArchiveFixtures.message(subject: "c", id: "c@x", extraHeaders: ["X-Mozilla-Status: 0005"]),
            ArchiveFixtures.message(subject: "d", id: "d@x", date: nil),
        ]), to: dir.appendingPathComponent("flags.mbox"))
        let list = try items(url)
        #expect(list.map(\.seen) == [true, false, true, nil])
        #expect(list.map(\.flagged) == [false, true, true, false])
        #expect(list[3].fallbackDates.first == Date(timeIntervalSince1970: 1_205_841_600))
    }

    @Test func resumesFromByteOffset() throws {
        let url = try ArchiveFixtures.write(ArchiveFixtures.mbox((0..<5).map {
            ArchiveFixtures.message(subject: "第\($0)封", id: "\($0)@x")
        }), to: dir.appendingPathComponent("resume.mbox"))
        let all = try items(url)
        let rest = try items(url, from: all[1].position)
        #expect(rest.map(\.location) == all.dropFirst(2).map(\.location))
        let source = try #require(try ArchiveSources.open([url]) as? MboxSource)
        #expect(try source.rawItem(at: all[3].location) == Array(raw(all[3]).utf8))
    }

    @Test func recognizesApplePackagesAndBareFiles() throws {
        let package = dir.appendingPathComponent("收件箱.mbox")
        try ArchiveFixtures.write(ArchiveFixtures.mbox([ArchiveFixtures.message(subject: "苹果", id: "p@x")]),
                                  to: package.appendingPathComponent("mbox"))
        let scan = try ArchiveSources.open([package]).scan()
        #expect(scan.format == .mbox && scan.messageCount == 1 && scan.mailboxes.first?.folders.first?.path == ["收件箱"])
        let bare = try ArchiveFixtures.write(ArchiveFixtures.mbox([ArchiveFixtures.message(subject: "雷鸟", id: "t@x")]),
                                             to: dir.appendingPathComponent("Inbox"))
        #expect(try ArchiveSources.open([bare]).scan().format == .mbox)
        let text = try ArchiveFixtures.write(Array("hello".utf8), to: dir.appendingPathComponent("notes"))
        #expect(throws: ArchiveSourceError.unrecognized) { try ArchiveSources.open([text]) }
    }
}
