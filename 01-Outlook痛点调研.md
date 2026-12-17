# Outlook 痛点调研

> 整理时间：2026-12-16
> 用途：给自己做的邮件客户端（暂名 MyMail）当需求依据。
> 说明：内容多来自微软官方的“已知问题”页面、微软社区论坛和科技媒体，属于用户反馈，不是统计数据。

---

## 一、搜索（吐槽最多）

| 问题 | 具体表现 | 来源 |
|---|---|---|
| 搜索慢 | 搜每月主题相同的邮件要等几分钟，最后出来的还是旧邮件 | [Tech Community](https://techcommunity.microsoft.com/discussions/outlookgeneral/outlook-search-is-now-totally-useless/3978040/replies/4236166) |
| 搜不到 | 同一封邮件，Mac 访达能秒搜到，Outlook 里搜不到 | 同上 |
| 依赖系统索引 | 经典版依赖 Windows Search 索引，索引一坏就搜不到；重建索引要一个多小时 | [微软支持](https://support.microsoft.com/office/22124db2-e7c6-48ec-953d-790378cc49db) / [MS Q&A](https://learn.microsoft.com/en-us/answers/a/9312523) |
| 新邮件搜不到 | Win11 上搜索可能不显示最近的邮件（官方已知问题） | [微软支持](https://support.microsoft.com/en-US/Support/known-issues/outlook-search-might-not-display-recent-emails-on-windows-11) |
| 匹配规则反直觉 | 只做前缀匹配，数字和字母连在一起算一个词，搜“365”找不到“Microsoft365” | [微软帮助](https://support.microsoft.com/zh-CN/Outlook/getstarted/how-to-search-in-outlook) |
| 建议搜索坏掉 | 点选“建议搜索”返回“无结果”；结果不全、不准 | [微软已知问题](https://support.microsoft.com/zh-cn/support/known-issues/no-results-when-searching-in-outlook-with-suggested-searches-for-specific-queries) |
| 搜索导致崩溃 | 经典版搜共享邮箱会崩溃；Mac 版搜索时无响应 | [微软已知问题](https://support.microsoft.com/zh-CN/Support/known-issues/classic-outlook-issues-with-service-assisted-search-for-shared-mailboxes) / [Mac](https://support.microsoft.com/lt-LT/Support/known-issues/outlook-for-mac-stops-responding-when-using-the-search-feature) |

**MyMail 怎么做：** 本地建全文索引（如 SQLite FTS5），支持子串和中文分词，新邮件到达立刻入索引，搜索边输入边出结果。

---

## 二、性能：卡、慢、吃内存

| 问题 | 具体表现 | 来源 |
|---|---|---|
| 点击有延迟 | 新版点一下要等一会儿才有反应，“感觉像个网页，因为它就是网页” | [Yahoo/科技评论](https://sg.news.yahoo.com/actually-hate-outlook-windows-110330781.html) |
| 内存大 | 新版约 373MB，旧的“邮件”应用约 100MB | 同上 |
| 没有缓存 | 新版往前翻几个月的邮件，每页都要重新加载，要好几分钟 | [MS Q&A](https://learn.microsoft.com/en-us/answers/a/9448264) |
| 经典版冻结 | 经常“未响应”，安全模式下也会卡；邮箱或 OST 文件大了以后更严重 | [微软排错文档](https://learn.microsoft.com/en-us/troubleshoot/outlook/performance/outlook-not-responding-error-or-outlook-freezes) / [论坛](https://techcommunity.microsoft.com/discussions/outlookgeneral/classic-outlook-keeps-not-responding-and-freezing/4484503) |
| 共享邮箱拖垮 OST | 共享邮箱默认全缓存进同一个 OST，触到内部上限后变慢，还报出误导性的“邮箱已满” | [MS Q&A](https://learn.microsoft.com/en-us/answers/questions/5741416/my-outlook-(classic)-sending-and-receiving-capacit) |
| 网页版用久就卡 | 用了 5 到 10 分钟就不好用了，清缓存也没用 | [Mozilla 支持](https://support.mozilla.org/zh-CN/questions/1387804) |

**MyMail 怎么做：** 原生或轻量壳；邮件列表虚拟滚动；本地缓存优先，网络只做增量同步；后台同步不阻塞界面。

---

## 三、同步与收发 bug

- Mac 版和手机版会时不时停止同步（官方“调查中”）—— [微软已知问题 Mac](https://support.microsoft.com/office/54afa5e3-db38-422a-9d94-3b55330ded8e)
- 新版 Mac Outlook 用 IMAP 很慢，经常提示“无法下载此邮件”—— [MS Q&A](https://learn.microsoft.com/en-us/answers/questions/5854125/outlook-for-mac-(new-outlook)-with-imap-account-is)
- 升级 macOS 后发不出邮件；部分邮箱服务商报 SMTP -3253 错误 —— [MS Q&A](https://learn.microsoft.com/en-us/answers/a/12536945) / [微软支持](https://support.microsoft.com/en-au/topic/outlook-for-mac-fails-to-send-email-with-smtp-error-3253-or-connection-to-the-server-failed-or-dropped-2e2b9944-05b6-42d3-90bd-a56bf3537369)
- 旧版 Mac：回复或转发时不带原文；地址自动补全失效 —— 同上已知问题页
- 切换到新版后，6 个 IMAP 账号全被清掉，要重新配置 —— [Tech Community](https://techcommunity.microsoft.com/t5/outlook/new-outlook-issues/m-p/3896364)
- 新版所有邮件都经过微软服务器中转（隐私顾虑）—— 同上

**MyMail 怎么做：** 直连 IMAP/SMTP（不经过第三方服务器）；同步状态看得见（最后同步时间、出错原因）；发送失败时明确提示并保留在发件箱里可以重试。

---

## 四、广告与打扰

- 免费账户收件箱里有广告，长得像真邮件，只有一个很小的“Ad”标记 —— [Windows Report](https://windowsreport.com/microsoft-forces-ads-outlook-inbox/) / [微软说明](https://support.microsoft.com/office/about-ads-in-outlook-426f5993-75d8-4898-8f27-9ee0008692a0)
- 广告从“其他”栏扩散到了“重点”栏；手机版在 App Store 被大量一星差评 —— [Search Engine Land](https://searchengineland.com/microsoft-is-now-putting-ads-in-outlook-mobile-387401) / [iMore](https://www.imore.com/iphone/use-outlook-as-your-ios-email-app-you-may-notice-more-ads)
- 要去掉广告只能买 Microsoft 365 订阅
- 新版推送通知有延迟 —— [Yahoo](https://sg.news.yahoo.com/actually-hate-outlook-windows-110330781.html)

**MyMail 怎么做：** 零广告；不搞“重点/其他”这种黑盒分类（或做成可选、规则透明）。

---

## 五、功能缺失与定制性差（新版 Outlook）

- 视图、窗格、功能区都不能自定义 —— [MS Q&A](https://learn.microsoft.com/en-us/answers/a/12649484)
- 不支持 COM 插件，只支持网页插件，很多人的工作流因此断掉 —— 同上
- 附件不能拖到其他窗口；共享邮箱管理不方便 —— [MS Q&A](https://learn.microsoft.com/en-us/answers/a/9448264)
- 被强推：“试用新版 Outlook”开关；旧的“邮件”应用被替换 —— [Yahoo](https://sg.news.yahoo.com/actually-hate-outlook-windows-110330781.html)
- 新旧版本（经典版、新版、网页版、Mac 新旧版）体验不一致；旧版 Mac Outlook 已于 2026 年 10 月停止支持

**MyMail 怎么做：** 布局可调（列表、阅读窗格的位置和宽度）；键盘快捷键齐全；附件支持拖拽进出。

---

## 六、MyMail 第一版需求（只为“查个邮件”）

按优先级排：

1. **秒开、秒搜**：本地全文搜索，支持中文和子串
2. **多账号统一收件箱**：IMAP（Gmail、QQ、163、Outlook.com、企业邮箱）
3. **干净的阅读体验**：无广告；默认阻止远程图片（防追踪），可以一键加载
4. **同步状态透明**：看得到是否已同步、哪里出了错
5. **基础收发**：回复、转发（带原文）、附件拖拽
6. **快捷键**：j/k 上下切换，e 归档，/ 搜索
7. 暂不做：日历、插件系统、Exchange 专有协议（第二阶段再考虑）

### 待决定的问题
- 形态：Mac 原生应用（Swift）、桌面应用（Tauri/Electron），还是本地网页？
- 你主要用哪些邮箱？（决定先适配哪些登录方式：Gmail 和 Outlook.com 需要 OAuth，QQ/163 用授权码）
