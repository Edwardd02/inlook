import Foundation
import CryptoKit

/// Original messages of archives, one LZFSE-compressed file per distinct message, named by its SHA-256
/// (spec 009 research R902): `archives/<account id>/<first 2 hex>/<sha256>.eml.lzfse`.
/// The same message in two folders, or imported twice, is stored once. Deleting an archive deletes its directory.
public struct ArchiveBlobStore: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    static let suffix = ".eml.lzfse"

    public static func hash(_ raw: [UInt8]) -> String {
        SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined()
    }

    public func directory(account: String) -> URL {
        root.appendingPathComponent(account, isDirectory: true)
    }

    func url(account: String, blob: String) -> URL {
        directory(account: account)
            .appendingPathComponent(String(blob.prefix(2)), isDirectory: true)
            .appendingPathComponent(blob + Self.suffix)
    }

    public func exists(account: String, blob: String) -> Bool {
        FileManager.default.fileExists(atPath: url(account: account, blob: blob).path)
    }

    /// Writes the message unless an identical one is already stored. Returns its hash and the bytes written (0 if
    /// it already existed). A temporary file is renamed into place, so a crash never leaves half a file under the name.
    @discardableResult
    public func write(_ raw: [UInt8], account: String) throws -> (blob: String, written: Int64) {
        let blob = Self.hash(raw)
        let target = url(account: account, blob: blob)
        if FileManager.default.fileExists(atPath: target.path) { return (blob, 0) }
        let dir = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = raw.isEmpty ? Data() : try (Data(raw) as NSData).compressed(using: .lzfse) as Data
        let temp = dir.appendingPathComponent(".tmp-" + UUID().uuidString)
        do {
            try data.write(to: temp)
            if FileManager.default.fileExists(atPath: target.path) {
                try? FileManager.default.removeItem(at: temp)
                return (blob, 0)
            }
            try FileManager.default.moveItem(at: temp, to: target)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            if FileManager.default.fileExists(atPath: target.path) { return (blob, 0) }
            throw error
        }
        return (blob, Int64(data.count))
    }

    public func read(account: String, blob: String) throws -> [UInt8] {
        let data = try Data(contentsOf: url(account: account, blob: blob))
        if data.isEmpty { return [] }
        return [UInt8](try (data as NSData).decompressed(using: .lzfse) as Data)
    }

    /// Bytes used on disk by one archive's originals.
    public func size(account: String) -> Int64 {
        MailService.directorySize(directory(account: account))
    }

    /// Hashes of every stored original of an account, including stray temporary files (returned as nil names).
    func storedBlobs(account: String) -> [(blob: String?, url: URL)] {
        guard let e = FileManager.default.enumerator(at: directory(account: account), includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var out: [(String?, URL)] = []
        for case let url as URL in e {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let name = url.lastPathComponent
            if name.hasSuffix(Self.suffix) {
                let blob = String(name.dropLast(Self.suffix.count))
                out.append((blob.count == 64 ? blob : nil, url))
            } else {
                out.append((nil, url))
            }
        }
        return out
    }

    /// Removes originals no message refers to (written just before a transaction that failed) and temporary files.
    /// Returns how many files were removed.
    @discardableResult
    public func removeOrphans(account: String, keeping referenced: Set<String>) -> Int {
        var removed = 0
        for (blob, url) in storedBlobs(account: account) where blob.map({ !referenced.contains($0) }) ?? true {
            if (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    public func removeAll(account: String) {
        try? FileManager.default.removeItem(at: directory(account: account))
    }
}
