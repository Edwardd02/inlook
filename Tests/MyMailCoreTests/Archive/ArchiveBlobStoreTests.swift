import Foundation
import Testing
@testable import MyMailCore

@Suite("存档原件存储")
struct ArchiveBlobStoreTests {
    @Test func storesOnceByContentAndReadsBack() throws {
        let store = ArchiveBlobStore(root: makeTempDirectory())
        let raw = Array(String(repeating: "Subject: 你好\r\n\r\n正文", count: 200).utf8)
        let first = try store.write(raw, account: "r1")
        let second = try store.write(raw, account: "r1")
        #expect(first.blob == ArchiveBlobStore.hash(raw) && first.blob.count == 64)
        #expect(first.written > 0 && first.written < Int64(raw.count)) // compressed
        #expect(second.written == 0)
        #expect(try store.read(account: "r1", blob: first.blob) == raw)
        #expect(store.storedBlobs(account: "r1").count == 1)
        let path = store.url(account: "r1", blob: first.blob).path
        #expect(path.hasSuffix("/r1/\(first.blob.prefix(2))/\(first.blob).eml.lzfse"))
    }

    @Test func emptyMessageRoundTrips() throws {
        let store = ArchiveBlobStore(root: makeTempDirectory())
        let w = try store.write([], account: "r1")
        #expect(try store.read(account: "r1", blob: w.blob) == [])
    }

    @Test func orphanCleanupKeepsReferencedFilesOnly() throws {
        let store = ArchiveBlobStore(root: makeTempDirectory())
        let kept = try store.write(Array("a".utf8), account: "r1").blob
        _ = try store.write(Array("b".utf8), account: "r1")
        // A temporary file left by a crash in the middle of a write.
        let stray = store.directory(account: "r1").appendingPathComponent("00/.tmp-123")
        try FileManager.default.createDirectory(at: stray.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: stray)
        #expect(store.removeOrphans(account: "r1", keeping: [kept]) == 2)
        #expect(store.storedBlobs(account: "r1").map(\.blob) == [kept])
        store.removeAll(account: "r1")
        #expect(store.size(account: "r1") == 0)
    }
}
