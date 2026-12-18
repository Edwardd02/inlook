"""One scripted SMTP submission over stdin, a local socket supplied by the test."""
import base64
import os
import socket
import ssl
import subprocess
import sys

directory, scenario = sys.argv[1:]
os.chdir(directory)
name = "192.0.2.1" if scenario == "wrongHost" else "127.0.0.1"
subprocess.run([
    "/usr/bin/openssl", "req", "-newkey", "rsa:2048", "-x509", "-nodes",
    "-sha256", "-days", "1", "-subj", "/CN=" + name, "-addext", "subjectAltName=IP:" + name,
    "-keyout", "key.pem", "-out", "cert.pem"
], check=True, stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain("cert.pem", "key.pem")
sock = socket.socket(fileno=0)
sock.settimeout(10)
os.write(1, b"\x01")


def send(line):
    sock.sendall(line + b"\r\n")


def read():
    line = b""
    while not line.endswith(b"\r\n"):
        part = sock.recv(1)
        if not part:
            raise EOFError()
        line += part
    return line[:-2]


def stop():
    try:
        assert read() == b"QUIT"
        send(b"221 Bye")
    except (EOFError, ConnectionError, ssl.SSLError):
        pass
    sys.exit(0)


if scenario in ("password", "noTLS", "verifyStartTLS"):
    send(b"220 test")
    assert read().startswith(b"EHLO ")
    send(b"250-test")
    if scenario == "noTLS":
        send(b"250 AUTH PLAIN")
        stop()
    send(b"250 STARTTLS")
    assert read() == b"STARTTLS"
    send(b"220 ready")
try:
    sock = context.wrap_socket(sock, server_side=True)
except (ssl.SSLError, ConnectionError):
    assert scenario in ("wrongHost", "untrusted")
    sys.exit(0)
if scenario not in ("password", "verifyStartTLS"):
    send(b"220 test")
if scenario in ("wrongHost", "untrusted"):
    stop()
assert read().startswith(b"EHLO ")
if scenario == "noAuth":
    send(b"250 test")
    stop()
send(b"250-test")
send(b"250 AUTH PLAIN XOAUTH2")
auth = read().split()
method = b"XOAUTH2" if scenario == "oauth" else b"PLAIN"
assert auth[:2] == [b"AUTH", method]
if len(auth) == 2:
    send(b"334 ")
    auth.append(read())
decoded = base64.b64decode(auth[2])
if scenario == "oauth":
    assert decoded == b"user=sender@example.org\x01auth=Bearer test-only\x01\x01"
else:
    assert decoded == b"\0sender@example.org\0test-only"
if scenario == "badAuth":
    send(b"535 test-only")
    stop()
send(b"235 OK")
if scenario in ("verify", "verifyStartTLS"):
    assert read() == b"NOOP"
    send(b"250 OK")
    stop()
assert read() == b"MAIL FROM:<sender@example.org>"
send(b"250 OK")
assert read() == b"RCPT TO:<first@example.org>"
send(b"250 OK")
assert read() == b"RCPT TO:<second@example.org>"
if scenario == "badRecipient":
    send(b"550 second@example.org")
    stop()
send(b"250 OK")
assert read() == b"DATA"
if scenario == "beforeBody":
    sys.exit(0)
send(b"354 Go")
if scenario == "midBody":
    assert read() == b"Subject: test"
    sys.exit(0)
assert [read() for _ in range(5)] == [b"Subject: test", b"", b"..", b"..after", b"."]
if scenario != "lostReply":
    send(b"554 test-only" if scenario == "finalReject" else b"250 OK")
    stop()
