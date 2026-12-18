import Foundation
import dnssd

/// Looks up the mail exchangers (MX) of a domain.
public protocol MXResolving: Sendable {
    func mxHosts(for domain: String) async -> [String]
}

/// Uses the system resolver (dnssd) — no third-party service is contacted (research.md R105).
public struct SystemMXResolver: MXResolving {
    public var timeout: TimeInterval

    public init(timeout: TimeInterval = 3) { self.timeout = timeout }

    public func mxHosts(for domain: String) async -> [String] {
        let timeout = self.timeout
        return await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                c.resume(returning: MXQuery().run(domain: domain, timeout: timeout))
            }
        }
    }

    /// MX RDATA: 16-bit preference, then the exchange name in DNS wire format.
    static func parseMX(_ rdata: [UInt8]) -> String? {
        guard rdata.count > 3 else { return nil }
        var labels: [String] = []
        var i = 2
        while i < rdata.count {
            let n = Int(rdata[i])
            if n == 0 { break }
            guard n < 64, i + 1 + n <= rdata.count else { return nil }
            labels.append(String(decoding: rdata[(i + 1)..<(i + 1 + n)], as: UTF8.self))
            i += 1 + n
        }
        return labels.isEmpty ? nil : labels.joined(separator: ".").lowercased()
    }
}

private final class MXQuery: @unchecked Sendable {
    var hosts: [String] = []
    var done = false

    func run(domain: String, timeout: TimeInterval) -> [String] {
        var ref: DNSServiceRef?
        let context = Unmanaged.passUnretained(self).toOpaque()
        let err = DNSServiceQueryRecord(&ref, 0, 0, domain, UInt16(kDNSServiceType_MX), UInt16(kDNSServiceClass_IN), {
            _, flags, _, errorCode, _, _, _, rdlen, rdata, _, context in
            guard let context else { return }
            let q = Unmanaged<MXQuery>.fromOpaque(context).takeUnretainedValue()
            if errorCode == kDNSServiceErr_NoError, let rdata {
                let bytes = [UInt8](UnsafeRawBufferPointer(start: rdata, count: Int(rdlen)))
                if let host = SystemMXResolver.parseMX(bytes) { q.hosts.append(host) }
            }
            if errorCode != kDNSServiceErr_NoError || flags & kDNSServiceFlagsMoreComing == 0 { q.done = true }
        }, context)
        guard err == kDNSServiceErr_NoError, let ref else { return [] }
        defer { DNSServiceRefDeallocate(ref) }
        let fd = DNSServiceRefSockFD(ref)
        let deadline = Date().addingTimeInterval(timeout)
        while !done {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { break }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, Int32(remaining * 1000)) > 0 else { break }
            DNSServiceProcessResult(ref)
        }
        return hosts
    }
}

/// What the add-account form needs to know about an address (FR-119, FR-120).
public struct DiscoveredServer: Sendable, Equatable {
    public var provider: Provider
    public var host: String
    public var port: Int
    /// Who hosts a custom domain (“Google”, “腾讯企业邮”…); nil for well-known consumer domains.
    public var hostedBy: String?
    /// False when the server is only a guess; the form then opens the advanced settings for checking.
    public var confident: Bool

    /// One line for the form, e.g. “由 Google 托管 · 请使用应用专用密码”.
    public var summary: String {
        if let hostedBy {
            if hostedBy == "Microsoft" { return L10n.tr("由 Microsoft 托管 · 请使用 Microsoft 登录") }
            return L10n.tr("由 \(hostedBy) 托管 · 请使用\(provider.passwordLabel)")
        }
        if confident { return L10n.tr("\(provider.name) · 请使用\(provider.passwordLabel)") }
        return L10n.tr("未能自动识别，已推测服务器为 \(host)，请在高级设置中核对")
    }
}

public enum ServerDiscovery {
    public static func discover(email: String, resolver: any MXResolving = SystemMXResolver()) async -> DiscoveredServer? {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = trimmed.lastIndex(of: "@") else { return nil }
        let domain = trimmed[trimmed.index(after: at)...].lowercased()
        guard !domain.isEmpty, domain.contains(".") else { return nil }
        if let p = Provider.guess(forEmail: trimmed) {
            return DiscoveredServer(provider: p, host: p.host, port: p.port, hostedBy: nil, confident: true)
        }
        let mx = await resolver.mxHosts(for: domain)
        if let mapped = mapping(forMX: mx, domain: domain) { return mapped }
        let custom = Provider.find(id: "custom")!
        return DiscoveredServer(provider: custom, host: "imap.\(domain)", port: 993, hostedBy: nil, confident: false)
    }

    /// Maps MX host names to the provider hosting a domain (research.md R105).
    public static func mapping(forMX hosts: [String], domain: String) -> DiscoveredServer? {
        let rules: [(suffixes: [String], provider: String, host: String, hostedBy: String)] = [
            (["google.com", "googlemail.com", "smtp.goog"], "gmail", "imap.gmail.com", "Google"),
            (["qq.com"], "exmail", "imap.exmail.qq.com", L10n.tr("腾讯企业邮")),
            (["qiye.163.com", "ym.163.com", "mxmail.netease.com"], "custom", "imap.qiye.163.com", L10n.tr("网易企业邮")),
            (["mxhichina.com", "aliyun.com"], "custom", "imap.qiye.aliyun.com", L10n.tr("阿里企业邮")),
            (["icloud.com", "me.com"], "icloud", "imap.mail.me.com", "iCloud"),
            (["outlook.com", "hotmail.com"], "microsoft365", "outlook.office365.com", "Microsoft"),
        ]
        for host in hosts.map({ $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }) {
            for rule in rules where rule.suffixes.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
                guard let p = Provider.find(id: rule.provider) else { continue }
                return DiscoveredServer(provider: p, host: rule.host, port: 993, hostedBy: rule.hostedBy, confident: true)
            }
        }
        return nil
    }
}
