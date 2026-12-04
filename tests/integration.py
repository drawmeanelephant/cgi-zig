#!/usr/bin/env python3
import os, shutil, socket, subprocess, tempfile, threading, time, unittest
from pathlib import Path
from urllib.parse import urlencode

ROOT = Path(__file__).resolve().parent.parent


def free_port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


def start_server(www_dir, cgi_dir):
    port = free_port()
    proc = subprocess.Popen(
        [
            str(ROOT / 'zig-out/bin/cgid'),
            '--root', str(www_dir),
            '--cgi-root', str(cgi_dir),
            '--port', str(port),
        ],
        stderr=subprocess.DEVNULL,
    )
    for _ in range(100):
        try:
            with socket.create_connection(('127.0.0.1', port), timeout=0.1):
                return proc, port
        except OSError:
            time.sleep(0.02)
    proc.terminate()
    raise RuntimeError('server did not start')


def raw_request(port, payload):
    with socket.create_connection(('127.0.0.1', port), timeout=8) as s:
        s.sendall(payload)
        data = b''
        while True:
            chunk = s.recv(65536)
            if not chunk:
                return data
            data += chunk


def http_request(port, method, target, headers=None, body=b''):
    hdrs = {'Host': f'127.0.0.1:{port}'}
    if headers:
        hdrs.update(headers)
    if body or method == 'POST':
        hdrs.setdefault('Content-Length', str(len(body)))
    head_lines = [f'{method} {target} HTTP/1.1']
    for k, v in hdrs.items():
        head_lines.append(f'{k}: {v}')
    raw = ('\r\n'.join(head_lines) + '\r\n\r\n').encode('ascii') + body
    resp = raw_request(port, raw)
    head_bytes, sep, resp_body = resp.partition(b'\r\n\r\n')
    if not sep:
        raise AssertionError(f'malformed HTTP response: {resp!r}')
    lines = head_bytes.decode('latin-1').split('\r\n')
    status_line = lines[0]
    resp_headers = {}
    for line in lines[1:]:
        k, _, v = line.partition(':')
        resp_headers[k.strip().lower()] = v.strip()
    return status_line, resp_headers, resp_body


class Server(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.root = Path(cls.temp.name)
        (cls.root / 'www').mkdir()
        (cls.root / 'cgi').mkdir()
        (cls.root / 'www' / 'index.html').write_text('static ok')
        (cls.root / 'www' / 'style.css').write_text('body { color: black; }')
        (cls.root / 'www' / 'icon.svg').write_text('<svg></svg>')
        scripts = {
            'echo': '#!/bin/sh\nprintf "Content-Type: text/plain\\r\\n\\r\\n"\nprintf "%s|%s|" "$REQUEST_METHOD" "$QUERY_STRING"\ncat\n',
            'bad': '#!/bin/sh\nprintf "no headers"\n',
            'timeout': '#!/bin/sh\nsleep 10\n',
            'closed': '#!/bin/sh\nexec 1>&- 2>&-\nsleep 10\n',
            'envdump': '#!/bin/sh\nprintf "Content-Type: text/plain\\r\\nCache-Control: no-store\\r\\n\\r\\n"\nenv | sort\n',
            'redir': '#!/bin/sh\nprintf "Location: /target\\r\\n\\r\\n"\n',
            'redir303': '#!/bin/sh\nprintf "Status: 303 See Other\\r\\nLocation: /done\\r\\nCache-Control: no-store\\r\\nContent-Type: text/plain\\r\\n\\r\\nsee /done"\n',
            'headers': '#!/bin/sh\nprintf "Content-Type: text/plain\\r\\nX-Cgi-Test: yes\\r\\nSet-Cookie: demo=1; Path=/\\r\\nContent-Length: 999\\r\\n\\r\\nextra"',
            'lf': '#!/bin/sh\nprintf "Content-Type: text/plain\\nX-Line-Ending: lf\\n\\nlf body"',
            'slow': '#!/bin/sh\nsleep 1\nprintf "Content-Type: text/plain\\r\\n\\r\\nslow"',
        }
        for name, content in scripts.items():
            p = cls.root / 'cgi' / name
            p.write_text(content)
            p.chmod(0o755)
        noexec = cls.root / 'cgi' / 'noexec'
        noexec.write_text('#!/bin/sh\n')
        noexec.chmod(0o644)
        nested = cls.root / 'cgi' / 'nested'
        nested.mkdir()
        deep = nested / 'deep'
        deep.write_text('#!/bin/sh\nprintf "Content-Type: text/plain\\r\\n\\r\\n"\nprintf "%s|%s|%s" "$SCRIPT_NAME" "$PATH_INFO" "$PATH_TRANSLATED"\n')
        deep.chmod(0o755)
        (cls.root / 'www' / 'link').symlink_to('/etc/passwd')
        cls.proc, cls.port = start_server(cls.root / 'www', cls.root / 'cgi')

    @classmethod
    def tearDownClass(cls):
        cls.proc.terminate()
        cls.proc.wait(timeout=3)
        cls.temp.cleanup()

    def request(self, request):
        return raw_request(self.port, request)

    def test_static_and_head(self):
        self.assertTrue(self.request(b'GET / HTTP/1.1\r\nHost: localhost\r\n\r\n').endswith(b'static ok'))
        self.assertTrue(self.request(b'HEAD / HTTP/1.1\r\nHost: localhost\r\n\r\n').endswith(b'\r\n\r\n'))
        status, headers, body = http_request(self.port, 'GET', '/style.css')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['content-type'], 'text/css; charset=utf-8')
        self.assertEqual(body, b'body { color: black; }')
        status, headers, _ = http_request(self.port, 'GET', '/icon.svg')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['content-type'], 'image/svg+xml')

    def test_cgi_post(self):
        response = self.request(b'POST /cgi-bin/echo?a=1 HTTP/1.1\r\nHost: localhost\r\nContent-Length: 4\r\n\r\ndata')
        self.assertIn(b'200 OK', response)
        self.assertTrue(response.endswith(b'POST|a=1|data'), response)

    def test_http_headers_and_redirects(self):
        status, headers, body = http_request(
            self.port,
            'GET',
            '/cgi-bin/envdump',
            headers={
                'User-Agent': 'cgi-zig-test/1.0',
                'X-Custom-Note': 'visible-in-env',
                'Authorization': 'Bearer must-strip',
                'Proxy-Authorization': 'Basic must-strip',
                'Proxy': 'http://httpoxy.invalid',
            },
        )
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['cache-control'], 'no-store')
        text = body.decode('utf-8')
        self.assertIn('HTTP_USER_AGENT=cgi-zig-test/1.0', text)
        self.assertIn('HTTP_X_CUSTOM_NOTE=visible-in-env', text)
        self.assertNotIn('HTTP_AUTHORIZATION', text)
        self.assertNotIn('HTTP_PROXY_AUTHORIZATION', text)
        self.assertNotIn('HTTP_PROXY', text)
        self.assertNotIn('must-strip', text)

        status, headers, body = http_request(self.port, 'GET', '/cgi-bin/redir')
        self.assertEqual(status, 'HTTP/1.1 302 Found')
        self.assertEqual(headers['location'], '/target')
        self.assertEqual(body, b'')

        status, headers, body = http_request(self.port, 'GET', '/cgi-bin/redir303')
        self.assertEqual(status, 'HTTP/1.1 303 See Other')
        self.assertEqual(headers['location'], '/done')
        self.assertEqual(headers['cache-control'], 'no-store')
        self.assertEqual(body, b'see /done')

    def test_malformed_and_symlink(self):
        for path in (b'/%2e%2e/etc/passwd', b'/link'):
            self.assertNotIn(b'200 OK', self.request(b'GET ' + path + b' HTTP/1.1\r\nHost: localhost\r\n\r\n'))
        self.assertIn(b'400 Bad Request', self.request(b'POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\nContent-Length: 0\r\n\r\n'))
        self.assertIn(b'502 Bad Gateway', self.request(b'GET /cgi-bin/bad HTTP/1.1\r\nHost: x\r\n\r\n'))
        self.assertIn(b'403 Forbidden', self.request(b'GET /cgi-bin/noexec HTTP/1.1\r\nHost: x\r\n\r\n'))
        self.assertIn(b'404 Not Found', self.request(b'GET /cgi-bin/sub/echo HTTP/1.1\r\nHost: x\r\n\r\n'))


    def test_nested_cgi_path_info_and_response_headers(self):
        status, _, body = http_request(self.port, 'GET', '/cgi-bin/nested/deep')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(body.decode('utf-8'), f'/cgi-bin/nested/deep||')

        status, _, body = http_request(self.port, 'GET', '/cgi-bin/nested/deep/extra/more')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(body.decode('utf-8'), f'/cgi-bin/nested/deep|/extra/more|{self.root / "www"}/extra/more')

        status, headers, body = http_request(self.port, 'GET', '/cgi-bin/headers')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['x-cgi-test'], 'yes')
        self.assertEqual(headers['set-cookie'], 'demo=1; Path=/')
        self.assertEqual(headers['content-length'], str(len(b'extra')))
        self.assertEqual(body, b'extra')

        status, headers, body = http_request(self.port, 'GET', '/cgi-bin/lf')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['x-line-ending'], 'lf')
        self.assertEqual(body, b'lf body')

    def test_concurrent_connections(self):
        started = time.monotonic()
        results = []
        errors = []

        def fetch():
            try:
                results.append(http_request(self.port, 'GET', '/cgi-bin/slow'))
            except Exception as exc:
                errors.append(exc)

        threads = [threading.Thread(target=fetch) for _ in range(2)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join(timeout=4)
        elapsed = time.monotonic() - started
        self.assertFalse(errors)
        self.assertTrue(all(not thread.is_alive() for thread in threads))
        self.assertEqual([result[2] for result in results], [b'slow', b'slow'])
        self.assertLess(elapsed, 1.8)

    def test_config_file_and_cli_override(self):
        configured_port = free_port()
        override_port = free_port()
        config = self.root / 'server.conf'
        config.write_text(
            'host = 127.0.0.1\n'
            f'port = {configured_port}\n'
            f'root = "{self.root / "www"}"\n'
            f'cgi_root = "{self.root / "cgi"}"\n'
        )
        proc = subprocess.Popen(
            [str(ROOT / 'zig-out/bin/cgid'), '--config', str(config), '--port', str(override_port)],
            stderr=subprocess.DEVNULL,
        )
        try:
            for _ in range(100):
                try:
                    with socket.create_connection(('127.0.0.1', override_port), timeout=0.1):
                        break
                except OSError:
                    time.sleep(0.02)
            else:
                raise AssertionError('configured server did not start')
            status, _, body = http_request(override_port, 'GET', '/')
            self.assertEqual(status, 'HTTP/1.1 200 OK')
            self.assertEqual(body, b'static ok')
        finally:
            proc.terminate()
            proc.wait(timeout=3)

    def test_timeout(self):
        for script in (b'timeout', b'closed'):
            self.assertIn(b'502 Bad Gateway', self.request(b'GET /cgi-bin/' + script + b' HTTP/1.1\r\nHost: x\r\n\r\n'))


class ExampleSite(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.base = Path(cls.temp.name)
        shutil.copytree(ROOT / 'examples' / 'www', cls.base / 'www')
        shutil.copytree(ROOT / 'examples' / 'cgi-bin', cls.base / 'cgi-bin')
        shutil.copytree(ROOT / 'examples' / 'lib', cls.base / 'lib')
        shutil.copytree(ROOT / 'examples' / 'blosxom', cls.base / 'blosxom')
        cls.proc, cls.port = start_server(cls.base / 'www', cls.base / 'cgi-bin')

    @classmethod
    def tearDownClass(cls):
        cls.proc.terminate()
        cls.proc.wait(timeout=3)
        cls.temp.cleanup()

    def test_static_site_assets(self):
        status, headers, body = http_request(self.port, 'GET', '/')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['content-type'], 'text/html; charset=utf-8')
        self.assertEqual(headers['x-content-type-options'], 'nosniff')
        html = body.decode('utf-8')
        for endpoint in (
            '/cgi-bin/hello.pl',
            '/cgi-bin/dynamic.pl',
            '/cgi-bin/echo.pl',
            '/cgi-bin/form.pl',
            '/cgi-bin/env.pl',
            '/cgi-bin/counter.pl',
            '/cgi-bin/guestbook.pl',
            '/cgi-bin/blosxom.pl',
        ):
            self.assertIn(endpoint, html)

        status, headers, body = http_request(self.port, 'GET', '/style.css')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['content-type'], 'text/css; charset=utf-8')
        self.assertIn(b'.odometer', body)

        status, headers, body = http_request(self.port, 'GET', '/favicon.svg')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['content-type'], 'image/svg+xml')
        self.assertIn(b'<svg', body)

    def test_hello_pl(self):
        status, headers, body = http_request(self.port, 'GET', '/cgi-bin/hello.pl')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['content-type'], 'text/plain; charset=utf-8')
        self.assertEqual(body, b'Hello from Perl!\n')

    def test_dynamic_pl(self):
        status, headers, body = http_request(
            self.port,
            'GET',
            '/cgi-bin/dynamic.pl?name=Ada+%26+%3Cb%3EZig%3C%2Fb%3E&rows=99&theme=emerald',
        )
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['cache-control'], 'no-store')
        html = body.decode('utf-8')
        self.assertIn('Hello, Ada &amp; &lt;b&gt;Zig&lt;/b&gt;.', html)
        self.assertNotIn('<b>Zig</b>', html)
        self.assertIn('accent-emerald', html)
        self.assertIn('Server-Generated Table (12 rows)', html)
        self.assertIn('<code>0x0C</code>', html)

    def test_echo_pl_decoding_and_xss_escaping(self):
        status, headers, body = http_request(
            self.port,
            'GET',
            '/cgi-bin/echo.pl?name=Ada+Lovelace&tag=zig&tag=perl&city=Z%C3%BCrich&xss=%3Cscript%3Ealert(%27x%27)%3C%2Fscript%3E',
        )
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['cache-control'], 'no-store')
        html = body.decode('utf-8')
        self.assertIn('<code>Ada Lovelace</code>', html)
        self.assertIn('<code>Zürich</code>', html)
        self.assertIn('Repeated Keys', html)
        self.assertIn('&lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt;', html)
        self.assertNotIn('<script>alert', html)

    def test_form_pl_get_post_and_validation(self):
        status, _, body = http_request(self.port, 'GET', '/cgi-bin/form.pl')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertIn(b'<form method="post" action="/cgi-bin/form.pl"', body)

        # Wrong Content-Type -> 415
        status, _, _ = http_request(
            self.port,
            'POST',
            '/cgi-bin/form.pl',
            headers={'Content-Type': 'text/plain'},
            body=b'name=Alice&notes=hi',
        )
        self.assertEqual(status, 'HTTP/1.1 415 Unsupported Media Type')

        # Missing required notes + bad role -> 400 with escaped preserved name
        bad_payload = urlencode([
            ('name', '<b>Grace</b>'),
            ('role', 'bogus'),
            ('priority', 'normal'),
            ('notes', '   '),
        ]).encode('utf-8')
        status, _, body = http_request(
            self.port,
            'POST',
            '/cgi-bin/form.pl',
            headers={'Content-Type': 'application/x-www-form-urlencoded'},
            body=bad_payload,
        )
        self.assertEqual(status, 'HTTP/1.1 400 Bad Request')
        html = body.decode('utf-8')
        self.assertIn('Notes are required.', html)
        self.assertIn('&lt;b&gt;Grace&lt;/b&gt;', html)
        self.assertNotIn('<b>Grace</b>', html)

        # Valid POST with multi-value checkboxes and HTML payload -> 200
        good_payload = urlencode([
            ('name', 'Grace Hopper'),
            ('email', 'grace@example.test'),
            ('role', 'zig-server'),
            ('topic', 'http'),
            ('topic', 'security'),
            ('priority', 'high'),
            ('notes', 'Line 1\n<script>boom()</script>'),
        ]).encode('utf-8')
        status, headers, body = http_request(
            self.port,
            'POST',
            '/cgi-bin/form.pl',
            headers={'Content-Type': 'application/x-www-form-urlencoded; charset=utf-8'},
            body=good_payload,
        )
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['cache-control'], 'no-store')
        html = body.decode('utf-8')
        self.assertIn('Submission accepted.', html)
        self.assertIn('Grace Hopper', html)
        self.assertIn('HTTP/1.1 Parsing', html)
        self.assertIn('Path &amp; Header Hardening', html)
        self.assertIn('Line 1<br>&lt;script&gt;boom()&lt;/script&gt;', html)
        self.assertNotIn('<script>boom()', html)

    def test_env_pl_filtered_inspection(self):
        status, headers, body = http_request(
            self.port,
            'GET',
            '/cgi-bin/env.pl',
            headers={
                'User-Agent': 'cgi-zig-env-check/2.0',
                'Accept-Language': 'en-US,en;q=0.9',
                'Authorization': 'Bearer super-secret-auth-token',
                'Proxy': 'http://evil-proxy.local',
                'Cookie': 'session=super-secret-cookie-value',
                'X-Api-Key': 'super-secret-api-key',
            },
        )
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['cache-control'], 'no-store')
        html = body.decode('utf-8')
        self.assertIn('<code>GATEWAY_INTERFACE</code>', html)
        self.assertIn('<code>CGI/1.1</code>', html)
        self.assertIn('<code>cgi-zig-env-check/2.0</code>', html)
        self.assertIn('<code>en-US,en;q=0.9</code>', html)
        self.assertIn('<code>HTTP_COOKIE</code>', html)
        self.assertIn('[redacted]', html)
        for secret in (
            'super-secret-auth-token',
            'evil-proxy.local',
            'super-secret-cookie-value',
            'super-secret-api-key',
            '/usr/bin:/bin',
        ):
            self.assertNotIn(secret, html)

    def test_counter_pl_persistence_peek_and_reset(self):
        status, headers, body = http_request(self.port, 'GET', '/cgi-bin/counter.pl')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['cache-control'], 'no-store')
        self.assertIn(b'aria-label="Visitor count 1"', body)

        status, _, body = http_request(self.port, 'GET', '/cgi-bin/counter.pl')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertIn(b'aria-label="Visitor count 2"', body)

        # HEAD must not increment
        status, _, body = http_request(self.port, 'HEAD', '/cgi-bin/counter.pl')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(body, b'')

        # Peek must not increment
        status, _, body = http_request(self.port, 'GET', '/cgi-bin/counter.pl?mode=peek')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertIn(b'aria-label="Visitor count 2"', body)

        # POST reset -> 303 See Other
        status, headers, _ = http_request(
            self.port,
            'POST',
            '/cgi-bin/counter.pl',
            headers={'Content-Type': 'application/x-www-form-urlencoded'},
            body=b'action=reset',
        )
        self.assertEqual(status, 'HTTP/1.1 303 See Other')
        self.assertEqual(headers['location'], '/cgi-bin/counter.pl?mode=peek&reset=1')

        status, _, body = http_request(self.port, 'GET', headers['location'])
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertIn(b'aria-label="Visitor count 0"', body)

        # State file stored outside www and cgi-bin
        self.assertTrue((self.base / 'data' / 'counter.dat').is_file())
        status, _, _ = http_request(self.port, 'GET', '/counter.dat')
        self.assertEqual(status, 'HTTP/1.1 404 Not Found')

    def test_guestbook_pl_validation_prg_and_persistence(self):
        status, _, body = http_request(self.port, 'GET', '/cgi-bin/guestbook.pl')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertIn(b'No entries yet.', body)

        # Invalid POST -> 400 and does not save
        bad = urlencode({'name': 'Alice', 'tag': 'perl', 'message': '   '}).encode('utf-8')
        status, _, body = http_request(
            self.port,
            'POST',
            '/cgi-bin/guestbook.pl',
            headers={'Content-Type': 'application/x-www-form-urlencoded'},
            body=bad,
        )
        self.assertEqual(status, 'HTTP/1.1 400 Bad Request')
        self.assertIn(b'Message is required.', body)

        # First valid POST with XSS & tab/newline -> 303 PRG
        first_post = urlencode({
            'name': '<b>Alice</b>',
            'tag': 'perl',
            'message': 'Hello\tWorld\n<script>alert(1)</script>',
        }).encode('utf-8')
        status, headers, _ = http_request(
            self.port,
            'POST',
            '/cgi-bin/guestbook.pl',
            headers={'Content-Type': 'application/x-www-form-urlencoded'},
            body=first_post,
        )
        self.assertEqual(status, 'HTTP/1.1 303 See Other')
        self.assertEqual(headers['location'], '/cgi-bin/guestbook.pl?posted=1')

        status, headers, body = http_request(self.port, 'GET', headers['location'])
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['cache-control'], 'no-store')
        html = body.decode('utf-8')
        self.assertIn('Signed!', html)
        self.assertIn('&lt;b&gt;Alice&lt;/b&gt;', html)
        self.assertNotIn('<b>Alice</b>', html)
        self.assertIn('Hello\tWorld<br>&lt;script&gt;alert(1)&lt;/script&gt;', html)
        self.assertNotIn('<script>alert(1)</script>', html)

        # Second valid POST -> newest-first ordering
        second_post = urlencode({
            'name': 'Bob',
            'tag': 'zig',
            'message': 'Second entry!',
        }).encode('utf-8')
        status, headers, _ = http_request(
            self.port,
            'POST',
            '/cgi-bin/guestbook.pl',
            headers={'Content-Type': 'application/x-www-form-urlencoded'},
            body=second_post,
        )
        self.assertEqual(status, 'HTTP/1.1 303 See Other')

        status, _, body = http_request(self.port, 'GET', '/cgi-bin/guestbook.pl')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        html = body.decode('utf-8')
        self.assertIn('Entries (2)', html)
        self.assertLess(html.index('Bob'), html.index('&lt;b&gt;Alice&lt;/b&gt;'))

        # State file lives outside www and cgi-bin
        self.assertTrue((self.base / 'data' / 'guestbook.tsv').is_file())
        status, _, _ = http_request(self.port, 'GET', '/guestbook.tsv')
        self.assertEqual(status, 'HTTP/1.1 404 Not Found')
        status, _, _ = http_request(self.port, 'GET', '/cgi-bin/guestbook.tsv')
        self.assertEqual(status, 'HTTP/1.1 404 Not Found')

    def test_blosxom_throwback_index_permalink_rss_and_rejections(self):
        status, headers, body = http_request(self.port, 'GET', '/cgi-bin/blosxom.pl')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['content-type'], 'text/html; charset=utf-8')
        html = body.decode('utf-8')
        self.assertIn('cgi.zig blosxom', html)
        self.assertIn('CGI Is Not Dead, It Is Merely Resting', html)
        self.assertIn('XML-RPC and Cheerios', html)
        self.assertIn('cgi.zig | The future is a Perl script.', html)
        self.assertIn('/cgi-bin/blosxom.pl/index.rss', html)

        status, _, body = http_request(self.port, 'GET', '/cgi-bin/blosxom.pl/the-future-is-a-perl-script')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        html = body.decode('utf-8')
        self.assertIn('The Future Is a Perl Script', html)
        self.assertIn('hello, approximately 2003', html)

        status, headers, body = http_request(self.port, 'GET', '/cgi-bin/blosxom.pl/index.rss')
        self.assertEqual(status, 'HTTP/1.1 200 OK')
        self.assertEqual(headers['content-type'], 'application/rss+xml; charset=utf-8')
        xml = body.decode('utf-8')
        self.assertIn('<rss version="2.0">', xml)
        self.assertIn('<title>cgi.zig blosxom</title>', xml)
        self.assertIn('XML-RPC and Cheerios', xml)

        status, _, body = http_request(self.port, 'GET', '/cgi-bin/blosxom.pl/<script>alert(1)</script>')
        self.assertEqual(status, 'HTTP/1.1 404 Not Found')
        self.assertNotIn(b'<script>alert(1)</script>', body)

        status, _, _ = http_request(self.port, 'POST', '/cgi-bin/blosxom.pl', body=b'x=1')
        self.assertEqual(status, 'HTTP/1.1 405 Method Not Allowed')


if __name__ == '__main__':
    unittest.main()
