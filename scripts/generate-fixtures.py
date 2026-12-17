#!/usr/bin/env python3
"""生成 Tests/MyMailCoreTests/Fixtures/eml/ 下的样本邮件（T012）。

每封邮件按某个真实客户端的典型格式逐字节构造，同时写出 manifest.json 记录期望的解码结果。
样本内容全部为虚构，不含任何真实用户的邮件。
"""
import base64, json, os, quopri

OUT = os.path.join(os.path.dirname(__file__), "..", "Tests", "MyMailCoreTests", "Fixtures", "eml")
CRLF = b"\r\n"

def b64w(s: str, enc: str) -> str:
    return f"=?{enc}?B?{base64.b64encode(s.encode(enc)).decode()}?="

def qword(data: bytes, enc: str) -> str:
    out = ""
    for b in data:
        c = chr(b)
        if c == " ":
            out += "_"
        elif 33 <= b <= 126 and c not in "=?_":
            out += c
        else:
            out += "=%02X" % b
    return f"=?{enc}?Q?{out}?="

def b64body(data: bytes) -> bytes:
    s = base64.b64encode(data)
    return CRLF.join(s[i:i + 76] for i in range(0, len(s), 76))

def qpbody(data: bytes) -> bytes:
    return quopri.encodestring(data.replace(b"\r\n", b"\n")).replace(b"\n", b"\r\n")

def msg(headers, body: bytes) -> bytes:
    lines = []
    for h in headers:
        lines.append(h if isinstance(h, bytes) else h.encode("ascii"))
    return CRLF.join(lines) + CRLF + CRLF + body

fixtures = {}

def add(name, raw, **expect):
    with open(os.path.join(OUT, name), "wb") as f:
        f.write(raw)
    expect.setdefault("attachments", [])
    expect.setdefault("inline", 0)
    fixtures[name] = expect

# 1. Gmail：UTF-8，multipart/alternative，纯文本 QP + HTML base64
text = "本周完成了报销系统的上线。\r\n详见 https://example.com/report?id=1&x=2\r\n".encode()
html = "<div dir=\"ltr\"><p>本周完成了<b>报销系统</b>的上线。</p></div>".encode()
body = b"\r\n".join([
    b"--000000000000a1b2c3",
    b"Content-Type: text/plain; charset=\"UTF-8\"",
    b"Content-Transfer-Encoding: quoted-printable", b"", qpbody(text),
    b"--000000000000a1b2c3",
    b"Content-Type: text/html; charset=\"UTF-8\"",
    b"Content-Transfer-Encoding: base64", b"", b64body(html),
    b"--000000000000a1b2c3--", b""])
add("gmail_utf8_alternative.eml", msg([
    "Delivered-To: me@gmail.com",
    "Date: Tue, 15 Dec 2026 09:30:00 +0800",
    f"From: {b64w('王小明', 'UTF-8')} <xiaoming@gmail.com>",
    "To: me@gmail.com",
    f"Subject: {b64w('项目周报：本周进展', 'UTF-8')}",
    "Message-ID: <abc123@mail.gmail.com>",
    "MIME-Version: 1.0",
    "Content-Type: multipart/alternative; boundary=\"000000000000a1b2c3\""], body),
    subject="项目周报：本周进展", fromName="王小明", fromAddress="xiaoming@gmail.com",
    text="报销系统", html="报销系统")

# 2. QQ/Foxmail：GBK，base64 编码头，附件名为引号内的 RFC 2047
t = "发票已经开具，请查收附件。".encode("gbk")
h = "<html><body>发票已经开具，请查收附件。</body></html>".encode("gbk")
pdf = b"%PDF-1.4 fake pdf content"
body = b"\r\n".join([
    b"This is a multi-part message in MIME format.", b"",
    b"------=_NextPart_6575A1B2_0A1B2C3D_4E5F6071",
    b"Content-Type: multipart/alternative;", b"\tboundary=\"----=_NextPart_6575A1B2_0A1B2C3D_ALT\"", b"",
    b"------=_NextPart_6575A1B2_0A1B2C3D_ALT",
    b"Content-Type: text/plain;", b"\tcharset=\"gbk\"",
    b"Content-Transfer-Encoding: base64", b"", b64body(t),
    b"------=_NextPart_6575A1B2_0A1B2C3D_ALT",
    b"Content-Type: text/html;", b"\tcharset=\"gbk\"",
    b"Content-Transfer-Encoding: base64", b"", b64body(h),
    b"------=_NextPart_6575A1B2_0A1B2C3D_ALT--", b"",
    b"------=_NextPart_6575A1B2_0A1B2C3D_4E5F6071",
    ("Content-Type: application/pdf;\r\n\tname=\"%s\"" % b64w("发票.pdf", "gbk")).encode(),
    ("Content-Disposition: attachment; filename=\"%s\"" % b64w("发票.pdf", "gbk")).encode(),
    b"Content-Transfer-Encoding: base64", b"", b64body(pdf),
    b"------=_NextPart_6575A1B2_0A1B2C3D_4E5F6071--", b""])
add("qq_gbk_mixed.eml", msg([
    f"From: \"{b64w('李雷', 'gbk')}\" <lilei@qq.com>",
    "To: \"me\" <me@example.com>",
    f"Subject: {b64w('发票已开具，请查收', 'gbk')}",
    "Date: Mon, 14 Dec 2026 16:05:12 +0800",
    "X-Mailer: QQMail 2.x",
    "Mime-Version: 1.0",
    "Content-Type: multipart/mixed;", "\tboundary=\"----=_NextPart_6575A1B2_0A1B2C3D_4E5F6071\""], body),
    subject="发票已开具，请查收", fromName="李雷", fromAddress="lilei@qq.com",
    text="请查收附件", html="请查收附件", attachments=["发票.pdf"])

# 3. 网易 163：GB2312，Q 编码标题被拆成两个编码词（拆在汉字中间），HTML 正文 QP
subj = "会议纪要（第三次）".encode("gb2312")
cut = 5  # 第 3 个字节处拆开，正好拆在一个汉字的两个字节之间
h = "<html><body><p>会议纪要：下周一前提交预算。</p></body></html>".encode("gb2312")
add("netease163_gb2312_qp.eml", msg([
    f"From: \"{b64w('张伟', 'GB2312')}\" <zhangwei@163.com>",
    "To: me@example.com",
    f"Subject: {qword(subj[:cut], 'GB2312')}", f" {qword(subj[cut:], 'GB2312')}",
    "Date: Sun, 13 Dec 2026 10:00:00 +0800 (CST)",
    "Content-Type: text/html; charset=GB2312",
    "Content-Transfer-Encoding: quoted-printable",
    "X-Mailer: Coremail Webmail Server"], qpbody(h)),
    subject="会议纪要（第三次）", fromName="张伟", fromAddress="zhangwei@163.com",
    html="下周一前提交预算", text="下周一前提交预算")

# 4. Outlook：related 内嵌图片 + RFC 2231 附件名
png = bytes.fromhex("89504e470d0a1a0a0000000d49484452")
t = "请见年度总结。".encode("gb2312")
h = "<html><body><p>请见年度总结。</p><img src=\"cid:image001.png@01DB4F3A.12345670\"></body></html>".encode("gb2312")
body = b"\r\n".join([
    b"--_004_mixed_", b"Content-Type: multipart/related;", b"\tboundary=\"_003_related_\";", b"\ttype=\"multipart/alternative\"", b"",
    b"--_003_related_", b"Content-Type: multipart/alternative;", b"\tboundary=\"_000_alt_\"", b"",
    b"--_000_alt_", b"Content-Type: text/plain; charset=\"gb2312\"", b"Content-Transfer-Encoding: base64", b"", b64body(t),
    b"--_000_alt_", b"Content-Type: text/html; charset=\"gb2312\"", b"Content-Transfer-Encoding: base64", b"", b64body(h),
    b"--_000_alt_--", b"",
    b"--_003_related_", b"Content-Type: image/png; name=\"image001.png\"",
    b"Content-Description: image001.png", b"Content-Disposition: inline; filename=\"image001.png\"; size=16",
    b"Content-ID: <image001.png@01DB4F3A.12345670>", b"Content-Transfer-Encoding: base64", b"", b64body(png),
    b"--_003_related_--", b"",
    b"--_004_mixed_",
    b"Content-Type: application/vnd.openxmlformats-officedocument.spreadsheetml.sheet;",
    b"\tname*=utf-8''%E5%B9%B4%E5%BA%A6%E6%8A%A5%E5%91%8A.xlsx",
    b"Content-Disposition: attachment;",
    b"\tfilename*=utf-8''%E5%B9%B4%E5%BA%A6%E6%8A%A5%E5%91%8A.xlsx",
    b"Content-Transfer-Encoding: base64", b"", b64body(b"PK fake xlsx"),
    b"--_004_mixed_--", b""])
add("outlook_related_inline.eml", msg([
    f"From: {b64w('刘洋', 'gb2312')} <liuyang@contoso.com>",
    "To: me@example.com",
    f"Subject: {b64w('年度总结', 'gb2312')}",
    "Date: Fri, 11 Dec 2026 18:22:01 +0000",
    "Message-ID: <SG2PR01MB1234@outlook.com>",
    "Content-Type: multipart/mixed;", "\tboundary=\"_004_mixed_\"",
    "MIME-Version: 1.0"], body),
    subject="年度总结", fromName="刘洋", fromAddress="liuyang@contoso.com",
    text="请见年度总结", html="data:image/png;base64", attachments=["年度报告.xlsx"], inline=1)

# 5. Apple Mail：RFC 2231 分段续行的长文件名
t = "附件是超长文件名的文本。".encode()
body = b"\r\n".join([
    b"--Apple-Mail=_1", b"Content-Transfer-Encoding: quoted-printable", b"Content-Type: text/plain;", b"\tcharset=utf-8", b"", qpbody(t),
    b"--Apple-Mail=_1", b"Content-Disposition: attachment;",
    b"\tfilename*0*=utf-8''%E8%B6%85%E9%95%BF%E7%9A%84;",
    b"\tfilename*1*=%E6%96%87%E4%BB%B6%E5%90%8D.txt",
    b"Content-Type: text/plain;", b"\tx-unix-mode=0644;", b"\tname*=utf-8''%E8%B6%85%E9%95%BF%E7%9A%84%E6%96%87%E4%BB%B6%E5%90%8D.txt",
    b"Content-Transfer-Encoding: base64", b"", b64body("文件内容".encode()),
    b"--Apple-Mail=_1--", b""])
add("applemail_rfc2231.eml", msg([
    "From: Han Meimei <meimei@icloud.com>",
    "Content-Type: multipart/mixed;", "\tboundary=\"Apple-Mail=_1\"",
    "Mime-Version: 1.0 (Mac OS X Mail 16.0)",
    f"Subject: {b64w('长文件名测试', 'utf-8')}",
    "Date: Thu, 10 Dec 2026 08:00:00 +0800",
    "To: me@example.com"], body),
    subject="长文件名测试", fromName="Han Meimei", fromAddress="meimei@icloud.com",
    text="超长文件名", attachments=["超长的文件名.txt"])

# 6. Big5：繁体中文，8bit 正文
add("big5_plain.eml", msg([
    f"From: {b64w('陳大文', 'big5')} <chan@example.com.tw>",
    "To: me@example.com",
    f"Subject: {b64w('會議通知', 'big5')}",
    "Date: Wed, 9 Dec 2026 14:00:00 +0800",
    "Content-Type: text/plain; charset=big5",
    "Content-Transfer-Encoding: 8bit"], "明天下午三點開會。\r\n".encode("big5")),
    subject="會議通知", fromName="陳大文", fromAddress="chan@example.com.tw", text="三點開會")

# 7. 不规范：未编码的 8 位 GBK 邮件头
add("raw8bit_gbk_header.eml", msg([
    b"From: " + "赵六".encode("gbk") + b" <zhao@example.cn>",
    b"To: me@example.com",
    b"Subject: " + "周末聚会".encode("gbk"),
    b"Date: Tue, 8 Dec 2026 20:00:00 +0800",
    b"Content-Type: text/plain; charset=gbk",
    b"Content-Transfer-Encoding: 8bit"], "周六晚上七点见。\r\n".encode("gbk")),
    subject="周末聚会", fromName="赵六", fromAddress="zhao@example.cn", text="七点见")

# 8. ISO-8859-1 + QP
add("latin1_qp.eml", msg([
    "From: =?iso-8859-1?Q?Ren=E9?= <rene@example.fr>",
    "To: me@example.com",
    "Subject: =?iso-8859-1?Q?Caf=E9_ouvert?=",
    "Date: Mon, 7 Dec 2026 07:00:00 +0100",
    "Content-Type: text/plain; charset=iso-8859-1",
    "Content-Transfer-Encoding: quoted-printable"], b"Le caf=E9 est ouvert.\r\n"),
    subject="Café ouvert", fromName="René", fromAddress="rene@example.fr", text="Le café est ouvert.")

# 9. alternative 内嵌 related：无 Content-Disposition、只有 Content-ID 的内嵌图片
gif = b"GIF89a\x01\x00\x01\x00"
h = "<p>销售图表</p><img src=\"cid:chart@local\">".encode()
body = b"\r\n".join([
    b"--alt", b"Content-Type: text/plain; charset=utf-8", b"Content-Transfer-Encoding: base64", b"", b64body("销售图表".encode()),
    b"--alt", b"Content-Type: multipart/related; boundary=rel", b"",
    b"--rel", b"Content-Type: text/html; charset=utf-8", b"Content-Transfer-Encoding: base64", b"", b64body(h),
    b"--rel", b"Content-Type: image/gif", b"Content-ID: <chart@local>", b"Content-Transfer-Encoding: base64", b"", b64body(gif),
    b"--rel--", b"", b"--alt--", b""])
add("nested_alternative_related.eml", msg([
    "From: reports@example.com", "To: me@example.com",
    f"Subject: {b64w('销售日报', 'utf-8')}",
    "Date: Sun, 6 Dec 2026 06:00:00 +0000",
    "Content-Type: multipart/alternative; boundary=alt"], body),
    subject="销售日报", fromName="", fromAddress="reports@example.com",
    text="销售图表", html="data:image/gif;base64", inline=1)

# 10. 无主题、无发件人名字
add("no_subject.eml", msg([
    "From: bare@example.com", "To: me@example.com",
    "Date: Sat, 5 Dec 2026 05:00:00 +0000",
    "Content-Type: text/plain; charset=us-ascii"], b"hello\r\n"),
    subject="", fromName="", fromAddress="bare@example.com", text="hello")

# 11. 格式损坏：base64 夹杂非法字符、缺少结束边界、正文被截断
add("malformed.eml", msg([
    "From: broken@example.com", "Subject: broken",
    "Content-Type: multipart/mixed; boundary=zzz"],
    b"--zzz\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n5Lit5paH!!@@\r\n"
    b"--zzz\r\nContent-Type: application/octet-stream; name=cut.bin\r\nContent-Transfer-Encoding: base64\r\n\r\nAAAA"),
    subject="broken", fromName="", fromAddress="broken@example.com", text="中文", attachments=["cut.bin"])

# 12. 转发：message/rfc822 附件
inner = msg(["From: inner@example.com", "Subject: Inner", "Content-Type: text/plain"], b"inner body\r\n")
body = b"\r\n".join([
    b"--fwd", b"Content-Type: text/plain; charset=utf-8", b"Content-Transfer-Encoding: base64", b"", b64body("见附件转发".encode()),
    b"--fwd", b"Content-Type: message/rfc822", b"Content-Disposition: attachment", b"", inner,
    b"--fwd--", b""])
add("forwarded_rfc822.eml", msg([
    "From: fwd@example.com", f"Subject: {b64w('转发：旧邮件', 'utf-8')}",
    "Content-Type: multipart/mixed; boundary=fwd"], body),
    subject="转发：旧邮件", fromName="", fromAddress="fwd@example.com", text="见附件转发", attachments=["邮件.eml"])

# 13. 只用 LF 换行
raw = msg([
    "From: =?utf-8?B?5byg5LiJ?= <zs@example.com>", f"Subject: {b64w('换行测试', 'utf-8')}",
    "Content-Type: multipart/alternative; boundary=lf"],
    b"--lf\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n" + b64body("只有换行符".encode())
    + b"\r\n--lf--\r\n").replace(b"\r\n", b"\n")
add("lf_only.eml", raw, subject="换行测试", fromName="张三", fromAddress="zs@example.com", text="只有换行符")

# 14. UTF-8 8bit：标题和正文都是未编码的原始 UTF-8
add("utf8_8bit.eml", msg([
    b"From: =?UTF-8?Q?=E5=8E=9F=E5=A7=8B?= <raw@example.com>",
    b"Subject: " + "原始UTF8标题".encode(),
    b"Content-Type: text/plain; charset=utf-8",
    b"Content-Transfer-Encoding: 8bit"], "直接发送的中文正文。\r\n".encode()),
    subject="原始UTF8标题", fromName="原始", fromAddress="raw@example.com", text="直接发送的中文正文")

with open(os.path.join(OUT, "manifest.json"), "w", encoding="utf-8") as f:
    json.dump(fixtures, f, ensure_ascii=False, indent=2, sort_keys=True)
print(f"wrote {len(fixtures)} fixtures to {os.path.normpath(OUT)}")
