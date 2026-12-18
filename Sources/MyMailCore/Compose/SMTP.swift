import CSMTP
import Foundation

public enum SentCopyPolicy: String, Codable, Sendable, Equatable {
    case automatic, unknown, append
}

struct SMTPEndpoint: Sendable {
    let host: String
    let port: Int
    let copy: SentCopyPolicy
    let security: SMTPSecurity

    init(settings: SMTPSettings) { host = settings.host; port = settings.port; copy = settings.copy; security = settings.security }

    init?(account: Account) {
        if account.auth == .password, let settings = account.smtp { self.init(settings: settings); return }
        if account.auth == .microsoft, account.host.lowercased() == "outlook.office365.com", account.port == 993 {
            self.init(settings: SMTPSettings(host: account.provider == "outlook" ? "smtp-mail.outlook.com" : "smtp.office365.com", port: 587, security: .startTLS, username: account.username, useAccountPassword: true, copy: .unknown)); return
        }
        guard let preset = Provider.find(id: account.provider),
              account.host.lowercased() == preset.host, account.port == preset.port,
              account.auth != .google || preset.id == "gmail" else { return nil }
        let host: String
        switch preset.id {
        case "gmail": host = "smtp.gmail.com"
        case "icloud": host = "smtp.mail.me.com"
        case "qq": host = "smtp.qq.com"
        case "exmail": host = "smtp.exmail.qq.com"
        case "163": host = "smtp.163.com"
        case "126": host = "smtp.126.com"
        default: return nil
        }
        self.init(settings: SMTPSettings(host: host, port: preset.id == "icloud" ? 587 : 465, security: preset.id == "icloud" ? .startTLS : .tls, username: account.username, useAccountPassword: true, copy: preset.id == "gmail" ? .automatic : .unknown))
    }
}

struct SMTPRequest: Sendable {
    let endpoint: SMTPEndpoint
    let username: String
    let secret: String
    let oauth: Bool
    let from: String
    let recipients: [String]
    let file: URL
}

enum SMTPResult: Sendable, Equatable {
    case accepted
    case uncertain
    case rejected(String)
}

protocol MailSubmitting: Sendable {
    func submit(_ request: SMTPRequest) async -> SMTPResult
    func verify(_ request: SMTPRequest) async -> SMTPResult
}

extension MailSubmitting {
    func verify(_ request: SMTPRequest) async -> SMTPResult { .rejected(L10n.tr("此发件服务无法验证连接")) }
}

struct CurlSMTP: MailSubmitting {
    private static let initialized = curl_global_init(Int(CURL_GLOBAL_DEFAULT)) == CURLE_OK
    private let testSocket: Int32
    private let certificate: URL?

    init() {
        testSocket = -1
        certificate = nil
    }

    init(testSocket: Int32, certificate: URL?) {
        self.testSocket = testSocket
        self.certificate = certificate
    }

    func submit(_ request: SMTPRequest) async -> SMTPResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: submitBlocking(request))
            }
        }
    }

    func verify(_ request: SMTPRequest) async -> SMTPResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard Self.initialized, !request.secret.isEmpty, !request.secret.contains(where: { $0.isNewline || $0 == "\0" }) else {
                    continuation.resume(returning: .rejected(L10n.tr("发件凭据不完整"))); return
                }
                let host = testSocket >= 0 ? "127.0.0.1" : request.endpoint.host
                let scheme = request.endpoint.security == .tls ? "smtps" : "smtp"
                let response = smtp_submit("\(scheme)://\(host):\(request.endpoint.port)", request.username, request.secret, false,
                                           nil, nil, 0, nil, testSocket, certificate?.path)
                let result: SMTPResult
                if response.status == CURLE_OK && response.reply == 250 {
                    result = .accepted
                } else if response.status == CURLE_LOGIN_DENIED || [530, 534, 535].contains(response.reply) {
                    result = .rejected(L10n.tr("发件认证失败，请检查用户名、密码或授权码及 SMTP 权限"))
                } else if response.status == CURLE_PEER_FAILED_VERIFICATION {
                    result = .rejected(L10n.tr("发件服务器证书校验失败，请核对主机名及证书有效期"))
                } else if [CURLE_SSL_CONNECT_ERROR, CURLE_USE_SSL_FAILED].contains(response.status) {
                    result = .rejected(L10n.tr("无法建立安全连接，请核对 TLS / STARTTLS 方式和端口"))
                } else if (400...599).contains(response.reply) {
                    result = .rejected(L10n.tr("发件服务器拒绝验证（\(response.reply)），请核对 SMTP 服务权限"))
                } else {
                    result = .rejected(L10n.tr("无法连接发件服务器，请检查主机、端口和网络后重试"))
                }
                continuation.resume(returning: result)
            }
        }
    }

    private func submitBlocking(_ request: SMTPRequest) -> SMTPResult {
        guard Self.initialized else { return .rejected(L10n.tr("无法启动发信服务，请稍后重试")) }
        guard !request.recipients.isEmpty,
              ([request.from, request.username, request.secret] + request.recipients).allSatisfy({
                  !$0.isEmpty && !$0.contains(where: { $0.isNewline || $0 == "\0" })
              }) else { return .rejected(L10n.tr("发信信息不完整，请检查账号和收件地址")) }
        let addresses = request.recipients.map { strdup($0) }
        defer { addresses.forEach { free($0) } }
        guard !addresses.contains(nil) else { return .rejected(L10n.tr("无法准备收件地址，请稍后重试")) }
        let scheme = request.endpoint.security == .tls ? "smtps" : "smtp"
        let host = testSocket >= 0 ? "127.0.0.1" : request.endpoint.host
        let url = "\(scheme)://\(host):\(request.endpoint.port)"
        let response = smtp_submit(url, request.username, request.secret, request.oauth, request.from,
                                   addresses.map { UnsafePointer($0) }, addresses.count,
                                   request.file.path, testSocket, certificate?.path)

        // A previous RCPT 250 cannot prove delivery. Require a complete upload and
        // libcurl's successful DATA completion. A missing final reply is ambiguous.
        if response.read_complete && response.status == CURLE_OK && response.reply == 250 {
            return .accepted
        }
        if response.status == CURLE_LOGIN_DENIED || [530, 534, 535].contains(response.reply) {
            return .rejected(L10n.tr("发信认证失败，请检查授权或切换发件账号"))
        }
        if (400...599).contains(response.reply) {
            return .rejected(L10n.tr("发件服务器拒绝了邮件（\(response.reply)），请检查收件地址和发信权限"))
        }
        if response.read_complete { return .uncertain }
        switch response.status {
        case CURLE_PEER_FAILED_VERIFICATION, CURLE_SSL_CONNECT_ERROR, CURLE_USE_SSL_FAILED:
            return .rejected(L10n.tr("无法与发件服务器建立安全连接，请检查网络或切换账号"))
        case CURLE_READ_ERROR, CURLE_ABORTED_BY_CALLBACK:
            return .rejected(L10n.tr("无法读取待发邮件，请检查附件后重试"))
        default:
            return .rejected(L10n.tr("无法连接发件服务器，请检查网络后重试"))
        }
    }
}
