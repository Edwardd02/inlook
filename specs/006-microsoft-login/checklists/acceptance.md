# 006 验收记录

日期：2026-12-17 · 构建：macOS 15 / Swift 6 · 状态：自动与模拟验收通过，真实租户验收待办。

- Microsoft 授权码+PKCE、state、nonce、aud/iss/租户/邮箱身份检查、重复参数拒绝、错误分类、续期令牌轮换、并发刷新合并、移除期间迟到的刷新防护：`MicrosoftTests`、`MicrosoftServiceTests`。
- IMAP OAuth 探测、重新授权身份匹配、密码账号迁移前探测、签名与草稿保留、旧数据库 `account.auth` 约束迁移：`MicrosoftServiceTests`。
- 添加账号、重新登录、微软登录缺失配置说明；隔离演示数据库中的 Outlook 自动识别已检查。
- 官方公开客户端配置与打包脚本已实现；Release 应用完成 Apple Development 签名。
- 真实微软个人/组织登录、组织管理员阻止场景、真实 IMAP/SMTP AUTH 与实际投递未执行：需要用户配置 Entra 客户端和专用许可邮箱。

完整回归：304 项核心测试与 16 项界面逻辑测试通过（两个需显式启用的演示/网络测试默认跳过）；发布构建、应用 Info.plist 校验与签名完整性验证通过。

使用虚构公开客户端 ID 验证打包脚本，Google 和 Microsoft 回调协议能同时存在；交付包保留现有 Google 配置，未写入虚构 Microsoft ID。
