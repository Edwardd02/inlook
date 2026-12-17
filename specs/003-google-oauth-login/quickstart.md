# Quickstart: 验证“用 Google 登录”

## 前提

1. 按 [google-cloud-setup.md](./google-cloud-setup.md) 创建好“iOS”类型的 OAuth 客户端，并已发布为“正式版”。
2. 写入本地配置（不提交）：

   ```bash
   cp Config/google-oauth.env.example Config/google-oauth.env
   # 编辑 Config/google-oauth.env，填入 GOOGLE_CLIENT_ID=xxxx.apps.googleusercontent.com
   ```

3. 构建：`scripts/build-app.sh`，输出应包含“已写入 Google 登录客户端”。

## 自动化测试

```bash
swift test
swift test --filter "GoogleSignInTests|GoogleOAuth|GoogleTokenProvider|XOAuth2|GoogleAccount|Migration"
```

期望：全部通过；`XOAuth2Tests` 确认日志中不出现 access token；`GoogleTokenProviderTests` 确认网络错误不会被归为“需要重新登录”。

`GoogleSignInTests` 用虚构授权码模拟默认浏览器回调和系统认证窗口的后台队列回调。无关链接、旧标签页和重复回调都不能结束新登录。检查打包结果时，确认 `CFBundleURLTypes` 注册的协议名与客户端 ID 对应，勿在日志中记录授权链接。

## 手动验证（对应 spec 验收场景）

| # | 步骤 | 期望 |
|---|---|---|
| 1 | 添加账号，输入个人 gmail.com 地址 | 无密码框，主按钮“用 Google 登录”（US1-1） |
| 2 | 输入 brown.edu 地址 | 注明“由 Google 托管”，同样是“用 Google 登录”（US1-2） |
| 3 | 点“用 Google 登录” | 系统默认浏览器打开 Google 页面，邮箱已预填。授权后如询问是否打开 inlook，选择“打开”（US1-3） |
| 4 | 在“Google 尚未验证此应用”页面点“高级 → 转到 inlook”，同意授权 | 自动回到 inlook，账号出现，收件箱 10 秒内开始出现邮件（US1-4、SC-201） |
| 5 | 再次添加同一地址 | 提示“这个邮箱已经添加过了”（US1-7） |
| 6 | 添加时故意在 Google 页面切换到另一个账号 | 确认框“你登录的是…，不是…”（US1-5） |
| 7 | 在 Google 拒绝授权，或关闭标签页后回 inlook 点“取消登录” | 回到添加窗口，可重试，无错误。学校域名下出现灰色说明（US1-6） |
| 8 | 退出 inlook、重启电脑后再打开 | 照常收信，不要求登录（US2-1） |
| 9 | 打开 myaccount.google.com → 安全性 → 第三方应用 → 删除 inlook 的访问；在 inlook 按 ⌘R | 侧边栏“需要重新登录”，邮件仍可读可搜（US2-2、US2-4、SC-204） |
| 10 | 点“重新登录”并完成 | 同步恢复，已有邮件不重新下载（US2-3） |
| 11 | 断开 Wi-Fi，按 ⌘R | 显示网络类临时错误，而不是“需要重新登录”（US2-5、SC-205） |
| 12 | 若 brown.edu 被拦截 | Google 页面显示“访问被阻止”；关闭后 inlook 显示灰色说明；若是已有账号被拦截，侧边栏显示“被管理员拦截”（US3） |
| 13 | 添加窗口展开“高级”，打开“改用应用专用密码” | 出现密码框，按 002 方式添加（US4-1） |
| 14 | 对一个旧的应用专用密码 Gmail 账号：设置 → 账号 →“改用 Google 登录…” | 完成后登录方式显示“Google 登录”，邮件不重新下载（US4-3） |
| 15 | 删除 `Config/google-oauth.env` 后重新构建 | 不出现“用 Google 登录”，Gmail 回到应用专用密码界面（FR-222） |
| 16 | 设置 → 账号 → 删除 Google 账号 | 账号消失；钥匙串中 `MyMail.GoogleOAuth` 对应项被删除（FR-221） |

钥匙串检查：

```bash
security find-generic-password -s MyMail.GoogleOAuth   # 删除账号后应找不到
```
