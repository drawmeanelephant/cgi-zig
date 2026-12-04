const std = @import("std");
const c = @import("c");
extern "c" fn signal(c_int, usize) usize;
const A = std.heap.page_allocator;
const limit = 1024 * 1024;
fn sendAll(fd: c_int, bytes: []const u8) bool {
    var off: usize = 0;
    while (off < bytes.len) {
        const n = c.write(fd, bytes.ptr + off, bytes.len - off);
        if (n <= 0) return false;
        off += @intCast(n);
    }
    return true;
}
const Header = struct {
    key: []const u8,
    val: []const u8,
};
const max_http_headers = 32;
const max_cgi_extra_headers = 16;
var cgi_fork_mutex: std.atomic.Mutex = .unlocked;
fn lockCgiForkMutex() void {
    while (!cgi_fork_mutex.tryLock()) std.atomic.spinLoopHint();
}
fn respondEx(fd: c_int, code: []const u8, typ: []const u8, location: []const u8, cache_control: []const u8, extra_headers: []const Header, body: []const u8, head: bool) void {
    var hdr_buf: [32768]u8 = undefined;
    var len: usize = 0;
    const status_line = std.fmt.bufPrint(hdr_buf[len..], "HTTP/1.1 {s}\r\n", .{code}) catch return;
    len += status_line.len;
    if (typ.len > 0) {
        const s = std.fmt.bufPrint(hdr_buf[len..], "Content-Type: {s}\r\n", .{typ}) catch return;
        len += s.len;
    }
    if (location.len > 0) {
        const s = std.fmt.bufPrint(hdr_buf[len..], "Location: {s}\r\n", .{location}) catch return;
        len += s.len;
    }
    if (cache_control.len > 0) {
        const s = std.fmt.bufPrint(hdr_buf[len..], "Cache-Control: {s}\r\n", .{cache_control}) catch return;
        len += s.len;
    }
    for (extra_headers) |h| {
        const s = std.fmt.bufPrint(hdr_buf[len..], "{s}: {s}\r\n", .{ h.key, h.val }) catch return;
        len += s.len;
    }
    const tail = std.fmt.bufPrint(hdr_buf[len..], "Content-Length: {d}\r\nConnection: close\r\nX-Content-Type-Options: nosniff\r\n\r\n", .{body.len}) catch return;
    len += tail.len;
    _ = sendAll(fd, hdr_buf[0..len]);
    if (!head) _ = sendAll(fd, body);
}
fn respond(fd: c_int, code: []const u8, typ: []const u8, body: []const u8, head: bool) void {
    respondEx(fd, code, typ, "", "", &[_]Header{}, body, head);
}
fn fail(fd: c_int, status: []const u8) void {
    respond(fd, status, "text/plain", status, false);
}
fn safePath(raw: []const u8) ?[]u8 {
    const out = A.alloc(u8, raw.len) catch return null;
    var i: usize = 0;
    var n: usize = 0;
    while (i < raw.len) : (i += 1) {
        var ch = raw[i];
        if (ch == '%') {
            if (i + 2 >= raw.len) {
                A.free(out);
                return null;
            }
            ch = std.fmt.parseInt(u8, raw[i + 1 .. i + 3], 16) catch {
                A.free(out);
                return null;
            };
            i += 2;
        }
        if (ch < 32 or ch == 127 or ch == '\\' or ch == 0) {
            A.free(out);
            return null;
        }
        out[n] = ch;
        n += 1;
    }
    const result = out[0..n];
    if (result.len == 0 or result[0] != '/') {
        A.free(out);
        return null;
    }
    var parts = std.mem.splitScalar(u8, result, '/');
    while (parts.next()) |p| if (std.mem.eql(u8, p, ".") or std.mem.eql(u8, p, "..")) {
        A.free(out);
        return null;
    };
    return result;
}
fn openBelow(root: []const u8, path: []const u8) c_int {
    const rootz = std.fmt.allocPrintSentinel(A, "{s}", .{root}, 0) catch return -1;
    defer A.free(rootz);
    var dir = c.open(rootz.ptr, c.O_RDONLY | c.O_DIRECTORY | c.O_NOFOLLOW);
    if (dir < 0) return -1;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |part| {
        if (part.len == 0) continue;
        const z = std.fmt.allocPrintSentinel(A, "{s}", .{part}, 0) catch {
            _ = c.close(dir);
            return -1;
        };
        defer A.free(z);
        const is_last = it.peek() == null;
        const fd = c.openat(dir, z.ptr, c.O_RDONLY | c.O_NOFOLLOW | (if (is_last) @as(c_int, 0) else c.O_DIRECTORY));
        _ = c.close(dir);
        if (fd < 0) return -1;
        dir = fd;
    }
    var st: c.struct_stat = undefined;
    if (c.fstat(dir, &st) != 0 or (st.st_mode & c.S_IFMT) != c.S_IFREG) {
        _ = c.close(dir);
        return -1;
    }
    return dir;
}
fn serveStatic(fd: c_int, root: []const u8, path: []const u8, head: bool) void {
    const name = if (std.mem.eql(u8, path, "/")) "/index.html" else path;
    const file = openBelow(root, name);
    if (file < 0) {
        fail(fd, "404 Not Found");
        return;
    }
    defer _ = c.close(file);
    const data = A.alloc(u8, limit + 1) catch return;
    defer A.free(data);
    var n: usize = 0;
    while (n < data.len) {
        const k = c.read(file, data.ptr + n, data.len - n);
        if (k <= 0) break;
        n += @intCast(k);
    }
    if (n > limit) {
        fail(fd, "413 Content Too Large");
        return;
    }
    const typ = if (std.mem.endsWith(u8, name, ".html"))
        "text/html; charset=utf-8"
    else if (std.mem.endsWith(u8, name, ".css"))
        "text/css; charset=utf-8"
    else if (std.mem.endsWith(u8, name, ".svg"))
        "image/svg+xml"
    else if (std.mem.endsWith(u8, name, ".js"))
        "text/javascript; charset=utf-8"
    else if (std.mem.endsWith(u8, name, ".txt"))
        "text/plain; charset=utf-8"
    else if (std.mem.endsWith(u8, name, ".json"))
        "application/json; charset=utf-8"
    else if (std.mem.endsWith(u8, name, ".ico"))
        "image/x-icon"
    else if (std.mem.endsWith(u8, name, ".png"))
        "image/png"
    else if (std.mem.endsWith(u8, name, ".jpg") or std.mem.endsWith(u8, name, ".jpeg"))
        "image/jpeg"
    else if (std.mem.endsWith(u8, name, ".gif"))
        "image/gif"
    else if (std.mem.endsWith(u8, name, ".webp"))
        "image/webp"
    else if (std.mem.endsWith(u8, name, ".xml"))
        "application/xml; charset=utf-8"
    else if (std.mem.endsWith(u8, name, ".pdf"))
        "application/pdf"
    else if (std.mem.endsWith(u8, name, ".wasm"))
        "application/wasm"
    else if (std.mem.endsWith(u8, name, ".woff"))
        "font/woff"
    else if (std.mem.endsWith(u8, name, ".woff2"))
        "font/woff2"
    else
        "application/octet-stream";
    respond(fd, "200 OK", typ, data[0..n], head);
}
fn env(name: []const u8, value: []const u8) [:0]u8 {
    return std.fmt.allocPrintSentinel(A, "{s}={s}", .{ name, value }, 0) catch unreachable;
}
fn httpEnv(name: []const u8, value: []const u8) [:0]u8 {
    const out = A.allocSentinel(u8, 5 + name.len + 1 + value.len, 0) catch unreachable;
    @memcpy(out[0..5], "HTTP_");
    for (name, 0..) |ch, idx| {
        out[5 + idx] = if (ch == '-') '_' else std.ascii.toUpper(ch);
    }
    out[5 + name.len] = '=';
    @memcpy(out[6 + name.len .. 6 + name.len + value.len], value);
    return out;
}
const CgiHeaderEnd = struct {
    pos: usize,
    len: usize,
};
fn cgiHeaderEnd(output: []const u8) ?CgiHeaderEnd {
    if (std.mem.indexOf(u8, output, "\r\n\r\n")) |p| return .{ .pos = p, .len = 4 };
    if (std.mem.indexOf(u8, output, "\n\n")) |p| return .{ .pos = p, .len = 2 };
    return null;
}
fn validHeaderName(key: []const u8) bool {
    if (key.len == 0) return false;
    for (key) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-') return false;
    return true;
}
fn forbiddenCgiResponseHeader(key: []const u8) bool {
    const blocked = [_][]const u8{ "Content-Type", "Status", "Location", "Cache-Control", "Content-Length", "Connection", "Transfer-Encoding", "Server", "Date", "X-Content-Type-Options" };
    for (blocked) |name| if (std.ascii.eqlIgnoreCase(key, name)) return true;
    return false;
}
const CgiTarget = struct {
    fd: c_int,
    script_rel: []u8,
    path_info: []const u8,
};
fn resolveCgi(root: []const u8, rel: []const u8) ?CgiTarget {
    if (rel.len == 0 or rel[0] == '/') return null;
    var cut = rel.len;
    while (cut > 0) {
        while (cut > 0 and rel[cut - 1] == '/') cut -= 1;
        if (cut == 0) return null;
        const candidate = rel[0..cut];
        const script = openBelow(root, candidate);
        if (script >= 0) {
            const owned = A.dupe(u8, candidate) catch {
                _ = c.close(script);
                return null;
            };
            return .{ .fd = script, .script_rel = owned, .path_info = if (cut < rel.len) rel[cut..] else "" };
        }
        cut = std.mem.lastIndexOfScalar(u8, rel[0..cut], '/') orelse return null;
    }
    return null;
}
fn cgi(fd: c_int, root: []const u8, document_root: []const u8, path: []const u8, query: []const u8, method: []const u8, body: []const u8, content_type: []const u8, http_headers: []const Header, host: []const u8, remote_addr: []const u8, port: u16, head: bool) void {
    const rel = path["/cgi-bin/".len..];
    const target = resolveCgi(root, rel) orelse {
        fail(fd, "404 Not Found");
        return;
    };
    defer A.free(target.script_rel);
    defer _ = c.close(target.fd);
    var st: c.struct_stat = undefined;
    _ = c.fstat(target.fd, &st);
    if ((st.st_mode & 0o111) == 0) {
        fail(fd, "403 Forbidden");
        return;
    }
    const scriptpath = std.fmt.allocPrintSentinel(A, "{s}/{s}", .{ root, target.script_rel }, 0) catch return;
    defer A.free(scriptpath);
    const script_name = std.fmt.allocPrint(A, "/cgi-bin/{s}", .{target.script_rel}) catch return;
    defer A.free(script_name);
    const path_translated = if (target.path_info.len > 0)
        std.fmt.allocPrint(A, "{s}{s}", .{ document_root, target.path_info }) catch return
    else
        A.dupe(u8, "") catch return;
    defer A.free(path_translated);
    const portstr = std.fmt.allocPrint(A, "{d}", .{port}) catch return;
    defer A.free(portstr);
    const lenstr = std.fmt.allocPrint(A, "{d}", .{body.len}) catch return;
    defer A.free(lenstr);
    const base_vars = [_][:0]u8{ env("GATEWAY_INTERFACE", "CGI/1.1"), env("SERVER_SOFTWARE", "cgi.zig/0.1"), env("SERVER_PROTOCOL", "HTTP/1.1"), env("SERVER_NAME", host), env("SERVER_PORT", portstr), env("REQUEST_METHOD", method), env("QUERY_STRING", query), env("SCRIPT_NAME", script_name), env("PATH_INFO", target.path_info), env("PATH_TRANSLATED", path_translated), env("REMOTE_ADDR", remote_addr), env("CONTENT_LENGTH", lenstr), env("CONTENT_TYPE", content_type), env("PATH", "/usr/bin:/bin") };
    var all_vars: [base_vars.len + max_http_headers][:0]u8 = undefined;
    var var_count: usize = 0;
    for (base_vars) |v| {
        all_vars[var_count] = v;
        var_count += 1;
    }
    for (http_headers) |h| {
        if (var_count >= all_vars.len) break;
        all_vars[var_count] = httpEnv(h.key, h.val);
        var_count += 1;
    }
    defer for (all_vars[0..var_count]) |v| A.free(v);
    var envp: [base_vars.len + max_http_headers + 1]?[*:0]const u8 = undefined;
    for (all_vars[0..var_count], 0..) |v, j| envp[j] = v.ptr;
    envp[var_count] = null;
    var pin: [2]c_int = undefined;
    var pout: [2]c_int = undefined;
    var perr: [2]c_int = undefined;
    lockCgiForkMutex();
    if (c.pipe(&pin) != 0) {
        cgi_fork_mutex.unlock();
        fail(fd, "500 Internal Server Error");
        return;
    }
    for (pin) |f| _ = c.fcntl(f, c.F_SETFD, c.FD_CLOEXEC);
    if (c.pipe(&pout) != 0) {
        _ = c.close(pin[0]);
        _ = c.close(pin[1]);
        cgi_fork_mutex.unlock();
        fail(fd, "500 Internal Server Error");
        return;
    }
    for (pout) |f| _ = c.fcntl(f, c.F_SETFD, c.FD_CLOEXEC);
    if (c.pipe(&perr) != 0) {
        _ = c.close(pin[0]);
        _ = c.close(pin[1]);
        _ = c.close(pout[0]);
        _ = c.close(pout[1]);
        cgi_fork_mutex.unlock();
        fail(fd, "500 Internal Server Error");
        return;
    }
    for (perr) |f| _ = c.fcntl(f, c.F_SETFD, c.FD_CLOEXEC);
    const pid = c.fork();
    if (pid == 0) {
        _ = c.setpgid(0, 0);
        var cpu_limit = c.struct_rlimit{ .rlim_cur = 4, .rlim_max = 4 };
        var file_limit = c.struct_rlimit{ .rlim_cur = limit + 1, .rlim_max = limit + 1 };
        var fd_limit = c.struct_rlimit{ .rlim_cur = 64, .rlim_max = 64 };
        _ = c.setrlimit(c.RLIMIT_CPU, &cpu_limit);
        _ = c.setrlimit(c.RLIMIT_FSIZE, &file_limit);
        _ = c.setrlimit(c.RLIMIT_NOFILE, &fd_limit);
        _ = c.dup2(pin[0], 0);
        _ = c.dup2(pout[1], 1);
        _ = c.dup2(perr[1], 2);
        for ([_]c_int{ pin[0], pin[1], pout[0], pout[1], perr[0], perr[1], fd }) |f| _ = c.close(f);
        const args = [_:null]?[*:0]const u8{scriptpath.ptr};
        _ = c.execve(scriptpath.ptr, @ptrCast(&args), @ptrCast(&envp));
        c._exit(127);
    }
    _ = c.close(pin[0]);
    _ = c.close(pout[1]);
    _ = c.close(perr[1]);
    if (pid < 0) {
        _ = c.close(pin[1]);
        _ = c.close(pout[0]);
        _ = c.close(perr[0]);
        cgi_fork_mutex.unlock();
        fail(fd, "500 Internal Server Error");
        return;
    }
    _ = c.setpgid(pid, pid);
    cgi_fork_mutex.unlock();
    for ([_]c_int{ pin[1], pout[0], perr[0] }) |f| _ = c.fcntl(f, c.F_SETFL, c.O_NONBLOCK);
    const output = A.alloc(u8, limit + 1) catch unreachable;
    defer A.free(output);
    var used: usize = 0;
    var written: usize = 0;
    var input_open = true;
    var out_open = true;
    var err_open = true;
    var bad = false;
    var err_bytes: usize = 0;
    var start: c.struct_timespec = undefined;
    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &start);
    while (input_open or out_open or err_open) {
        var now: c.struct_timespec = undefined;
        _ = c.clock_gettime(c.CLOCK_MONOTONIC, &now);
        if (now.tv_sec - start.tv_sec >= 5) {
            bad = true;
            break;
        }
        if (input_open and written == body.len) {
            _ = c.close(pin[1]);
            input_open = false;
        }
        var fds = [_]c.struct_pollfd{ .{ .fd = if (input_open) pin[1] else -1, .events = c.POLLOUT, .revents = 0 }, .{ .fd = if (out_open) pout[0] else -1, .events = c.POLLIN, .revents = 0 }, .{ .fd = if (err_open) perr[0] else -1, .events = c.POLLIN, .revents = 0 } };
        _ = c.poll(&fds, 3, 100);
        if (input_open and fds[0].revents != 0) {
            const n = c.write(pin[1], body.ptr + written, body.len - written);
            if (n > 0) written += @intCast(n) else {
                _ = c.close(pin[1]);
                input_open = false;
            }
        }
        if (out_open and fds[1].revents != 0) {
            const n = c.read(pout[0], output.ptr + used, output.len - used);
            if (n > 0) {
                used += @intCast(n);
                if (used == output.len) {
                    bad = true;
                    break;
                }
            } else {
                _ = c.close(pout[0]);
                out_open = false;
            }
        }
        if (err_open and fds[2].revents != 0) {
            var discard: [4096]u8 = undefined;
            const n = c.read(perr[0], &discard, discard.len);
            if (n > 0) {
                err_bytes += @intCast(n);
                if (err_bytes > limit) {
                    bad = true;
                    break;
                }
            } else {
                _ = c.close(perr[0]);
                err_open = false;
            }
        }
    }
    if (input_open) _ = c.close(pin[1]);
    if (out_open) _ = c.close(pout[0]);
    if (err_open) _ = c.close(perr[0]);
    var status: c_int = 0;
    while (!bad) {
        const done = c.waitpid(pid, &status, c.WNOHANG);
        if (done == pid) break;
        if (done < 0) {
            bad = true;
            break;
        }
        var now: c.struct_timespec = undefined;
        _ = c.clock_gettime(c.CLOCK_MONOTONIC, &now);
        if (now.tv_sec - start.tv_sec >= 5) {
            bad = true;
            break;
        }
        _ = c.usleep(10000);
    }
    if (bad) {
        _ = c.kill(-pid, c.SIGKILL);
        _ = c.waitpid(pid, &status, 0);
    }
    _ = c.kill(-pid, c.SIGKILL);
    if (bad or status != 0) {
        fail(fd, "502 Bad Gateway");
        return;
    }
    const header_end = cgiHeaderEnd(output[0..used]) orelse {
        fail(fd, "502 Bad Gateway");
        return;
    };
    var typ: []const u8 = "";
    var code: []const u8 = "200 OK";
    var has_status = false;
    var location: []const u8 = "";
    var cache_control: []const u8 = "";
    var extra_headers: [max_cgi_extra_headers]Header = undefined;
    var extra_count: usize = 0;
    var headers = std.mem.splitScalar(u8, output[0..header_end.pos], '\n');
    while (headers.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse {
            fail(fd, "502 Bad Gateway");
            return;
        };
        const key = line[0..colon];
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (!validHeaderName(key) or value.len > 1024) {
            fail(fd, "502 Bad Gateway");
            return;
        }
        for (value) |ch| if (ch < 32 or ch == 127) {
            fail(fd, "502 Bad Gateway");
            return;
        };
        if (std.ascii.eqlIgnoreCase(key, "Content-Type")) {
            typ = value;
        } else if (std.ascii.eqlIgnoreCase(key, "Status")) {
            if (value.len < 5 or !std.ascii.isDigit(value[0]) or !std.ascii.isDigit(value[1]) or !std.ascii.isDigit(value[2]) or value[3] != ' ' or value[0] < '2' or value[0] > '5') {
                fail(fd, "502 Bad Gateway");
                return;
            }
            code = value;
            has_status = true;
        } else if (std.ascii.eqlIgnoreCase(key, "Location")) {
            if (value.len == 0) {
                fail(fd, "502 Bad Gateway");
                return;
            }
            location = value;
        } else if (std.ascii.eqlIgnoreCase(key, "Cache-Control")) {
            cache_control = value;
        } else if (!forbiddenCgiResponseHeader(key) and extra_count < max_cgi_extra_headers) {
            var dup = false;
            for (extra_headers[0..extra_count]) |existing| {
                if (std.ascii.eqlIgnoreCase(existing.key, key)) {
                    dup = true;
                    break;
                }
            }
            if (!dup) {
                extra_headers[extra_count] = .{ .key = key, .val = value };
                extra_count += 1;
            }
        }
    }
    if (typ.len == 0 and location.len == 0) {
        fail(fd, "502 Bad Gateway");
        return;
    }
    if (location.len > 0 and !has_status) {
        code = "302 Found";
    }
    respondEx(fd, code, typ, location, cache_control, extra_headers[0..extra_count], output[header_end.pos + header_end.len .. used], head);
}
fn handle(fd: c_int, root: []const u8, cgiroot: []const u8, host: []const u8, remote_addr: []const u8, port: u16) void {
    const buf = A.alloc(u8, limit + 16384) catch return;
    defer A.free(buf);
    var n: usize = 0;
    var end: ?usize = null;
    while (n < 16384) {
        const k = c.read(fd, buf.ptr + n, 16384 - n);
        if (k <= 0) return;
        n += @intCast(k);
        if (std.mem.indexOf(u8, buf[0..n], "\r\n\r\n")) |p| {
            end = p + 4;
            break;
        }
    }
    const e = end orelse {
        fail(fd, "431 Request Header Fields Too Large");
        return;
    };
    var lines = std.mem.splitSequence(u8, buf[0 .. e - 4], "\r\n");
    const first = lines.next() orelse return;
    var req = std.mem.splitScalar(u8, first, ' ');
    const method = req.next() orelse return;
    const target = req.next() orelse return;
    const version = req.next() orelse return;
    if (req.next() != null or !std.mem.eql(u8, version, "HTTP/1.1")) {
        fail(fd, "400 Bad Request");
        return;
    }
    const head = std.mem.eql(u8, method, "HEAD");
    if (!head and !std.mem.eql(u8, method, "GET") and !std.mem.eql(u8, method, "POST")) {
        fail(fd, "405 Method Not Allowed");
        return;
    }
    var content_length: usize = 0;
    var has_length = false;
    var has_host = false;
    var content_type: []const u8 = "";
    var http_headers: [max_http_headers]Header = undefined;
    var http_header_count: usize = 0;
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse {
            fail(fd, "400 Bad Request");
            return;
        };
        const key = line[0..colon];
        const val = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (key.len == 0) {
            fail(fd, "400 Bad Request");
            return;
        }
        for (key) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-') {
            fail(fd, "400 Bad Request");
            return;
        };
        for (val) |ch| if ((ch < 32 and ch != '\t') or ch == 127) {
            fail(fd, "400 Bad Request");
            return;
        };
        if (std.ascii.eqlIgnoreCase(key, "Content-Type")) content_type = val;
        if (std.ascii.eqlIgnoreCase(key, "Host")) {
            if (has_host or val.len == 0) {
                fail(fd, "400 Bad Request");
                return;
            }
            has_host = true;
        }
        if (std.ascii.eqlIgnoreCase(key, "Transfer-Encoding")) {
            fail(fd, "400 Bad Request");
            return;
        }
        if (std.ascii.eqlIgnoreCase(key, "Content-Length")) {
            if (has_length or val.len == 0) {
                fail(fd, "400 Bad Request");
                return;
            }
            for (val) |ch| if (!std.ascii.isDigit(ch)) {
                fail(fd, "400 Bad Request");
                return;
            };
            content_length = std.fmt.parseInt(usize, val, 10) catch {
                fail(fd, "400 Bad Request");
                return;
            };
            has_length = true;
        }
        if (!std.ascii.eqlIgnoreCase(key, "Content-Type") and
            !std.ascii.eqlIgnoreCase(key, "Content-Length") and
            !std.ascii.eqlIgnoreCase(key, "Authorization") and
            !std.ascii.eqlIgnoreCase(key, "Proxy-Authorization") and
            !std.ascii.eqlIgnoreCase(key, "Proxy") and
            http_header_count < max_http_headers)
        {
            var dup = false;
            for (http_headers[0..http_header_count]) |existing| {
                if (std.ascii.eqlIgnoreCase(existing.key, key)) {
                    dup = true;
                    break;
                }
            }
            if (!dup) {
                http_headers[http_header_count] = .{ .key = key, .val = val };
                http_header_count += 1;
            }
        }
    }
    if (!has_host) {
        fail(fd, "400 Bad Request");
        return;
    }
    if (content_length > limit) {
        fail(fd, "413 Content Too Large");
        return;
    }
    if (std.mem.eql(u8, method, "POST") and !has_length) {
        fail(fd, "411 Length Required");
        return;
    }
    const q = std.mem.indexOfScalar(u8, target, '?') orelse target.len;
    const query = if (q < target.len) target[q + 1 ..] else "";
    for (query) |ch| if (ch < 32 or ch == 127) {
        fail(fd, "400 Bad Request");
        return;
    };
    const path = safePath(target[0..q]) orelse {
        fail(fd, "400 Bad Request");
        return;
    };
    defer A.free(path.ptr[0..target[0..q].len]);
    if (std.mem.startsWith(u8, path, "/cgi-bin/")) {
        while (n - e < content_length) {
            const k = c.read(fd, buf.ptr + n, content_length - (n - e));
            if (k <= 0) {
                fail(fd, "400 Bad Request");
                return;
            }
            n += @intCast(k);
        }
        cgi(fd, cgiroot, root, path, query, method, buf[e .. e + content_length], content_type, http_headers[0..http_header_count], host, remote_addr, port, head);
        return;
    }
    if (std.mem.eql(u8, method, "POST")) {
        fail(fd, "405 Method Not Allowed");
        return;
    }
    serveStatic(fd, root, path, head);
}
const Config = struct {
    host: []const u8 = "127.0.0.1",
    root: []const u8 = "examples/www",
    cgi_root: []const u8 = "examples/cgi-bin",
    port: u16 = 8080,
};
fn usage() void {
    _ = c.dprintf(2, "usage: cgid [--config FILE] [--host IPv4] [--root DIR] [--cgi-root DIR] [--port PORT] [--foreground]\n");
}
fn setOption(cfg: *Config, key: []const u8, value: []const u8) bool {
    if (std.mem.eql(u8, key, "host")) {
        if (value.len == 0) return false;
        cfg.host = value;
    } else if (std.mem.eql(u8, key, "root")) {
        if (value.len == 0) return false;
        cfg.root = value;
    } else if (std.mem.eql(u8, key, "cgi-root") or std.mem.eql(u8, key, "cgi_root")) {
        if (value.len == 0) return false;
        cfg.cgi_root = value;
    } else if (std.mem.eql(u8, key, "port")) {
        cfg.port = std.fmt.parseInt(u16, value, 10) catch return false;
    } else {
        return false;
    }
    return true;
}
fn configValue(raw: []const u8) ?[]const u8 {
    var value = std.mem.trim(u8, raw, " \t");
    if (value.len >= 2 and ((value[0] == '"' and value[value.len - 1] == '"') or (value[0] == '\'' and value[value.len - 1] == '\''))) {
        value = value[1 .. value.len - 1];
    }
    if (value.len == 0) return null;
    return A.dupe(u8, value) catch null;
}
fn loadConfigFile(path: []const u8, cfg: *Config) bool {
    const pathz = std.fmt.allocPrintSentinel(A, "{s}", .{path}, 0) catch return false;
    defer A.free(pathz);
    const file = c.open(pathz.ptr, c.O_RDONLY | c.O_NOFOLLOW);
    if (file < 0) return false;
    defer _ = c.close(file);
    const data = A.alloc(u8, 16384) catch return false;
    defer A.free(data);
    var used: usize = 0;
    while (used < data.len) {
        const n = c.read(file, data.ptr + used, data.len - used);
        if (n < 0) return false;
        if (n == 0) break;
        used += @intCast(n);
    }
    if (used == data.len) return false;
    var lines = std.mem.splitScalar(u8, data[0..used], '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse return false;
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const value = configValue(line[eq + 1 ..]) orelse return false;
        if (!setOption(cfg, key, value)) return false;
    }
    return true;
}
const max_concurrent_connections = 32;
const ServerContext = struct {
    root: []const u8,
    cgi_root: []const u8,
    host: []const u8,
    port: u16,
    active: *std.atomic.Value(u32),
};
fn peerAddress(fd: c_int) ?[]u8 {
    var peer: c.struct_sockaddr_in = std.mem.zeroes(c.struct_sockaddr_in);
    var len: c.socklen_t = @sizeOf(@TypeOf(peer));
    if (c.getpeername(fd, @ptrCast(&peer), &len) != 0) return null;
    var text: [64]u8 = undefined;
    if (c.inet_ntop(c.AF_INET, &peer.sin_addr, &text, text.len) == null) return null;
    const slice = std.mem.span(@as([*:0]u8, @ptrCast(&text)));
    return A.dupe(u8, slice) catch null;
}
fn connectionWorker(fd: c_int, ctx: ServerContext) void {
    defer _ = ctx.active.fetchSub(1, .seq_cst);
    defer _ = c.close(fd);
    const remote_addr = peerAddress(fd) orelse (A.dupe(u8, "127.0.0.1") catch return);
    defer A.free(remote_addr);
    var tv = c.struct_timeval{ .tv_sec = 5, .tv_usec = 0 };
    _ = c.setsockopt(fd, c.SOL_SOCKET, c.SO_RCVTIMEO, &tv, @sizeOf(@TypeOf(tv)));
    _ = c.setsockopt(fd, c.SOL_SOCKET, c.SO_SNDTIMEO, &tv, @sizeOf(@TypeOf(tv)));
    handle(fd, ctx.root, ctx.cgi_root, ctx.host, remote_addr, ctx.port);
}
pub export fn main(argc: c_int, argv: [*][*:0]u8) c_int {
    var cfg = Config{};
    const arg_count: usize = @intCast(argc);
    var config_path: ?[]const u8 = null;
    var scan: usize = 1;
    while (scan < arg_count) : (scan += 1) {
        const arg = std.mem.span(argv[scan]);
        if (std.mem.eql(u8, arg, "--config") and scan + 1 < arg_count) {
            config_path = std.mem.span(argv[scan + 1]);
            scan += 1;
        } else if (std.mem.startsWith(u8, arg, "--config=")) {
            config_path = arg["--config=".len..];
        }
    }
    if (config_path) |path| {
        if (!loadConfigFile(path, &cfg)) {
            _ = c.dprintf(2, "invalid or unreadable config file\n");
            return 2;
        }
    }
    var i: usize = 1;
    while (i < arg_count) : (i += 1) {
        const arg = std.mem.span(argv[i]);
        if (std.mem.eql(u8, arg, "--help")) {
            usage();
            return 0;
        }
        if (std.mem.eql(u8, arg, "--version")) {
            _ = c.dprintf(2, "cgid 0.2\n");
            return 0;
        }
        if (std.mem.eql(u8, arg, "--foreground")) continue;
        if (std.mem.eql(u8, arg, "--config")) {
            if (i + 1 >= arg_count) {
                _ = c.dprintf(2, "missing option value\n");
                return 2;
            }
            i += 1;
            continue;
        }
        if (std.mem.startsWith(u8, arg, "--config=")) continue;
        if (!std.mem.startsWith(u8, arg, "--")) {
            _ = c.dprintf(2, "unknown argument\n");
            usage();
            return 2;
        }
        var key: []const u8 = arg[2..];
        var value: ?[]const u8 = null;
        if (std.mem.indexOfScalar(u8, key, '=')) |eq| {
            value = key[eq + 1 ..];
            key = key[0..eq];
        } else {
            if (i + 1 >= arg_count) {
                _ = c.dprintf(2, "missing option value\n");
                return 2;
            }
            i += 1;
            value = std.mem.span(argv[i]);
        }
        if (!setOption(&cfg, key, value.?)) {
            _ = c.dprintf(2, "unknown or invalid option\n");
            usage();
            return 2;
        }
    }
    if (c.geteuid() == 0) {
        _ = c.dprintf(2, "refusing to run as root\n");
        return 2;
    }
    const rootz = std.fmt.allocPrintSentinel(A, "{s}", .{cfg.root}, 0) catch return 1;
    defer A.free(rootz);
    const cgiz = std.fmt.allocPrintSentinel(A, "{s}", .{cfg.cgi_root}, 0) catch return 1;
    defer A.free(cgiz);
    const hostz = std.fmt.allocPrintSentinel(A, "{s}", .{cfg.host}, 0) catch return 1;
    defer A.free(hostz);
    var rb: [4096]u8 = undefined;
    var cb: [4096]u8 = undefined;
    if (c.realpath(rootz.ptr, &rb) == null or c.realpath(cgiz.ptr, &cb) == null) {
        _ = c.dprintf(2, "roots must exist\n");
        return 2;
    }
    const r = std.mem.span(@as([*:0]u8, @ptrCast(&rb)));
    const g = std.mem.span(@as([*:0]u8, @ptrCast(&cb)));
    if (std.mem.eql(u8, r, g) or (std.mem.startsWith(u8, g, r) and g.len > r.len and (std.mem.eql(u8, r, "/") or g[r.len] == '/')) or (std.mem.startsWith(u8, r, g) and r.len > g.len and (std.mem.eql(u8, g, "/") or r[g.len] == '/'))) {
        _ = c.dprintf(2, "document and CGI roots must be separate\n");
        return 2;
    }
    var bind_addr: c.struct_in_addr = undefined;
    if (c.inet_pton(c.AF_INET, hostz.ptr, &bind_addr) != 1) {
        _ = c.dprintf(2, "host must be a dotted IPv4 address\n");
        return 2;
    }
    _ = signal(c.SIGPIPE, 1);
    const server = c.socket(c.AF_INET, c.SOCK_STREAM, 0);
    if (server < 0) return 1;
    defer _ = c.close(server);
    _ = c.fcntl(server, c.F_SETFD, c.FD_CLOEXEC);
    var one: c_int = 1;
    _ = c.setsockopt(server, c.SOL_SOCKET, c.SO_REUSEADDR, &one, @sizeOf(c_int));
    var addr: c.struct_sockaddr_in = std.mem.zeroes(c.struct_sockaddr_in);
    addr.sin_family = c.AF_INET;
    addr.sin_port = std.mem.nativeToBig(u16, cfg.port);
    addr.sin_addr = bind_addr;
    if (c.bind(server, @ptrCast(&addr), @sizeOf(@TypeOf(addr))) != 0 or c.listen(server, 64) != 0) {
        c.perror("listen");
        return 1;
    }
    _ = c.dprintf(2, "cgid listening on %s:%d\n", hostz.ptr, @as(c_int, cfg.port));
    var active = std.atomic.Value(u32).init(0);
    while (true) {
        const fd = c.accept(server, null, null);
        if (fd < 0) continue;
        _ = c.fcntl(fd, c.F_SETFD, c.FD_CLOEXEC);
        if (active.load(.seq_cst) >= max_concurrent_connections) {
            fail(fd, "503 Service Unavailable");
            _ = c.close(fd);
            continue;
        }
        _ = active.fetchAdd(1, .seq_cst);
        const thread = std.Thread.spawn(.{}, connectionWorker, .{ fd, ServerContext{ .root = cfg.root, .cgi_root = cfg.cgi_root, .host = cfg.host, .port = cfg.port, .active = &active } }) catch {
            _ = active.fetchSub(1, .seq_cst);
            _ = c.close(fd);
            continue;
        };
        thread.detach();
    }
}
