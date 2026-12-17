import Foundation

public struct DiscoveredFolder: Sendable, Equatable {
    public var role: FolderRole
    public var path: String
    public var displayName: String
}

public struct DiscoveredFolders: Sendable, Equatable {
    public var inbox: DiscoveredFolder
    public var sent: DiscoveredFolder?
    public var junk: DiscoveredFolder?
}

/// Finds the inbox, sent and junk folders without user setup (FR-008, FR-106, research.md R4, R102):
/// LIST special-use attribute → XLIST attribute → decoded name.
enum FolderDiscovery {
    static let sentNames = ["sent", "sent messages", "sent items", "sent mail", "已发送", "已发邮件", "已发送邮件", "寄件備份", "寄件备份"]
    static let junkNames = ["junk", "spam", "junk e-mail", "junk email", "bulk mail", "垃圾邮件", "垃圾箱", "垃圾郵件"]

    static func discover(using conn: IMAPConnection) async throws -> DiscoveredFolders {
        let listed = try await conn.list()
        let selectable = listed.filter { !$0.hasAttribute(#"\Noselect"#) && !$0.hasAttribute(#"\NonExistent"#) }

        let inboxInfo = selectable.first { $0.path.uppercased() == "INBOX" } ?? selectable.first { $0.hasAttribute(#"\Inbox"#) }
        let inbox = DiscoveredFolder(role: .inbox, path: inboxInfo?.path ?? "INBOX", displayName: "收件箱")

        var sentInfo = selectable.first { $0.hasAttribute(#"\Sent"#) }
        if sentInfo == nil, await conn.capabilities.contains("XLIST") {
            let x = (try? await conn.list(xlist: true)) ?? []
            sentInfo = x.first { $0.hasAttribute(#"\Sent"#) && !$0.hasAttribute(#"\Noselect"#) }
        }
        if sentInfo == nil {
            sentInfo = selectable.first { info in
                let full = ModifiedUTF7.decode(info.path).lowercased()
                return sentNames.contains(leaf(full, delimiter: info.delimiter)) || sentNames.contains(full)
            }
        }
        let sent = sentInfo.map {
            DiscoveredFolder(role: .sent, path: $0.path, displayName: leaf(ModifiedUTF7.decode($0.path), delimiter: $0.delimiter))
        }

        var junkInfo = selectable.first { $0.hasAttribute(#"\Junk"#) }
        if junkInfo == nil, await conn.capabilities.contains("XLIST") {
            let x = (try? await conn.list(xlist: true)) ?? []
            junkInfo = x.first { ($0.hasAttribute(#"\Spam"#) || $0.hasAttribute(#"\Junk"#)) && !$0.hasAttribute(#"\Noselect"#) }
        }
        if junkInfo == nil {
            junkInfo = selectable.first { info in
                let full = ModifiedUTF7.decode(info.path).lowercased()
                return junkNames.contains(leaf(full, delimiter: info.delimiter)) || junkNames.contains(full)
            }
        }
        let junk = junkInfo.map {
            DiscoveredFolder(role: .junk, path: $0.path, displayName: leaf(ModifiedUTF7.decode($0.path), delimiter: $0.delimiter))
        }
        return DiscoveredFolders(inbox: inbox, sent: sent, junk: junk)
    }

    static func leaf(_ name: String, delimiter: String?) -> String {
        guard let d = delimiter, !d.isEmpty, let r = name.range(of: d, options: .backwards) else { return name }
        let tail = name[r.upperBound...]
        return tail.isEmpty ? name : String(tail)
    }
}
