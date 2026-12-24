# Quickstart: 第十轮验收

```bash
swift build
swift test
scripts/build-app.sh
```

演示数据（不连接真实邮箱）：

```bash
demo=$(mktemp -d) && MYMAIL_SEED_DIR="$demo" swift test --filter seedDemoData && open -n -F --env "MYMAIL_DATA_DIR=$demo" build/inlook.app
```

1. ⌘N：标签单行、发送禁用并说明；输入收件人后可发送；停止输入后显示已保存。
2. 点写信窗口的丢弃，回主窗口点撤销，重新打开核对内容。
3. “主要/其它”快速来回切换：不出现“没有邮件”闪现。
4. 筛选“只看未读”，点开一封：该封仍在列表；移除标签恢复。
5. 用测试 AI 客户端提交两封：inlook 出现待确认；确认后在 AI 操作中撤销。

仍需真实邮箱验收：发送、附件收发、服务器同步、断网恢复。
