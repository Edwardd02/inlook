import Testing
@testable import MyMailCore

@Suite("账号模型")
struct AccountTests {
    @Test func validDraftGetsDefaults() throws {
        let a = try AccountDraft(email: " Me@Gmail.com ", providerID: "gmail", host: " imap.gmail.com ").validated()
        #expect(a.email == "Me@Gmail.com")
        #expect(a.host == "imap.gmail.com")
        #expect(a.username == "Me@Gmail.com")
        #expect(a.displayName == "Me@Gmail.com")
        #expect(a.port == 993)
        #expect(a.provider == "gmail")
    }

    @Test(arguments: ["abc", "@x.com", "a@", "a b@x.com", "a@@b.com"])
    func invalidEmails(email: String) {
        #expect(throws: MailError.self) {
            try AccountDraft(email: email, providerID: "custom", host: "imap.x.com").validated()
        }
    }

    @Test(arguments: ["", "imap://x.com", "imap x.com"])
    func invalidHosts(host: String) {
        #expect(throws: MailError.self) {
            try AccountDraft(email: "a@x.com", providerID: "custom", host: host).validated()
        }
    }

    @Test(arguments: [0, 70000])
    func invalidPorts(port: Int) {
        #expect(throws: MailError.self) {
            try AccountDraft(email: "a@x.com", providerID: "custom", host: "imap.x.com", port: port).validated()
        }
    }

    @Test(arguments: [
        ("a@gmail.com", "gmail"), ("a@googlemail.com", "gmail"), ("a@qq.com", "qq"), ("a@foxmail.com", "qq"),
        ("a@163.com", "163"), ("a@126.com", "126"), ("a@icloud.com", "icloud"), ("a@me.com", "icloud"),
        ("a@GMAIL.COM", "gmail"),
    ])
    func providerGuess(email: String, expected: String) {
        #expect(Provider.guess(forEmail: email)?.id == expected)
    }

    @Test func unknownDomainHasNoGuess() {
        #expect(Provider.guess(forEmail: "a@example.com") == nil)
    }

    @Test func gmailComesFirstAndEveryProviderExplainsItself() {
        #expect(Provider.all.first?.id == "gmail")
        #expect(Provider.all.last?.id == "custom")
        for p in Provider.all {
            #expect(!p.instructions.isEmpty)
            #expect(!p.passwordLabel.isEmpty)
            if p.id != "custom" { #expect(!p.host.isEmpty) }
        }
    }

    @Test func duplicateAccountIsRejected() async throws {
        let store = try MailStore(directory: makeTempDirectory())
        try await store.insertAccount(try AccountDraft(email: "me@qq.com", providerID: "qq", host: "imap.qq.com").validated())
        await #expect(throws: MailError.self) {
            try await store.insertAccount(try AccountDraft(email: "me@qq.com", providerID: "qq", host: "imap.qq.com").validated())
        }
    }

    @Test func inMemoryCredentials() throws {
        let c = InMemoryCredentialStore()
        try c.setPassword("secret", for: "a")
        #expect(c.password(for: "a") == "secret")
        c.deletePassword(for: "a")
        #expect(c.password(for: "a") == nil)
    }
}
