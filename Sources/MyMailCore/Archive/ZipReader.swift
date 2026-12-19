import Foundation
import Compression

/// A read-only ZIP reader for .olm files (spec 009 research R903): central directory with ZIP64, entries stored or
/// deflated, streamed so a multi-gigabyte archive is never loaded whole.
final class ZipReader: @unchecked Sendable {
    struct Entry: Sendable, Equatable {
        var name: String
        var method: UInt16
        var flags: UInt16
        var compressedSize: UInt64
        var uncompressedSize: UInt64
        var localHeaderOffset: UInt64
        var isDirectory: Bool { name.hasSuffix("/") }
        var isEncrypted: Bool { flags & 1 != 0 }
    }

    enum ZipError: Error, Equatable {
        case notZip
        case truncated
        case encrypted
        case unsupportedMethod(UInt16)
        case corrupt(String)
        case tooLarge
    }

    let url: URL
    private let handle: FileHandle
    private let lock = NSLock()
    let fileSize: UInt64
    private(set) var entries: [Entry] = []

    init(url: URL) throws {
        self.url = url
        guard let h = try? FileHandle(forReadingFrom: url) else { throw ZipError.notZip }
        handle = h
        fileSize = (try? h.seekToEnd()) ?? 0
        entries = try readCentralDirectory()
        var d: [String: Entry] = [:]
        for e in entries where d[e.name] == nil { d[e.name] = e }
        index = d
    }

    deinit { try? handle.close() }

    // MARK: Low-level reads

    private func read(at offset: UInt64, count: Int) throws -> [UInt8] {
        guard count >= 0 else { throw ZipError.corrupt("negative length") }
        guard offset <= fileSize, UInt64(count) <= fileSize - offset else { throw ZipError.truncated }
        if count == 0 { return [] }
        lock.lock(); defer { lock.unlock() }
        try handle.seek(toOffset: offset)
        guard let data = try handle.read(upToCount: count), data.count == count else { throw ZipError.truncated }
        return [UInt8](data)
    }

    private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
    private static func u64(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(u32(b, i)) | UInt64(u32(b, i + 4)) << 32 }

    // MARK: Central directory

    private func readCentralDirectory() throws -> [Entry] {
        // The end record is in the last 22 + 65535 bytes (the comment can be up to 64 KiB).
        let tailLength = Int(min(fileSize, 22 + 65_535))
        guard tailLength >= 22 else { throw ZipError.notZip }
        let tailStart = fileSize - UInt64(tailLength)
        let tail = try read(at: tailStart, count: tailLength)
        var eocd: Int?
        var i = tail.count - 22
        while i >= 0 {
            if tail[i] == 0x50, tail[i + 1] == 0x4B, tail[i + 2] == 0x05, tail[i + 3] == 0x06 { eocd = i; break }
            i -= 1
        }
        guard let e = eocd else { throw ZipError.notZip }
        var count = UInt64(Self.u16(tail, e + 10))
        var size = UInt64(Self.u32(tail, e + 12))
        var offset = UInt64(Self.u32(tail, e + 16))
        // ZIP64: a locator sits right before the end record and points at the ZIP64 end record.
        if count == 0xFFFF || size == 0xFFFF_FFFF || offset == 0xFFFF_FFFF, e >= 20 {
            let loc = e - 20
            if Self.u32(tail, loc) == 0x0706_4B50 {
                let z64Offset = Self.u64(tail, loc + 8)
                let z = try read(at: z64Offset, count: 56)
                guard Self.u32(z, 0) == 0x0606_4B50 else { throw ZipError.corrupt("ZIP64 end record") }
                count = Self.u64(z, 32)
                size = Self.u64(z, 40)
                offset = Self.u64(z, 48)
            }
        }
        guard offset <= fileSize, size <= fileSize - offset else { throw ZipError.truncated }
        guard size <= 1 << 31 else { throw ZipError.tooLarge }
        let dir = try read(at: offset, count: Int(size))
        var out: [Entry] = []
        out.reserveCapacity(Int(min(count, 1_000_000)))
        var p = 0
        while p + 46 <= dir.count, Self.u32(dir, p) == 0x0201_4B50 {
            let flags = Self.u16(dir, p + 8)
            let method = Self.u16(dir, p + 10)
            var compressed = UInt64(Self.u32(dir, p + 20))
            var uncompressed = UInt64(Self.u32(dir, p + 24))
            let nameLength = Int(Self.u16(dir, p + 28))
            let extraLength = Int(Self.u16(dir, p + 30))
            let commentLength = Int(Self.u16(dir, p + 32))
            var local = UInt64(Self.u32(dir, p + 42))
            guard p + 46 + nameLength + extraLength + commentLength <= dir.count else { throw ZipError.truncated }
            let nameBytes = Array(dir[(p + 46)..<(p + 46 + nameLength)])
            // ZIP64 extended information: only the fields that are 0xFFFFFFFF in the header are present, in order.
            var x = p + 46 + nameLength
            let extraEnd = x + extraLength
            while x + 4 <= extraEnd {
                let tag = Self.u16(dir, x)
                let length = Int(Self.u16(dir, x + 2))
                var f = x + 4
                if tag == 0x0001 {
                    if uncompressed == 0xFFFF_FFFF, f + 8 <= x + 4 + length { uncompressed = Self.u64(dir, f); f += 8 }
                    if compressed == 0xFFFF_FFFF, f + 8 <= x + 4 + length { compressed = Self.u64(dir, f); f += 8 }
                    if local == 0xFFFF_FFFF, f + 8 <= x + 4 + length { local = Self.u64(dir, f); f += 8 }
                }
                x += 4 + length
            }
            out.append(Entry(name: Self.decodeName(nameBytes, utf8Flag: flags & 0x800 != 0), method: method, flags: flags,
                             compressedSize: compressed, uncompressedSize: uncompressed, localHeaderOffset: local))
            p += 46 + nameLength + extraLength + commentLength
        }
        return out
    }

    /// UTF-8 when flagged; otherwise UTF-8 if it decodes, else IBM code page 437 (what old zip tools wrote).
    static func decodeName(_ bytes: [UInt8], utf8Flag: Bool) -> String {
        if utf8Flag || bytes.allSatisfy({ $0 < 0x80 }) { return String(decoding: bytes, as: UTF8.self) }
        if let s = String(bytes: bytes, encoding: .utf8) { return s }
        return String(bytes.map { b -> Character in
            b < 0x80 ? Character(UnicodeScalar(b)) : Character(UnicodeScalar(cp437High[Int(b) - 0x80])!)
        })
    }

    private static let cp437High: [UInt32] = [
        0xC7, 0xFC, 0xE9, 0xE2, 0xE4, 0xE0, 0xE5, 0xE7, 0xEA, 0xEB, 0xE8, 0xEF, 0xEE, 0xEC, 0xC4, 0xC5,
        0xC9, 0xE6, 0xC6, 0xF4, 0xF6, 0xF2, 0xFB, 0xF9, 0xFF, 0xD6, 0xDC, 0xA2, 0xA3, 0xA5, 0x20A7, 0x192,
        0xE1, 0xED, 0xF3, 0xFA, 0xF1, 0xD1, 0xAA, 0xBA, 0xBF, 0x2310, 0xAC, 0xBD, 0xBC, 0xA1, 0xAB, 0xBB,
        0x2591, 0x2592, 0x2593, 0x2502, 0x2524, 0x2561, 0x2562, 0x2556, 0x2555, 0x2563, 0x2551, 0x2557, 0x255D, 0x255C, 0x255B, 0x2510,
        0x2514, 0x2534, 0x252C, 0x251C, 0x2500, 0x253C, 0x255E, 0x255F, 0x255A, 0x2554, 0x2569, 0x2566, 0x2560, 0x2550, 0x256C, 0x2567,
        0x2568, 0x2564, 0x2565, 0x2559, 0x2558, 0x2552, 0x2553, 0x256B, 0x256A, 0x2518, 0x250C, 0x2588, 0x2584, 0x258C, 0x2590, 0x2580,
        0x3B1, 0xDF, 0x393, 0x3C0, 0x3A3, 0x3C3, 0xB5, 0x3C4, 0x3A6, 0x398, 0x3A9, 0x3B4, 0x221E, 0x3C6, 0x3B5, 0x2229,
        0x2261, 0xB1, 0x2265, 0x2264, 0x2320, 0x2321, 0xF7, 0x2248, 0xB0, 0x2219, 0xB7, 0x221A, 0x207F, 0xB2, 0x25A0, 0xA0,
    ]

    // MARK: Entry data

    /// The whole decompressed content of an entry, refusing anything over `limit` bytes.
    func data(of entry: Entry, limit: Int = archiveMaxMessageBytes) throws -> [UInt8] {
        guard !entry.isEncrypted else { throw ZipError.encrypted }
        guard entry.method == 0 || entry.method == 8 else { throw ZipError.unsupportedMethod(entry.method) }
        guard entry.uncompressedSize <= UInt64(limit), entry.compressedSize <= UInt64(limit) * 2 + 1024 else { throw ZipError.tooLarge }
        let header = try read(at: entry.localHeaderOffset, count: 30)
        guard Self.u32(header, 0) == 0x0403_4B50 else { throw ZipError.corrupt("local header") }
        let start = entry.localHeaderOffset + 30 + UInt64(Self.u16(header, 26)) + UInt64(Self.u16(header, 28))
        let compressed = try read(at: start, count: Int(entry.compressedSize))
        if entry.method == 0 { return compressed }
        return try Self.inflate(compressed, expected: Int(entry.uncompressedSize), limit: limit)
    }

    /// Raw DEFLATE (RFC 1951) with the Compression framework's ZLIB algorithm.
    static func inflate(_ input: [UInt8], expected: Int, limit: Int) throws -> [UInt8] {
        if input.isEmpty { return [] }
        var stream = compression_stream(dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!, dst_size: 0,
                                        src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw ZipError.corrupt("inflate init")
        }
        defer { compression_stream_destroy(&stream) }
        var output = [UInt8]()
        output.reserveCapacity(min(max(expected, 64), limit))
        let chunk = 256 * 1024
        var buffer = [UInt8](repeating: 0, count: chunk)
        let status: compression_status = input.withUnsafeBufferPointer { src in
            stream.src_ptr = src.baseAddress!
            stream.src_size = src.count
            var s = COMPRESSION_STATUS_OK
            repeat {
                s = buffer.withUnsafeMutableBufferPointer { dst in
                    stream.dst_ptr = dst.baseAddress!
                    stream.dst_size = chunk
                    return compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                }
                let produced = chunk - stream.dst_size
                if output.count + produced > limit { return COMPRESSION_STATUS_ERROR }
                output.append(contentsOf: buffer[0..<produced])
                if s == COMPRESSION_STATUS_OK, produced == 0, stream.src_size == 0 { break }
            } while s == COMPRESSION_STATUS_OK
            return s
        }
        guard status == COMPRESSION_STATUS_END || (status == COMPRESSION_STATUS_OK && !output.isEmpty) else {
            throw ZipError.corrupt("inflate")
        }
        return output
    }

    func entry(named name: String) -> Entry? { index[name] }

    private var index: [String: Entry] = [:]
}
