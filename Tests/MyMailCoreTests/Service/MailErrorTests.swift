import Foundation
import Testing
@testable import MyMailCore

/// data-model.md MailError.reauthRequired / blockedByAdmin / googleScopeMissing / googleSignInFailed
@Suite("Google 登录相关的错误说明")
struct MailErrorTests {
    @Test func reauthRequiredExplainsReasonAndKeepsMail() {
        let revoked = MailError.reauthRequired(.revoked, detail: "invalid_grant: Token has been expired or revoked.")
        #expect(revoked.userMessage == "需要重新登录 Google 账号")
        #expect(revoked.advice.contains("撤销"))
        #expect(revoked.advice.contains("已下载的邮件都在"))
        #expect(revoked.serverDetail == "invalid_grant: Token has been expired or revoked.")

        #expect(MailError.reauthRequired(.clientChanged).advice.contains("登录配置已更改"))
        #expect(MailError.reauthRequired(.rejectedByServer).advice.contains("不再接受"))
        #expect(MailError.reauthRequired(.revoked).serverDetail == nil)
    }

    @Test func blockedByAdminNamesTheOrganisation() {
        let e = MailError.blockedByAdmin(domain: "brown.edu", detail: "admin_policy_enforced")
        #expect(e.userMessage == "brown.edu 的管理员不允许 inlook 访问邮件")
        #expect(e.advice.contains("不是密码问题"))
        #expect(e.advice.contains("IT"))
        #expect(e.serverDetail == "admin_policy_enforced")
    }

    @Test func scopeMissingAndSignInFailed() {
        #expect(MailError.googleScopeMissing.userMessage == "没有获得访问邮件的权限")
        #expect(MailError.googleScopeMissing.advice.contains("勾选"))
        let failed = MailError.googleSignInFailed("state 不一致")
        #expect(failed.userMessage == "Google 登录没有完成")
        #expect(failed.serverDetail == "state 不一致")
    }

    @Test func needsUserAction() {
        #expect(MailError.reauthRequired(.revoked).needsUserAction)
        #expect(MailError.blockedByAdmin(domain: "x.edu").needsUserAction)
        #expect(MailError.googleScopeMissing.needsUserAction)
        #expect(MailError.credentialsMissing.needsUserAction)
        #expect(MailError.authenticationFailed(serverMessage: "", provider: "gmail").needsUserAction)
        #expect(!MailError.timeout.needsUserAction)
        #expect(!MailError.connectionLost.needsUserAction)
        #expect(!MailError.cannotConnect(host: "oauth2.googleapis.com", underlying: "offline").needsUserAction)
        #expect(!MailError.googleSignInFailed("x").needsUserAction)
    }
}
