import Foundation

/// Refuses writes when the volume is nearly full (FR-035, research.md R15). The free-space reading is
/// injectable so tests can simulate a full disk.
struct DiskGuard: Sendable {
    static let minimumFreeBytes: Int64 = 500 * 1024 * 1024

    let directory: URL
    let availableBytes: @Sendable (URL) -> Int64

    func check(needing extra: Int64 = 0) throws {
        let free = availableBytes(directory)
        if free < Self.minimumFreeBytes + extra { throw MailError.diskFull(availableBytes: free) }
    }
}
