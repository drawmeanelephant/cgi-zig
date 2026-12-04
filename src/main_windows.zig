const std = @import("std");
const windows = std.os.windows;
const ws2 = windows.ws2_32;

const A = std.heap.page_allocator;
const limit = 1024 * 1024;
const max_http_headers = 32;
const max_cgi_extra_headers = 16;
const max_concurrent_connections = 32;

const SOCKET = usize;
const invalid_socket: SOCKET = std.math.maxInt(usize);
const socket_error: c_int = -1;
const invalid_handle_value: usize = std.math.maxInt(usize);

const generic_read: u32 = 0x80000000;
const file_share_read: u32 = 0x00000001;
const open_existing: u32 = 3;
const file_attribute_directory: u32 = 0x00000010;
const file_attribute_normal: u32 = 0x00000080;
const file_attribute_reparse_point: u32 = 0x00000400;
const file_flag_open_reparse_point: u32 = 0x00200000;
const duplicate_same_access: u32 = 0x00000002;
const wait_object_0: u32 = 0;
const wait_timeout: u32 = 0x00000102;
const infinite: u32 = 0xffffffff;

const WSAData = extern struct {
    version: u16,
    high_version: u16,
    description: [257]u8,
    status: [129]u8,
    max_sockets: u16,
    max_udp_datagram: u16,
    vendor_info: ?[*]u8,
};

extern "ws2_32" fn WSAStartup(version_requested: u16, data: *WSAData) callconv(.winapi) c_int;
extern "ws2_32" fn WSACleanup() callconv(.winapi) c_int;
extern "ws2_32" fn socket(af: c_int, type_: c_int, protocol: c_int) callconv(.winapi) SOCKET;
extern "ws2_32" fn closesocket(s: SOCKET) callconv(.winapi) c_int;
extern "ws2_32" fn bind(s: SOCKET, name: *const ws2.sockaddr.in, namelen: c_int) callconv(.winapi) c_int;
extern "ws2_32" fn listen(s: SOCKET, backlog: c_int) callconv(.winapi) c_int;
extern "ws2_32" fn accept(s: SOCKET, addr: ?*ws2.sockaddr.in, addrlen: ?*c_int) callconv(.winapi) SOCKET;
extern "ws2_32" fn recv(s: SOCKET, buf: [*]u8, len: c_int, flags: c_int) callconv(.winapi) c_int;
extern "ws2_32" fn send(s: SOCKET, buf: [*]const u8, len: c_int, flags: c_int) callconv(.winapi) c_int;
extern "ws2_32" fn setsockopt(s: SOCKET, level: c_int, optname: c_int, optval: *const anyopaque, optlen: c_int) callconv(.winapi) c_int;
extern "ws2_32" fn getpeername(s: SOCKET, name: *ws2.sockaddr.in, namelen: *c_int) callconv(.winapi) c_int;

extern "kernel32" fn CreatePipe(read_pipe: *windows.HANDLE, write_pipe: *windows.HANDLE, attributes: ?*windows.SECURITY_ATTRIBUTES, size: u32) callconv(.winapi) windows.BOOL;
extern "kernel32" fn DuplicateHandle(source_process: windows.HANDLE, source: windows.HANDLE, target_process: windows.HANDLE, target: *windows.HANDLE, desired_access: u32, inherit_handle: windows.BOOL, options: u32) callconv(.winapi) windows.BOOL;
extern "kernel32" fn ReadFile(file: windows.HANDLE, buffer: [*]u8, bytes_to_read: u32, bytes_read: ?*u32, overlapped: ?*anyopaque) callconv(.winapi) windows.BOOL;
extern "kernel32" fn WriteFile(file: windows.HANDLE, buffer: [*]const u8, bytes_to_write: u32, bytes_written: ?*u32, overlapped: ?*anyopaque) callconv(.winapi) windows.BOOL;
extern "kernel32" fn WaitForSingleObject(handle: windows.HANDLE, milliseconds: u32) callconv(.winapi) u32;
extern "kernel32" fn TerminateProcess(process: windows.HANDLE, exit_code: u32) callconv(.winapi) windows.BOOL;
extern "kernel32" fn GetExitCodeProcess(process: windows.HANDLE, exit_code: *u32) callconv(.winapi) windows.BOOL;
extern "kernel32" fn GetFileAttributesW(path: [*:0]const u16) callconv(.winapi) u32;
extern "kernel32" fn GetFullPathNameW(path: [*:0]const u16, buffer_len: u32, buffer: [*]u16, file_part: ?*?[*]u16) callconv(.winapi) u32;
extern "kernel32" fn CreateFileW(path: [*:0]const u16, desired_access: u32, share_mode: u32, security_attributes: ?*windows.SECURITY_ATTRIBUTES, creation_disposition: u32, flags_and_attributes: u32, template_file: usize) callconv(.winapi) usize;

fn closeHandle(h: windows.HANDLE) void {
    windows.CloseHandle(h);
}

fn makeInheritable(h: windows.HANDLE) ?windows.HANDLE {
    var duplicate: windows.HANDLE = undefined;
    if (!DuplicateHandle(windows.current_process, h, windows.current_process, &duplicate, 0, windows.BOOL.TRUE, duplicate_same_access).toBool()) return null;
    closeHandle(h);
    return duplicate;
}

fn closeSocket(s: SOCKET) void {
    _ = closesocket(s);
}

fn sendAll(s: SOCKET, bytes: []const u8) bool {
    var off: usize = 0;
    while (off < bytes.len) {
        const chunk: c_int = @intCast(@min(bytes.len - off, std.math.maxInt(c_int)));
        const n = send(s, bytes.ptr + off, chunk, 0);
        if (n <= 0) return false;
        off += @intCast(n);
    }
    return true;
}

const Header = struct {
    key: []const u8,
    val: []const u8,
};

fn respondEx(s: SOCKET, code: []const u8, typ: []const u8, location: []const u8, cache_control: []const u8, extra_headers: []const Header, body: []const u8, head: bool) void {
    var hdr_buf: [32768]u8 = undefined;
    var len: usize = 0;
    const status_line = std.fmt.bufPrint(hdr_buf[len..], "HTTP/1.1 {s}\r\n", .{code}) catch return;
    len += status_line.len;
    if (typ.len > 0) {
        const part = std.fmt.bufPrint(hdr_buf[len..], "Content-Type: {s}\r\n", .{typ}) catch return;
        len += part.len;
    }
    if (location.len > 0) {
        const part = std.fmt.bufPrint(hdr_buf[len..], "Location: {s}\r\n", .{location}) catch return;
        len += part.len;
    }
    if (cache_control.len > 0) {
        const part = std.fmt.bufPrint(hdr_buf[len..], "Cache-Control: {s}\r\n", .{cache_control}) catch return;
        len += part.len;
    }
    for (extra_headers) |h| {
        const part = std.fmt.bufPrint(hdr_buf[len..], "{s}: {s}\r\n", .{ h.key, h.val }) catch return;
        len += part.len;
    }
    const tail = std.fmt.bufPrint(hdr_buf[len..], "Content-Length: {d}\r\nConnection: close\r\nX-Content-Type-Options: nosniff\r\n\r\n", .{body.len}) catch return;
    len += tail.len;
    _ = sendAll(s, hdr_buf[0..len]);
    if (!head) _ = sendAll(s, body);
}

fn respond(s: SOCKET, code: []const u8, typ: []const u8, body: []const u8, head: bool) void {
    respondEx(s, code, typ, "", "", &[_]Header{}, body, head);
}

fn fail(s: SOCKET, status: []const u8) void {
    respond(s, status, "text/plain", status, false);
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

fn utf16z(path: []const u8) ?[:0]u16 {
    return std.unicode.utf8ToUtf16LeAllocZ(A, path) catch null;
}

fn fileAttributes(path: []const u8) ?u32 {
    const wide = utf16z(path) orelse return null;
    defer A.free(wide);
    const attrs = GetFileAttributesW(wide.ptr);
    if (attrs == windows.INVALID_FILE_ATTRIBUTES) return null;
    return attrs;
}

fn joinWindowsPath(root: []const u8, rel: []const u8) ?[]u8 {
    const trimmed = std.mem.trimEnd(u8, root, "/\\");
    const separator = if (rel.len > 0 and (rel[0] == '/' or rel[0] == '\\')) "" else "\\";
    const out = std.fmt.allocPrint(A, "{s}{s}{s}", .{ trimmed, separator, rel }) catch return null;
    for (out) |*ch| {
        if (ch.* == '/') ch.* = '\\';
    }
    return out;
}

fn isReparsePath(path: []const u8) bool {
    const attrs = fileAttributes(path) orelse return true;
    return (attrs & file_attribute_reparse_point) != 0;
}

fn openBelow(root: []const u8, path: []const u8) usize {
    const full = joinWindowsPath(root, path) orelse return invalid_handle_value;
    defer A.free(full);
    const root_trimmed = std.mem.trimEnd(u8, root, "/\\");
    if (((fileAttributes(root_trimmed) orelse return invalid_handle_value) & file_attribute_directory) == 0) return invalid_handle_value;
    var idx: usize = root_trimmed.len;
    while (idx < full.len) : (idx += 1) {
        if (full[idx] != '\\') continue;
        const prefix = A.dupe(u8, full[0..idx]) catch return invalid_handle_value;
        defer A.free(prefix);
        if (isReparsePath(prefix)) return invalid_handle_value;
    }
    const attrs = fileAttributes(full) orelse return invalid_handle_value;
    if ((attrs & file_attribute_directory) != 0 or (attrs & file_attribute_reparse_point) != 0) return invalid_handle_value;
    const wide = utf16z(full) orelse return invalid_handle_value;
    defer A.free(wide);
    return CreateFileW(wide.ptr, generic_read, file_share_read, null, open_existing, file_attribute_normal | file_flag_open_reparse_point, 0);
}

fn readHandleFully(h: windows.HANDLE, buf: []u8) usize {
    var used: usize = 0;
    while (used < buf.len) {
        var n: u32 = 0;
        const want: u32 = @intCast(@min(buf.len - used, std.math.maxInt(u32)));
        if (!ReadFile(h, buf.ptr + used, want, &n, null).toBool() or n == 0) break;
        used += n;
    }
    return used;
}

fn mimeType(name: []const u8) []const u8 {
    if (std.mem.endsWith(u8, name, ".html")) return "text/html; charset=utf-8";
    if (std.mem.endsWith(u8, name, ".css")) return "text/css; charset=utf-8";
    if (std.mem.endsWith(u8, name, ".svg")) return "image/svg+xml";
    if (std.mem.endsWith(u8, name, ".js")) return "text/javascript; charset=utf-8";
    if (std.mem.endsWith(u8, name, ".txt")) return "text/plain; charset=utf-8";
    if (std.mem.endsWith(u8, name, ".json")) return "application/json; charset=utf-8";
    if (std.mem.endsWith(u8, name, ".ico")) return "image/x-icon";
    if (std.mem.endsWith(u8, name, ".png")) return "image/png";
    if (std.mem.endsWith(u8, name, ".jpg") or std.mem.endsWith(u8, name, ".jpeg")) return "image/jpeg";
    if (std.mem.endsWith(u8, name, ".gif")) return "image/gif";
    if (std.mem.endsWith(u8, name, ".webp")) return "image/webp";
    if (std.mem.endsWith(u8, name, ".xml")) return "application/xml; charset=utf-8";
    if (std.mem.endsWith(u8, name, ".pdf")) return "application/pdf";
    if (std.mem.endsWith(u8, name, ".wasm")) return "application/wasm";
    if (std.mem.endsWith(u8, name, ".woff")) return "font/woff";
    if (std.mem.endsWith(u8, name, ".woff2")) return "font/woff2";
    return "application/octet-stream";
}

fn serveStatic(s: SOCKET, root: []const u8, path: []const u8, head: bool) void {
    const name = if (std.mem.eql(u8, path, "/")) "/index.html" else path;
    const raw_file = openBelow(root, name);
    if (raw_file == invalid_handle_value or raw_file == 0) {
        fail(s, "404 Not Found");
        return;
    }
    const file: windows.HANDLE = @ptrFromInt(raw_file);
    defer closeHandle(file);
    const data = A.alloc(u8, limit + 1) catch return;
    defer A.free(data);
    const n = readHandleFully(file, data);
    if (n > limit) {
        fail(s, "413 Content Too Large");
        return;
    }
    respond(s, "200 OK", mimeType(name), data[0..n], head);
}

fn envPair(name: []const u8, value: []const u8) Header {
    return .{ .key = name, .val = value };
}

fn httpEnvName(name: []const u8) []u8 {
    const out = A.alloc(u8, 5 + name.len) catch unreachable;
    @memcpy(out[0..5], "HTTP_");
    for (name, 0..) |ch, idx| {
        out[5 + idx] = if (ch == '-') '_' else std.ascii.toUpper(ch);
    }
    return out;
}

const CgiHeaderEnd = struct {
    pos: usize,
    len: usize,
};

fn cgiHeaderEnd(output: []const u8) ?CgiHeaderEnd {
    // Windows text-mode output can expand a CGI program's explicit CRLF to CR-CR-LF.
    if (std.mem.indexOf(u8, output, "\r\r\n\r\r\n")) |p| return .{ .pos = p, .len = 6 };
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
    fd: usize,
    script_rel: []u8,
    path_info: []const u8,
};

fn endsWithIgnoreCase(text: []const u8, suffix: []const u8) bool {
    return text.len >= suffix.len and std.ascii.eqlIgnoreCase(text[text.len - suffix.len ..], suffix);
}

fn executableScript(rel: []const u8) bool {
    return endsWithIgnoreCase(rel, ".pl") or endsWithIgnoreCase(rel, ".exe") or endsWithIgnoreCase(rel, ".bat") or endsWithIgnoreCase(rel, ".cmd");
}

fn resolveCgi(root: []const u8, rel: []const u8) ?CgiTarget {
    if (rel.len == 0 or rel[0] == '/') return null;
    var cut = rel.len;
    while (cut > 0) {
        while (cut > 0 and rel[cut - 1] == '/') cut -= 1;
        if (cut == 0) return null;
        const candidate = rel[0..cut];
        const script = openBelow(root, candidate);
        if (script != invalid_handle_value and script != 0) {
            const owned = A.dupe(u8, candidate) catch {
                closeHandle(@ptrFromInt(script));
                return null;
            };
            return .{ .fd = script, .script_rel = owned, .path_info = if (cut < rel.len) rel[cut..] else "" };
        }
        cut = std.mem.lastIndexOfScalar(u8, rel[0..cut], '/') orelse return null;
    }
    return null;
}

fn scriptCommand(scriptpath: []const u8, rel: []const u8) ?[]u8 {
    if (endsWithIgnoreCase(rel, ".pl")) {
        return std.fmt.allocPrint(A, "perl.exe \"{s}\"", .{scriptpath}) catch null;
    }
    if (endsWithIgnoreCase(rel, ".bat") or endsWithIgnoreCase(rel, ".cmd")) {
        return std.fmt.allocPrint(A, "cmd.exe /c \"{s}\"", .{scriptpath}) catch null;
    }
    return std.fmt.allocPrint(A, "\"{s}\"", .{scriptpath}) catch null;
}

const PipeReader = struct {
    handle: windows.HANDLE,
    output: []u8,
    len: usize = 0,
    overflow: bool = false,
    discard: bool,
};

fn pipeReaderMain(reader: *PipeReader) void {
    var scratch: [8192]u8 = undefined;
    while (true) {
        var n: u32 = 0;
        if (!ReadFile(reader.handle, &scratch, scratch.len, &n, null).toBool() or n == 0) break;
        if (!reader.discard) {
            const remaining = reader.output.len - reader.len;
            const copy_len = @min(remaining, @as(usize, n));
            @memcpy(reader.output[reader.len .. reader.len + copy_len], scratch[0..copy_len]);
            reader.len += copy_len;
            if (copy_len < n) reader.overflow = true;
        }
    }
    closeHandle(reader.handle);
}

const PipeWriter = struct {
    handle: windows.HANDLE,
    input: []const u8,
};

fn pipeWriterMain(writer: *PipeWriter) void {
    var off: usize = 0;
    while (off < writer.input.len) {
        var n: u32 = 0;
        const want: u32 = @intCast(@min(writer.input.len - off, std.math.maxInt(u32)));
        if (!WriteFile(writer.handle, writer.input.ptr + off, want, &n, null).toBool() or n == 0) break;
        off += n;
    }
    closeHandle(writer.handle);
}

fn appendEnvEntry(buf: []u16, len: *usize, key: []const u8, value: []const u8) bool {
    if (len.* + key.len + value.len + 2 >= buf.len) return false;
    for (key) |ch| {
        buf[len.*] = if (ch < 128) ch else '?';
        len.* += 1;
    }
    buf[len.*] = '=';
    len.* += 1;
    for (value) |ch| {
        buf[len.*] = if (ch < 128) ch else '?';
        len.* += 1;
    }
    buf[len.*] = 0;
    len.* += 1;
    return true;
}

const EnvironmentBlock = struct {
    allocation: []u16,
    len: usize,
};

fn buildEnvironment(vars: []const Header) ?EnvironmentBlock {
    const buf = A.alloc(u16, 32768) catch return null;
    var len: usize = 0;
    for (vars) |v| {
        if (!appendEnvEntry(buf, &len, v.key, v.val)) {
            A.free(buf);
            return null;
        }
    }
    buf[len] = 0;
    len += 1;
    return .{ .allocation = buf, .len = len };
}

fn cgi(s: SOCKET, root: []const u8, document_root: []const u8, path: []const u8, query: []const u8, method: []const u8, body: []const u8, content_type: []const u8, http_headers: []const Header, host: []const u8, remote_addr: []const u8, port: u16, head: bool) void {
    const rel = path["/cgi-bin/".len..];
    const target = resolveCgi(root, rel) orelse {
        fail(s, "404 Not Found");
        return;
    };
    defer A.free(target.script_rel);
    defer closeHandle(@ptrFromInt(target.fd));
    if (!executableScript(target.script_rel)) {
        fail(s, "403 Forbidden");
        return;
    }
    const scriptpath = joinWindowsPath(root, target.script_rel) orelse return;
    defer A.free(scriptpath);
    const command = scriptCommand(scriptpath, target.script_rel) orelse return;
    defer A.free(command);
    const script_name = std.fmt.allocPrint(A, "/cgi-bin/{s}", .{target.script_rel}) catch return;
    defer A.free(script_name);
    const path_translated = if (target.path_info.len > 0)
        joinWindowsPath(document_root, target.path_info) orelse return
    else
        A.dupe(u8, "") catch return;
    defer A.free(path_translated);
    const portstr = std.fmt.allocPrint(A, "{d}", .{port}) catch return;
    defer A.free(portstr);
    const lenstr = std.fmt.allocPrint(A, "{d}", .{body.len}) catch return;
    defer A.free(lenstr);

    var vars_buf: [14 + max_http_headers]Header = undefined;
    var count: usize = 0;
    const base_vars = [_]Header{
        envPair("CONTENT_LENGTH", lenstr),
        envPair("CONTENT_TYPE", content_type),
        envPair("GATEWAY_INTERFACE", "CGI/1.1"),
        envPair("PATH", "C:\\Windows\\System32;C:\\Windows;C:\\Strawberry\\perl\\bin"),
        envPair("PATH_INFO", target.path_info),
        envPair("PATH_TRANSLATED", path_translated),
        envPair("QUERY_STRING", query),
        envPair("REMOTE_ADDR", remote_addr),
        envPair("REQUEST_METHOD", method),
        envPair("SCRIPT_NAME", script_name),
        envPair("SERVER_NAME", host),
        envPair("SERVER_PORT", portstr),
        envPair("SERVER_PROTOCOL", "HTTP/1.1"),
        envPair("SERVER_SOFTWARE", "cgi.zig/0.1"),
    };
    for (base_vars) |v| {
        vars_buf[count] = v;
        count += 1;
    }
    var allocated_names: [max_http_headers][]u8 = undefined;
    var allocated_count: usize = 0;
    for (http_headers) |h| {
        if (count >= vars_buf.len or allocated_count >= allocated_names.len) break;
        const key = httpEnvName(h.key);
        allocated_names[allocated_count] = key;
        allocated_count += 1;
        vars_buf[count] = .{ .key = key, .val = h.val };
        count += 1;
    }
    defer for (allocated_names[0..allocated_count]) |key| A.free(key);
    std.mem.sort(Header, vars_buf[0..count], {}, struct {
        fn lessThan(_: void, a: Header, b: Header) bool {
            return std.mem.lessThan(u8, a.key, b.key);
        }
    }.lessThan);
    const envblock = buildEnvironment(vars_buf[0..count]) orelse {
        fail(s, "500 Internal Server Error");
        return;
    };
    defer A.free(envblock.allocation);

    var in_read: windows.HANDLE = undefined;
    var in_write: windows.HANDLE = undefined;
    var out_read: windows.HANDLE = undefined;
    var out_write: windows.HANDLE = undefined;
    var err_read: windows.HANDLE = undefined;
    var err_write: windows.HANDLE = undefined;
    if (!CreatePipe(&in_read, &in_write, null, 0).toBool()) {
        fail(s, "500 Internal Server Error");
        return;
    }
    if (!CreatePipe(&out_read, &out_write, null, 0).toBool()) {
        closeHandle(in_read);
        closeHandle(in_write);
        fail(s, "500 Internal Server Error");
        return;
    }
    if (!CreatePipe(&err_read, &err_write, null, 0).toBool()) {
        closeHandle(in_read);
        closeHandle(in_write);
        closeHandle(out_read);
        closeHandle(out_write);
        fail(s, "500 Internal Server Error");
        return;
    }
    in_read = makeInheritable(in_read) orelse {
        closeHandle(in_read);
        closeHandle(in_write);
        closeHandle(out_read);
        closeHandle(out_write);
        closeHandle(err_read);
        closeHandle(err_write);
        fail(s, "500 Internal Server Error");
        return;
    };
    out_write = makeInheritable(out_write) orelse {
        closeHandle(in_read);
        closeHandle(in_write);
        closeHandle(out_read);
        closeHandle(out_write);
        closeHandle(err_read);
        closeHandle(err_write);
        fail(s, "500 Internal Server Error");
        return;
    };
    err_write = makeInheritable(err_write) orelse {
        closeHandle(in_read);
        closeHandle(in_write);
        closeHandle(out_read);
        closeHandle(out_write);
        closeHandle(err_read);
        closeHandle(err_write);
        fail(s, "500 Internal Server Error");
        return;
    };

    var startup = std.mem.zeroes(windows.STARTUPINFOW);
    startup.cb = @sizeOf(windows.STARTUPINFOW);
    startup.dwFlags = windows.STARTF_USESTDHANDLES;
    startup.hStdInput = in_read;
    startup.hStdOutput = out_write;
    startup.hStdError = err_write;
    var process_info: windows.PROCESS.INFORMATION = undefined;
    const command_w = utf16z(command) orelse {
        closeHandle(in_read);
        closeHandle(in_write);
        closeHandle(out_read);
        closeHandle(out_write);
        closeHandle(err_read);
        closeHandle(err_write);
        fail(s, "500 Internal Server Error");
        return;
    };
    defer A.free(command_w);
    const flags = windows.CreateProcessFlags{ .create_no_window = true, .create_unicode_environment = true };
    const spawned = windows.kernel32.CreateProcessW(null, command_w.ptr, null, null, windows.BOOL.TRUE, flags, @ptrCast(envblock.allocation.ptr), null, &startup, &process_info);
    closeHandle(in_read);
    closeHandle(out_write);
    closeHandle(err_write);
    if (!spawned.toBool()) {
        closeHandle(in_write);
        closeHandle(out_read);
        closeHandle(err_read);
        fail(s, "502 Bad Gateway");
        return;
    }

    const output = A.alloc(u8, limit + 1) catch unreachable;
    defer A.free(output);
    var out_reader = PipeReader{ .handle = out_read, .output = output, .discard = false };
    var err_sink = PipeReader{ .handle = err_read, .output = output, .discard = true };
    var writer = PipeWriter{ .handle = in_write, .input = body };
    const out_thread = std.Thread.spawn(.{}, pipeReaderMain, .{&out_reader}) catch unreachable;
    const err_thread = std.Thread.spawn(.{}, pipeReaderMain, .{&err_sink}) catch unreachable;
    const in_thread = std.Thread.spawn(.{}, pipeWriterMain, .{&writer}) catch unreachable;

    var bad = false;
    const wait_result = WaitForSingleObject(process_info.hProcess, 5000);
    if (wait_result != wait_object_0) {
        bad = true;
        _ = TerminateProcess(process_info.hProcess, 1);
        _ = WaitForSingleObject(process_info.hProcess, infinite);
    }
    var exit_code: u32 = 1;
    if (!GetExitCodeProcess(process_info.hProcess, &exit_code).toBool() or exit_code != 0) bad = true;
    closeHandle(process_info.hThread);
    closeHandle(process_info.hProcess);
    out_thread.join();
    err_thread.join();
    in_thread.join();
    if (out_reader.overflow) bad = true;
    if (bad) {
        fail(s, "502 Bad Gateway");
        return;
    }

    const used = out_reader.len;
    const header_end = cgiHeaderEnd(output[0..used]) orelse {
        fail(s, "502 Bad Gateway");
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
            fail(s, "502 Bad Gateway");
            return;
        };
        const key = line[0..colon];
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (!validHeaderName(key) or value.len > 1024) {
            fail(s, "502 Bad Gateway");
            return;
        }
        for (value) |ch| if (ch < 32 or ch == 127) {
            fail(s, "502 Bad Gateway");
            return;
        };
        if (std.ascii.eqlIgnoreCase(key, "Content-Type")) {
            typ = value;
        } else if (std.ascii.eqlIgnoreCase(key, "Status")) {
            if (value.len < 5 or !std.ascii.isDigit(value[0]) or !std.ascii.isDigit(value[1]) or !std.ascii.isDigit(value[2]) or value[3] != ' ' or value[0] < '2' or value[0] > '5') {
                fail(s, "502 Bad Gateway");
                return;
            }
            code = value;
            has_status = true;
        } else if (std.ascii.eqlIgnoreCase(key, "Location")) {
            if (value.len == 0) {
                fail(s, "502 Bad Gateway");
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
        fail(s, "502 Bad Gateway");
        return;
    }
    if (location.len > 0 and !has_status) code = "302 Found";
    respondEx(s, code, typ, location, cache_control, extra_headers[0..extra_count], output[header_end.pos + header_end.len .. used], head);
}

fn handle(s: SOCKET, root: []const u8, cgiroot: []const u8, host: []const u8, remote_addr: []const u8, port: u16) void {
    const buf = A.alloc(u8, limit + 16384) catch return;
    defer A.free(buf);
    var n: usize = 0;
    var end: ?usize = null;
    while (n < 16384) {
        const k = recv(s, buf.ptr + n, @intCast(16384 - n), 0);
        if (k <= 0) return;
        n += @intCast(k);
        if (std.mem.indexOf(u8, buf[0..n], "\r\n\r\n")) |p| {
            end = p + 4;
            break;
        }
    }
    const e = end orelse {
        fail(s, "431 Request Header Fields Too Large");
        return;
    };
    var lines = std.mem.splitSequence(u8, buf[0 .. e - 4], "\r\n");
    const first = lines.next() orelse return;
    var req = std.mem.splitScalar(u8, first, ' ');
    const method = req.next() orelse return;
    const target = req.next() orelse return;
    const version = req.next() orelse return;
    if (req.next() != null or !std.mem.eql(u8, version, "HTTP/1.1")) {
        fail(s, "400 Bad Request");
        return;
    }
    const head = std.mem.eql(u8, method, "HEAD");
    if (!head and !std.mem.eql(u8, method, "GET") and !std.mem.eql(u8, method, "POST")) {
        fail(s, "405 Method Not Allowed");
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
            fail(s, "400 Bad Request");
            return;
        };
        const key = line[0..colon];
        const val = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (key.len == 0) {
            fail(s, "400 Bad Request");
            return;
        }
        for (key) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-') {
            fail(s, "400 Bad Request");
            return;
        };
        for (val) |ch| if ((ch < 32 and ch != '\t') or ch == 127) {
            fail(s, "400 Bad Request");
            return;
        };
        if (std.ascii.eqlIgnoreCase(key, "Content-Type")) content_type = val;
        if (std.ascii.eqlIgnoreCase(key, "Host")) {
            if (has_host or val.len == 0) {
                fail(s, "400 Bad Request");
                return;
            }
            has_host = true;
        }
        if (std.ascii.eqlIgnoreCase(key, "Transfer-Encoding")) {
            fail(s, "400 Bad Request");
            return;
        }
        if (std.ascii.eqlIgnoreCase(key, "Content-Length")) {
            if (has_length or val.len == 0) {
                fail(s, "400 Bad Request");
                return;
            }
            for (val) |ch| if (!std.ascii.isDigit(ch)) {
                fail(s, "400 Bad Request");
                return;
            };
            content_length = std.fmt.parseInt(usize, val, 10) catch {
                fail(s, "400 Bad Request");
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
        fail(s, "400 Bad Request");
        return;
    }
    if (content_length > limit) {
        fail(s, "413 Content Too Large");
        return;
    }
    if (std.mem.eql(u8, method, "POST") and !has_length) {
        fail(s, "411 Length Required");
        return;
    }
    const q = std.mem.indexOfScalar(u8, target, '?') orelse target.len;
    const query = if (q < target.len) target[q + 1 ..] else "";
    for (query) |ch| if (ch < 32 or ch == 127) {
        fail(s, "400 Bad Request");
        return;
    };
    const path = safePath(target[0..q]) orelse {
        fail(s, "400 Bad Request");
        return;
    };
    defer A.free(path.ptr[0..target[0..q].len]);
    if (std.mem.startsWith(u8, path, "/cgi-bin/")) {
        while (n - e < content_length) {
            const k = recv(s, buf.ptr + n, @intCast(content_length - (n - e)), 0);
            if (k <= 0) {
                fail(s, "400 Bad Request");
                return;
            }
            n += @intCast(k);
        }
        cgi(s, cgiroot, root, path, query, method, buf[e .. e + content_length], content_type, http_headers[0..http_header_count], host, remote_addr, port, head);
        return;
    }
    if (std.mem.eql(u8, method, "POST")) {
        fail(s, "405 Method Not Allowed");
        return;
    }
    serveStatic(s, root, path, head);
}

const Config = struct {
    host: []const u8 = "127.0.0.1",
    root: []const u8 = "examples/www",
    cgi_root: []const u8 = "examples/cgi-bin",
    port: u16 = 8080,
};

fn usage() void {
    std.debug.print("usage: cgid [--config FILE] [--host IPv4] [--root DIR] [--cgi-root DIR] [--port PORT] [--foreground]\n", .{});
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

fn readSmallFile(path: []const u8, max_size: usize) ?[]u8 {
    const attrs = fileAttributes(path) orelse return null;
    if ((attrs & file_attribute_directory) != 0 or (attrs & file_attribute_reparse_point) != 0) return null;
    const wide = utf16z(path) orelse return null;
    defer A.free(wide);
    const raw = CreateFileW(wide.ptr, generic_read, file_share_read, null, open_existing, file_attribute_normal | file_flag_open_reparse_point, 0);
    if (raw == invalid_handle_value or raw == 0) return null;
    const file: windows.HANDLE = @ptrFromInt(raw);
    defer closeHandle(file);
    const data = A.alloc(u8, max_size + 1) catch return null;
    defer A.free(data);
    const used = readHandleFully(file, data);
    if (used > max_size) return null;
    return A.dupe(u8, data[0..used]) catch null;
}

fn loadConfigFile(path: []const u8, cfg: *Config) bool {
    const data = readSmallFile(path, 16384) orelse return false;
    defer A.free(data);
    var lines = std.mem.splitScalar(u8, data, '\n');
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

const ServerContext = struct {
    root: []const u8,
    cgi_root: []const u8,
    host: []const u8,
    port: u16,
    active: *std.atomic.Value(u32),
};

fn peerAddress(s: SOCKET) ?[]u8 {
    var peer = std.mem.zeroes(ws2.sockaddr.in);
    var len: c_int = @sizeOf(ws2.sockaddr.in);
    if (getpeername(s, &peer, &len) != 0) return null;
    const octets: [4]u8 = @bitCast(peer.addr);
    return std.fmt.allocPrint(A, "{d}.{d}.{d}.{d}", .{ octets[0], octets[1], octets[2], octets[3] }) catch null;
}

fn connectionWorker(s: SOCKET, ctx: ServerContext) void {
    defer _ = ctx.active.fetchSub(1, .seq_cst);
    defer closeSocket(s);
    const remote_addr = peerAddress(s) orelse (A.dupe(u8, "127.0.0.1") catch return);
    defer A.free(remote_addr);
    var timeout: u32 = 5000;
    _ = setsockopt(s, ws2.SOL.SOCKET, ws2.SO.RCVTIMEO, &timeout, @sizeOf(u32));
    _ = setsockopt(s, ws2.SOL.SOCKET, ws2.SO.SNDTIMEO, &timeout, @sizeOf(u32));
    handle(s, ctx.root, ctx.cgi_root, ctx.host, remote_addr, ctx.port);
}

fn parseIPv4(text: []const u8) ?u32 {
    var octets: [4]u8 = undefined;
    var parts = std.mem.splitScalar(u8, text, '.');
    var i: usize = 0;
    while (parts.next()) |part| {
        if (i >= 4 or part.len == 0 or part.len > 3) return null;
        for (part) |ch| if (!std.ascii.isDigit(ch)) return null;
        const value = std.fmt.parseInt(u16, part, 10) catch return null;
        if (value > 255) return null;
        octets[i] = @intCast(value);
        i += 1;
    }
    if (i != 4) return null;
    return @bitCast(octets);
}

fn normalizeFullPath(path: []const u8) ?[]u8 {
    const wide = utf16z(path) orelse return null;
    defer A.free(wide);
    var wide_buf: [4096]u16 = undefined;
    const len = GetFullPathNameW(wide.ptr, wide_buf.len, &wide_buf, null);
    if (len == 0 or len >= wide_buf.len) return null;
    const utf8 = std.unicode.utf16LeToUtf8Alloc(A, wide_buf[0..len]) catch return null;
    for (utf8) |*ch| {
        if (ch.* == '/') ch.* = '\\';
        ch.* = std.ascii.toLower(ch.*);
    }
    const trimmed_len = if (utf8.len > 3 and (utf8[utf8.len - 1] == '\\')) utf8.len - 1 else utf8.len;
    return utf8[0..trimmed_len];
}

fn rootsSeparate(root: []const u8, cgiroot: []const u8) bool {
    if (std.mem.eql(u8, root, cgiroot)) return false;
    if (std.mem.startsWith(u8, cgiroot, root) and cgiroot.len > root.len and cgiroot[root.len] == '\\') return false;
    if (std.mem.startsWith(u8, root, cgiroot) and root.len > cgiroot.len and root[cgiroot.len] == '\\') return false;
    return true;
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
            std.debug.print("invalid or unreadable config file\n", .{});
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
            std.debug.print("cgid 0.2\n", .{});
            return 0;
        }
        if (std.mem.eql(u8, arg, "--foreground")) continue;
        if (std.mem.eql(u8, arg, "--config")) {
            if (i + 1 >= arg_count) {
                std.debug.print("missing option value\n", .{});
                return 2;
            }
            i += 1;
            continue;
        }
        if (std.mem.startsWith(u8, arg, "--config=")) continue;
        if (!std.mem.startsWith(u8, arg, "--")) {
            std.debug.print("unknown argument\n", .{});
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
                std.debug.print("missing option value\n", .{});
                return 2;
            }
            i += 1;
            value = std.mem.span(argv[i]);
        }
        if (!setOption(&cfg, key, value.?)) {
            std.debug.print("unknown or invalid option\n", .{});
            usage();
            return 2;
        }
    }

    const canonical_root = normalizeFullPath(cfg.root) orelse {
        std.debug.print("document root must exist\n", .{});
        return 2;
    };
    const canonical_cgi = normalizeFullPath(cfg.cgi_root) orelse {
        std.debug.print("CGI root must exist\n", .{});
        return 2;
    };
    if (((fileAttributes(canonical_root) orelse 0) & file_attribute_directory) == 0 or ((fileAttributes(canonical_cgi) orelse 0) & file_attribute_directory) == 0) {
        std.debug.print("roots must exist\n", .{});
        return 2;
    }
    if (!rootsSeparate(canonical_root, canonical_cgi)) {
        std.debug.print("document and CGI roots must be separate\n", .{});
        return 2;
    }
    cfg.root = canonical_root;
    cfg.cgi_root = canonical_cgi;

    const bind_addr = parseIPv4(cfg.host) orelse {
        std.debug.print("host must be a dotted IPv4 address\n", .{});
        return 2;
    };
    var wsa: WSAData = undefined;
    if (WSAStartup(0x0202, &wsa) != 0) return 1;
    defer _ = WSACleanup();
    const server = socket(ws2.AF.INET, ws2.SOCK.STREAM, ws2.IPPROTO.TCP);
    if (server == invalid_socket) return 1;
    defer closeSocket(server);
    var one: c_int = 1;
    _ = setsockopt(server, ws2.SOL.SOCKET, ws2.SO.REUSEADDR, &one, @sizeOf(c_int));
    var addr = std.mem.zeroes(ws2.sockaddr.in);
    addr.family = ws2.AF.INET;
    addr.port = std.mem.nativeToBig(u16, cfg.port);
    addr.addr = bind_addr;
    if (bind(server, &addr, @sizeOf(ws2.sockaddr.in)) != 0 or listen(server, 64) != 0) {
        std.debug.print("listen failed\n", .{});
        return 1;
    }
    std.debug.print("cgid listening on {s}:{d}\n", .{ cfg.host, cfg.port });
    var active = std.atomic.Value(u32).init(0);
    while (true) {
        const client = accept(server, null, null);
        if (client == invalid_socket) continue;
        if (active.load(.seq_cst) >= max_concurrent_connections) {
            fail(client, "503 Service Unavailable");
            closeSocket(client);
            continue;
        }
        _ = active.fetchAdd(1, .seq_cst);
        const thread = std.Thread.spawn(.{}, connectionWorker, .{ client, ServerContext{ .root = cfg.root, .cgi_root = cfg.cgi_root, .host = cfg.host, .port = cfg.port, .active = &active } }) catch {
            _ = active.fetchSub(1, .seq_cst);
            closeSocket(client);
            continue;
        };
        thread.detach();
    }
}
