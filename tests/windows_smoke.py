#!/usr/bin/env python3
import os
import shutil
import socket
import subprocess
import tempfile
import time
import unittest
from pathlib import Path
from urllib.parse import urlencode

ROOT = Path(__file__).resolve().parent.parent
CGID = ROOT / "zig-out" / "bin" / ("cgid.exe" if os.name == "nt" else "cgid")


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def request(port, method, target, body=b""):
    head = [f"{method} {target} HTTP/1.1", f"Host: 127.0.0.1:{port}"]
    if body or method == "POST":
        head.append(f"Content-Length: {len(body)}")
    raw = ("\r\n".join(head) + "\r\n\r\n").encode("ascii") + body
    with socket.create_connection(("127.0.0.1", port), timeout=8) as sock:
        sock.sendall(raw)
        response = b""
        while True:
            chunk = sock.recv(65536)
            if not chunk:
                break
            response += chunk
    status, _, response_body = response.partition(b"\r\n\r\n")
    return status.split(b"\r\n", 1)[0], response_body


class WindowsSmoke(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if shutil.which("perl") is None and not Path(r"C:\Strawberry\perl\bin\perl.exe").exists():
            raise unittest.SkipTest("Perl is required for .pl CGI smoke tests")
        cls.temp = tempfile.TemporaryDirectory()
        base = Path(cls.temp.name)
        cls.www = base / "www"
        cls.cgi = base / "cgi"
        shutil.copytree(ROOT / "examples" / "www", cls.www)
        shutil.copytree(ROOT / "examples" / "cgi-bin", cls.cgi)
        shutil.copytree(ROOT / "examples" / "lib", base / "lib")
        shutil.copytree(ROOT / "examples" / "blosxom", base / "blosxom")
        (cls.www / "index.html").write_text("windows static ok", encoding="utf-8")
        (cls.cgi / "smoke_echo.pl").write_text(
            "print \"Content-Type: text/plain\\r\\n\\r\\n\";\n"
            "my $out = ($ENV{REQUEST_METHOD} || '') . '|' . ($ENV{QUERY_STRING} || '') . '|';\n"
            "print $out;\n"
            "while (read(STDIN, my $chunk, 4096)) { print $chunk }\n",
            encoding="utf-8",
        )
        cls.port = free_port()
        cls.proc = subprocess.Popen(
            [
                str(CGID),
                "--host", "127.0.0.1",
                "--root", str(cls.www),
                "--cgi-root", str(cls.cgi),
                "--port", str(cls.port),
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        for _ in range(100):
            try:
                with socket.create_connection(("127.0.0.1", cls.port), timeout=0.1):
                    break
            except OSError:
                if cls.proc.poll() is not None:
                    raise RuntimeError(f"cgid exited with {cls.proc.returncode}")
                time.sleep(0.03)
        else:
            cls.proc.terminate()
            raise RuntimeError("cgid did not start")

    @classmethod
    def tearDownClass(cls):
        cls.proc.terminate()
        try:
            cls.proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            cls.proc.kill()
            cls.proc.wait(timeout=3)
        cls.temp.cleanup()

    def test_static(self):
        status, body = request(self.port, "GET", "/")
        self.assertEqual(status, b"HTTP/1.1 200 OK")
        self.assertEqual(body, b"windows static ok")

    def test_perl_cgi_get(self):
        status, body = request(self.port, "GET", "/cgi-bin/smoke_echo.pl?" + urlencode({"name": "Ada"}))
        self.assertEqual(status, b"HTTP/1.1 200 OK")
        self.assertEqual(body, b"GET|name=Ada|")

    def test_perl_cgi_post(self):
        status, body = request(self.port, "POST", "/cgi-bin/smoke_echo.pl?a=1", b"data")
        self.assertEqual(status, b"HTTP/1.1 200 OK")
        self.assertEqual(body, b"POST|a=1|data")

    def test_example_hello(self):
        status, body = request(self.port, "GET", "/cgi-bin/hello.pl")
        self.assertEqual(status, b"HTTP/1.1 200 OK")
        self.assertIn(b"Hello from Perl!", body)

    def test_example_dynamic(self):
        status, body = request(self.port, "GET", "/cgi-bin/dynamic.pl?" + urlencode({"name": "Ada"}))
        self.assertEqual(status, b"HTTP/1.1 200 OK")
        self.assertIn(b"Ada", body)

    def test_traversal_rejected(self):
        status, _ = request(self.port, "GET", "/%2e%2e/windows/system32/drivers/etc/hosts")
        self.assertNotEqual(status, b"HTTP/1.1 200 OK")


if __name__ == "__main__":
    unittest.main()
