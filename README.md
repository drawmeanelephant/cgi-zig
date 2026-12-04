# cgi.zig

**The future is a Perl script.**

cgi.zig is a native HTTP/1.1 and CGI/1.1 server written in Zig. It ships with a static example site, standard-library-only Perl CGI applications, a terminal controller, a macOS menu bar controller, and a Windows system tray controller. It is intended for local development and experimentation, not for deployment on an untrusted network.

## Requirements

- macOS on Apple Silicon, or Windows 10/11 on x86_64
- Zig 0.17.1
- Perl: the system Perl at `/usr/bin/perl` on macOS, or Strawberry Perl/`perl.exe` on `PATH` on Windows for the `.pl` examples
- Xcode or the Xcode command line tools, for the Swift menu bar controller on macOS
- Python 3, for `tools/cgictl` and the integration tests

The Perl examples use only core Perl 5 modules. No CPAN modules are required.

## Build and run

```sh
zig build
./zig-out/bin/cgid --foreground --port 8080 --root examples/www --cgi-root examples/cgi-bin
```

Open `http://127.0.0.1:8080/` in a browser, or test from another terminal:

```sh
curl http://127.0.0.1:8080/cgi-bin/hello.pl
curl "http://127.0.0.1:8080/cgi-bin/echo.pl?name=Ada+Lovelace&tag=zig&tag=perl"
curl http://127.0.0.1:8080/cgi-bin/env.pl
curl http://127.0.0.1:8080/cgi-bin/counter.pl
curl -i -X POST -H "Content-Type: application/x-www-form-urlencoded" \
  -d "name=Larry&tag=perl&message=Hello+from+curl" \
  http://127.0.0.1:8080/cgi-bin/guestbook.pl
python3 tests/integration.py
```

On macOS, `zig build` creates the server, a standalone menu bar executable, and a double-clickable app bundle. On Windows, it creates the server and a native system tray executable:

- `zig-out/bin/cgid` or `cgid.exe`, the HTTP and CGI server
- `zig-out/bin/cgibar` or `cgibar.exe`, the menu bar/system tray controller
- `zig-out/cgi-zig.app`, the macOS app-bundle form of the same controller with the examples included

To build only the server, run `zig build -Dmenubar=false`.

## Use the menu bar or system tray controller

macOS:

```sh
open zig-out/cgi-zig.app
```

Windows:

```powershell
zig-out\bin\cgibar.exe
```

The controller starts `cgid` when it opens. On macOS it lives in the menu bar; on Windows it uses the notification area/system tray near the clock through `Shell_NotifyIconW`, which remains the supported Win32 mechanism for tray-only apps (including modern WinUI/desktop apps). Its menu can start, stop, and restart the server, open the site or CGI demo, copy the server URL, choose document and CGI roots, select a port, open the server log, and reset the example roots. macOS stores those settings in user defaults; Windows stores them under `HKCU\Software\cgi-zig`.

When running the controller executable directly, these environment variables override the saved settings:

- `CGI_ZIG_DOCUMENT_ROOT`
- `CGI_ZIG_CGI_ROOT`
- `CGI_ZIG_PORT`
- `CGID_PATH`, the path to the server executable

## Use cgictl

`tools/cgictl` can run the server in the background, inspect it, open logs, open the controller, and install a launchd agent on macOS. Put options before the command:

```sh
tools/cgictl --config examples/cgid.conf start
tools/cgictl status
tools/cgictl logs
tools/cgictl open
tools/cgictl stop
```

Useful commands are:

| Command | Action |
| --- | --- |
| `start` | Start `cgid` in the background and write a pid file. |
| `stop` | Stop the pid-file-managed server. |
| `restart` | Stop and start the pid-file-managed server. |
| `status` | Print the process, reachability, launchd, URL, and log state as JSON. |
| `logs` | Print the last 100 log lines. |
| `open` | Open the site in the default browser. |
| `menu` | Open the menu bar or system tray controller. |
| `doctor` | Check the executable, roots, and CGI script permissions. |
| `install-launchd` | Install and load `~/Library/LaunchAgents/dev.cgi-zig.cgid.plist`. |
| `uninstall-launchd` | Unload and remove that launchd agent. |

The launchd agent keeps `cgid` running and does not use the `cgictl` pid file. To change its configuration, run `install-launchd` again with the desired options. To stop it, run `uninstall-launchd`.

## Configure the server

`cgid` and `tools/cgictl` accept a small `key=value` configuration file. See `examples/cgid.conf`:

```ini
host = 127.0.0.1
port = 8080
root = examples/www
cgi_root = examples/cgi-bin
```

Blank lines and lines starting with `#` are ignored. Values may use single or double quotes. Command-line options override file values:

```sh
./zig-out/bin/cgid --config examples/cgid.conf --port 8090
tools/cgictl --config examples/cgid.conf --port 8090 start
```

Paths are relative to the server working directory. `host` must be a dotted IPv4 address. The default `127.0.0.1` is the only recommended value unless you understand the trust boundary below.

## Example site and Perl CGI demos

All example CGI scripts use only Perl 5 core modules (`strict`, `warnings`, `Cwd`, `Fcntl`, `File::Basename`, `File::Spec`, `IO::Handle`, `POSIX`, `Time::HiRes`, and `Time::Local`) and a small local helper (`examples/lib/CgiSite.pm`).

| Endpoint | Description |
| --- | --- |
| `/` (`/index.html`, `/style.css`, `/favicon.svg`) | Static landing page with quick links and an inline query-echo form. |
| `/cgi-bin/hello.pl` | Standalone 5-line plain-text Perl CGI script with no local imports. |
| `/cgi-bin/dynamic.pl` | Server-rendered dynamic HTML: live UTC/local clock, ephemeral worker PID, accent theme selection, and parameterized powers table (`?name=...&rows=1..12&theme=amber\|emerald\|cobalt`). |
| `/cgi-bin/echo.pl` | Safe `QUERY_STRING` decoder: handles `+` spaces, `%XX` escapes, UTF-8 bytes, repeated keys, and empty values with strict HTML escaping. |
| `/cgi-bin/form.pl` | Validated `POST` (`application/x-www-form-urlencoded`) form handler with required fields, allowlisted select/radio/checkbox values, `400`/`415` error handling, and HTML-escaped re-rendering. |
| `/cgi-bin/env.pl` | Filtered environment inspector: displays allowlisted CGI/1.1 variables and safe `HTTP_*` request headers while redacting non-allowlisted keys (such as `PATH` or `HTTP_COOKIE`) without revealing their values. |
| `/cgi-bin/counter.pl` | Persistent file-backed visitor counter using `O_NOFOLLOW` and exclusive `flock(LOCK_EX)`. Supports read-only `?mode=peek`, ignores `HEAD` increments, and resets via `POST action=reset` (`303 See Other`). |
| `/cgi-bin/blosxom.pl` | Blosxom-inspired plain-text weblog with `PATH_INFO` permalinks, small server-rendered entries, and RSS output. Entries live outside the document and CGI roots in `examples/blosxom/`. |
| `/cgi-bin/guestbook.pl` | Persistent flat-file guestbook (up to 100 latest entries) using escaped TSV storage under `flock(LOCK_EX)`, HTML output escaping, and Post/Redirect/Get (`303 See Other`). |

Persistent state for `counter.pl` and `guestbook.pl` is stored in `examples/data/`, a sibling of `examples/www/` and `examples/cgi-bin/` that is ignored by git. If that sibling directory is not writable, scripts fall back to a per-UID `0700` directory under the system temporary directory.

## Server behavior

- Each accepted connection runs on its own thread, with at most 32 concurrent connections.
- `GET`, `HEAD`, and `POST` are supported.
- Static files use extension-based MIME types for common HTML, CSS, image, font, script, data, document, and WebAssembly formats.
- CGI scripts may live in subdirectories below `--cgi-root`. The server resolves the executable path prefix as `SCRIPT_NAME` and passes the remainder as `PATH_INFO`.
- CGI execution uses each script's shebang or native executable format on POSIX systems; scripts need executable permission bits there. On Windows, `.pl` files run through `perl.exe`, `.exe` files run directly, and `.bat`/`.cmd` files run through `cmd.exe`.
- CGI output may use CRLF or LF line endings. `Content-Type`, `Status`, `Location`, and `Cache-Control` have defined handling. Up to 16 additional safe response headers pass through, including `Set-Cookie`. Framing and server-controlled headers are filtered.
- CGI processes run with a wall-clock deadline of about 5 seconds. POSIX builds also apply a 4-second CPU limit, a 1 MiB file-size limit, and a 64-descriptor limit; Windows currently enforces the wall-clock and output-size limits but not those resource limits or descendant-process cleanup.
- `Authorization`, `Proxy-Authorization`, and `Proxy` request headers are stripped before CGI execution. Other unique request headers become `HTTP_*` variables, up to 32 headers.
- The server requires existing, separate document and CGI directories; POSIX builds also refuse to run as root.

## Verify changes

```sh
zig fmt --check build.zig src/main.zig src/main_windows.zig
zig build --summary all
python3 tests/integration.py
```

On Windows, run:

```powershell
zig build -Dmenubar=false --summary all
python tests/windows_smoke.py
```

The GitHub Actions workflow in `.github/workflows/ci.yml` runs the macOS integration tests and the Windows build/smoke tests.

## Current limitations

This remains a local-development server, not a production server:

- **HTTP subset**: Connections close after one response. Chunked transfer encoding, keep-alive, TLS, request streaming, and HTTP/1.0 are unsupported. Request headers are limited to 16 KiB, and request bodies and CGI outputs to 1 MiB each. Socket timeouts are per operation (5 seconds), not absolute request deadlines. `POST` requires `Content-Length`. Static `POST` is rejected with `405`.
- **CGI subset (partial RFC 3875)**: Response bodies are buffered in memory. CGI stderr is drained and discarded. Nonzero exits, malformed or oversized output, and timeouts become `502 Bad Gateway`. There are no memory or subprocess-count limits.
- **Filesystem and trust boundaries**:
  - Static files are opened component-by-component with `openat` and `O_NOFOLLOW`. CGI scripts are checked the same way, then executed by pathname: a local actor with write access to `--cgi-root` could replace a file between check and `execve`.
  - Document-root and CGI-root separation is checked at startup; later filesystem changes can invalidate that check.
  - Static serving does not filter source files. Do not place secrets or scripts inside the document root.
  - CGI programs execute with your user privileges and are not sandboxed.
  - No public-internet hardening claim is made, even though the bind address is configurable.

## Security

This project executes CGI scripts with your user privileges and makes no public-internet hardening claim. Keep the default localhost bind address unless you deliberately control the network and the served content. See [SECURITY.md](SECURITY.md) for the trust model and private vulnerability-reporting process.

## License

cgi.zig is available under the [MIT License](LICENSE).
