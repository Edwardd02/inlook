import Foundation
import Testing
@testable import MyMailCore

@Suite("ZIP 读取")
struct ZipReaderTests {
    let dir = makeTempDirectory()
    let big = Array((0..<300_000).map { UInt8(truncatingIfNeeded: $0 * 7 % 251) })

    func zip(_ items: [ArchiveFixtures.ZipItem], zip64: Bool = false, rawName: [UInt8]? = nil) throws -> ZipReader {
        let url = dir.appendingPathComponent(UUID().uuidString + ".zip")
        try ArchiveFixtures.writeZip(items, to: url, zip64: zip64, rawName: rawName)
        return try ZipReader(url: url)
    }

    @Test(arguments: [false, true]) func readsStoredAndDeflatedEntries(zip64: Bool) throws {
        let text = Array("你好，世界 hello".utf8)
        let z = try zip([.init(name: "a/stored.txt", data: text, deflate: false),
                         .init(name: "a/deflated.bin", data: big, deflate: true),
                         .init(name: "empty", data: [], deflate: true)], zip64: zip64)
        #expect(z.entries.map(\.name) == ["a/stored.txt", "a/deflated.bin", "empty"])
        #expect(try z.data(of: z.entry(named: "a/stored.txt")!) == text)
        #expect(try z.data(of: z.entry(named: "a/deflated.bin")!) == big)
        #expect(try z.data(of: z.entry(named: "empty")!) == [])
        #expect(z.entry(named: "a/deflated.bin")!.uncompressedSize == UInt64(big.count))
    }

    @Test func decodesFileNames() throws {
        let utf8 = try zip([.init(name: "Accounts/中文文件夹/x.xml", data: [1])])
        #expect(utf8.entries[0].name == "Accounts/中文文件夹/x.xml")
        // No UTF-8 flag, not valid UTF-8: IBM code page 437 (0x81 = ü).
        let cp437 = try zip([.init(name: "", data: [1], utf8Flag: false)], rawName: [0x6D, 0x81, 0x6C])
        #expect(cp437.entries[0].name == "mül")
        // No flag but valid UTF-8 (what many tools write).
        let unflagged = try zip([.init(name: "收件箱.xml", data: [1], utf8Flag: false)])
        #expect(unflagged.entries[0].name == "收件箱.xml")
    }

    @Test func refusesEncryptedAndUnknownMethods() throws {
        let z = try zip([.init(name: "secret", data: [1, 2], deflate: false, encrypted: true),
                         .init(name: "bzip", data: [1, 2], deflate: false, method: 12)])
        #expect(throws: ZipReader.ZipError.encrypted) { try z.data(of: z.entries[0]) }
        #expect(throws: ZipReader.ZipError.unsupportedMethod(12)) { try z.data(of: z.entries[1]) }
    }

    @Test func truncatedOrNonZipFilesFailCleanly() throws {
        let notZip = dir.appendingPathComponent("not.zip")
        try Data("hello".utf8).write(to: notZip)
        #expect(throws: (any Error).self) { try ZipReader(url: notZip) }
        let url = dir.appendingPathComponent("cut.zip")
        try ArchiveFixtures.writeZip([.init(name: "a", data: big)], to: url)
        let data = try Data(contentsOf: url)
        // Keep the end record but lose part of the data: reading the entry fails, nothing crashes.
        var cut = Data(data.prefix(1000))
        cut.append(data.suffix(200))
        try cut.write(to: url)
        if let z = try? ZipReader(url: url), let e = z.entries.first {
            #expect(throws: (any Error).self) { try z.data(of: e) }
        }
    }

    @Test func refusesEntriesOverTheLimit() throws {
        let z = try zip([.init(name: "a", data: big)])
        #expect(throws: ZipReader.ZipError.tooLarge) { try z.data(of: z.entries[0], limit: 1000) }
    }
}
