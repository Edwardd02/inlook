import Foundation
import Testing
@testable import MyMailCore

private struct FakeResolver: MXResolving {
    let records: [String: [String]]
    let calls = Counter()
    func mxHosts(for domain: String) async -> [String] {
        calls.increment()
        return records[domain] ?? []
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func increment() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

@Suite("按邮箱地址识别服务器")
struct ServerDiscoveryTests {
    @Test(arguments: [
        ("a@gmail.com", "imap.gmail.com"), ("a@qq.com", "imap.qq.com"), ("a@foxmail.com", "imap.qq.com"),
        ("a@163.com", "imap.163.com"), ("a@126.com", "imap.126.com"), ("a@icloud.com", "imap.mail.me.com"),
    ])
    func knownDomainsNeedNoLookup(email: String, host: String) async {
        let resolver = FakeResolver(records: [:])
        let r = await ServerDiscovery.discover(email: email, resolver: resolver)
        #expect(r?.host == host)
        #expect(r?.confident == true)
        #expect(resolver.calls.value == 0)
    }

    @Test(arguments: [
        (["aspmx.l.google.com", "alt1.aspmx.l.google.com"], "imap.gmail.com", "gmail", "Google"),
        (["smtp.google.com"], "imap.gmail.com", "gmail", "Google"),
        (["mx1.brown.edu.smtp.goog"], "imap.gmail.com", "gmail", "Google"),
        (["mxbiz1.qq.com", "mxbiz2.qq.com"], "imap.exmail.qq.com", "exmail", "腾讯企业邮"),
        (["qiye163mx01.mxmail.netease.com"], "imap.qiye.163.com", "custom", "网易企业邮"),
        (["mxw.mxhichina.com"], "imap.qiye.aliyun.com", "custom", "阿里企业邮"),
        (["mx01.mail.icloud.com"], "imap.mail.me.com", "icloud", "iCloud"),
        (["contoso-com.mail.protection.outlook.com"], "outlook.office365.com", "microsoft365", "Microsoft"),
    ])
    func hostedDomainsAreRecognisedFromMX(mx: [String], host: String, provider: String, hostedBy: String) {
        let r = ServerDiscovery.mapping(forMX: mx, domain: "example.edu")
        #expect(r?.host == host)
        #expect(r?.provider.id == provider)
        #expect(r?.hostedBy == hostedBy)
        #expect(r?.confident == true)
    }

    @Test func schoolDomainHostedByGoogle() async {
        let resolver = FakeResolver(records: ["brown.edu": ["aspmx.l.google.com"]])
        let r = await ServerDiscovery.discover(email: "someone@Brown.EDU", resolver: resolver)
        #expect(r?.host == "imap.gmail.com")
        #expect(r?.provider.id == "gmail")
        #expect(r?.summary.contains("Google") == true)
    }

    @Test func unknownDomainFallsBackAndIsNotConfident() async {
        let r = await ServerDiscovery.discover(email: "me@my-company.cn", resolver: FakeResolver(records: ["my-company.cn": ["mx.my-company.cn"]]))
        #expect(r?.host == "imap.my-company.cn")
        #expect(r?.confident == false)
        let none = await ServerDiscovery.discover(email: "me@nowhere.test", resolver: FakeResolver(records: [:]))
        #expect(none?.host == "imap.nowhere.test")
        #expect(none?.confident == false)
    }

    @Test func malformedAddressGivesNothing() async {
        #expect(await ServerDiscovery.discover(email: "no-at-sign", resolver: FakeResolver(records: [:])) == nil)
        #expect(await ServerDiscovery.discover(email: "a@", resolver: FakeResolver(records: [:])) == nil)
    }

    @Test func mxRecordDataIsParsed() {
        // preference 10, then "aspmx.l.google.com" in DNS wire format
        var rdata: [UInt8] = [0, 10]
        for label in ["aspmx", "l", "google", "com"] { rdata.append(UInt8(label.utf8.count)); rdata += Array(label.utf8) }
        rdata.append(0)
        #expect(SystemMXResolver.parseMX(rdata) == "aspmx.l.google.com")
        #expect(SystemMXResolver.parseMX([0]) == nil)
    }
}

/// Opt-in check against the real system resolver: `MYMAIL_LIVE_DNS=1 swift test --filter liveMX`.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MYMAIL_LIVE_DNS"] != nil))
func liveMX() async {
    let r = await ServerDiscovery.discover(email: "someone@brown.edu")
    print("brown.edu →", r?.host ?? "nil", r?.hostedBy ?? "-")
    #expect(r?.host == "imap.gmail.com")
}
