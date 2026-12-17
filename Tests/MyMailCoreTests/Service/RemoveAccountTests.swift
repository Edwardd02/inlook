import Foundation
import Testing
@testable import MyMailCore

@Suite("删除账号与本地存储")
struct RemoveAccountTests {
    @Test func removesEverythingLocalAndNothingOnTheServer() async throws {
        let server = FakeIMAPServer()
        server.addMessages(count: 5) { MessageSpec(subject: "邮件 \($0)", attachments: [FakeAttachment(name: "a\($0).pdf", mime: "application/pdf", data: [1, 2, 3])]) }
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        let item = try #require(try await h.inboxPage().first)
        let att = try #require(try await h.service.message(item.id).attachments.first)
        let cached = try await h.service.attachmentFile(att.id)
        let logBefore = server.log.count

        await h.service.removeAccount(account.id)

        #expect(await h.service.accounts().isEmpty)
        for table in ["account", "folder", "message", "message_body", "attachment"] {
            #expect(try await h.store.rowCount(table) == 0)
        }
        #expect(try await h.store.ftsRowIDs(matching: "邮件 1").isEmpty)
        #expect(h.credentials.password(for: account.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: cached.path))
        #expect(server.uids().count == 5)
        let after = server.log.dropFirst(logBefore)
        #expect(after.allSatisfy { $0.hasPrefix("LOGOUT") })
    }

    @Test func otherAccountsAreKept() async throws {
        let gmail = FakeIMAPServer()
        gmail.addMessages(count: 2)
        let qq = FakeIMAPServer(options: .init(username: "me@qq.com", password: "code", style: .qq))
        qq.addMessages(count: 3)
        let h = try ServiceHarness(gmail, servers: ["imap.qq.com": qq])
        let a = try await h.addAccount(gmail)
        let b = try await h.service.addAccount(AccountDraft(email: "me@qq.com", providerID: "qq", host: "imap.qq.com"), password: "code", startSync: false)
        await h.service.syncNow(a.id)
        await h.service.syncNow(b.id)
        await h.service.removeAccount(a.id)
        #expect(await h.service.accounts().map(\.id) == [b.id])
        #expect(try await h.inboxPage().count == 3)
    }

    @Test func storageUsageAndClearingTheCache() async throws {
        let server = FakeIMAPServer()
        server.addMessage(MessageSpec(subject: "附件", attachments: [FakeAttachment(name: "big.bin", mime: "application/octet-stream", data: Array(repeating: 7, count: 200_000))]))
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        let item = try #require(try await h.inboxPage().first)
        let att = try #require(try await h.service.message(item.id).attachments.first)
        _ = try await h.service.attachmentFile(att.id)

        let usage = await h.service.storageUsage()
        #expect(usage.databaseBytes > 0)
        #expect(usage.cacheBytes >= 200_000)
        await h.service.clearCache()
        #expect(await h.service.storageUsage().cacheBytes < 10_000)
    }
}

extension RemoveAccountTests {
    @Test func reusedAttachmentNameAfterMailboxResetGetsNewContents() async throws {
        let server = FakeIMAPServer()
        let h = try ServiceHarness(server)
        let a = try await h.addAccount(server)
        for byte: UInt8 in [1, 2] {
            server.addMessage(MessageSpec(attachments: [FakeAttachment(name: "a.pdf", mime: "application/pdf", data: [byte])]))
            await h.service.syncNow(a.id)
            let item = try #require(try await h.inboxPage().first)
            let att = try #require(try await h.service.message(item.id).attachments.first)
            let url = try await h.service.attachmentFile(att.id)
            #expect(try Data(contentsOf: url) == Data([byte]))
            server.remove(uid: UInt32(byte))
            server.changeUIDValidity()
        }
    }
}

extension RemoveAccountTests {
    @Test func cacheEvictsOldestAndPreservesFileBeingOpened() async throws {
        let h = try ServiceHarness(FakeIMAPServer())
        let root = h.service.cacheDirectory.appendingPathComponent("attachments")
        var files: [URL] = []
        for i in 0...2 {
            let dir = root.appendingPathComponent(String(i))
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("sample.bin")
            try Data().write(to: file)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: 180 * 1024 * 1024)
            try handle.close()
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(i))], ofItemAtPath: file.path)
            files.append(file)
        }
        await h.service.trimCacheIfNeeded(keeping: files[0])
        #expect(files.map { FileManager.default.fileExists(atPath: $0.path) } == [true, false, true])
        await h.service.clearCache()
    }
}

// MARK: - Google accounts (FR-221)

extension RemoveAccountTests {
    @Test func removingGoogleAccountDeletesAndRevokesGrant() async throws {
        let server = FakeIMAPServer(options: .init(username: "a@gmail.com"))
        let h = try ServiceHarness(server)
        let account = try await h.addGoogleAccount(server)
        let refreshToken = try #require(h.grants.grant(for: account.id)?.refreshToken)
        await h.service.removeAccount(account.id)
        await h.service.revocation?.value
        #expect(h.grants.grant(for: account.id) == nil)
        #expect(await h.service.accounts().isEmpty)
        #expect(h.google.revokeCount == 1)
        #expect(h.google.requests.last?.form["token"] == refreshToken)
    }

    @Test func failedRevocationDoesNotBlockRemoval() async throws {
        let server = FakeIMAPServer(options: .init(username: "a@gmail.com"))
        let google = FakeGoogleAuthServer(email: "a@gmail.com")
        let h = try ServiceHarness(server, google: google)
        let account = try await h.addGoogleAccount(server)
        google.refreshBehavior = .network(.notConnectedToInternet) // the network is down
        await h.service.removeAccount(account.id)
        await h.service.revocation?.value
        #expect(await h.service.accounts().isEmpty)
        #expect(h.grants.grant(for: account.id) == nil)
    }
}
