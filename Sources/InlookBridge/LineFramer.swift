import Foundation

/// Splits a byte stream into newline-terminated lines (MCP stdio framing, spec 008 contracts/bridge.md).
/// A line longer than `maxLine` is reported once as `.overflow` and dropped up to its terminating newline.
public struct LineFramer: Sendable {
    public enum Item: Equatable, Sendable {
        case line(Data)
        case overflow
    }

    public static let defaultMaxLine = 4 * 1024 * 1024

    public let maxLine: Int
    private var buffer = Data()
    private var discarding = false

    public init(maxLine: Int = LineFramer.defaultMaxLine) {
        self.maxLine = maxLine
    }

    /// Feeds bytes; returns the complete lines they finish, without the trailing `\n` (and `\r`).
    public mutating func append(_ bytes: Data) -> [Item] {
        var items: [Item] = []
        var rest = bytes[...]
        while let newline = rest.firstIndex(of: 0x0A) {
            let chunk = rest[rest.startIndex..<newline]
            rest = rest[rest.index(after: newline)...]
            if discarding {
                discarding = false
                buffer.removeAll(keepingCapacity: true)
                continue
            }
            if buffer.count + chunk.count > maxLine {
                buffer.removeAll(keepingCapacity: true)
                items.append(.overflow)
                continue
            }
            var line = buffer
            line.append(chunk)
            buffer.removeAll(keepingCapacity: true)
            if line.last == 0x0D { line.removeLast() }
            items.append(.line(line))
        }
        if !rest.isEmpty, !discarding {
            if buffer.count + rest.count > maxLine {
                buffer.removeAll(keepingCapacity: true)
                discarding = true
                items.append(.overflow)
            } else {
                buffer.append(rest)
            }
        }
        return items
    }

    /// Bytes of an unfinished line kept for the next `append`.
    public var pendingCount: Int { buffer.count }
}
