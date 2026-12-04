#define UNICODE
#define _UNICODE
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shellapi.h>
#include <shlobj.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define TRAY_MESSAGE (WM_APP + 1)
#define TIMER_ID 1
#define ID_STATUS 100
#define ID_PATHS 101
#define ID_START_STOP 102
#define ID_RESTART 103
#define ID_OPEN_SITE 104
#define ID_OPEN_DEMO 105
#define ID_COPY_URL 106
#define ID_CHOOSE_ROOT 107
#define ID_CHOOSE_CGI_ROOT 108
#define ID_PORT_BASE 120
#define ID_AUTOSTART 130
#define ID_OPEN_BROWSER 131
#define ID_OPEN_LOG 132
#define ID_RESET_ROOTS 133
#define ID_QUIT 134
#define PATH_CAP 1024

static const wchar_t *window_class = L"cgi-zig-tray-window";
static const wchar_t *registry_key = L"Software\\cgi-zig";
static HWND tray_window;
static HANDLE server_process;
static HANDLE server_thread;
static int server_running;
static int server_stopping;
static int pending_restart;
static DWORD server_exit_code;
static wchar_t server_path[PATH_CAP];
static wchar_t document_root[PATH_CAP];
static wchar_t cgi_root[PATH_CAP];
static wchar_t examples_dir[PATH_CAP];
static wchar_t log_path[PATH_CAP];
static DWORD server_port = 8080;
static DWORD auto_start = 1;
static DWORD open_browser_on_start;
static NOTIFYICONDATAW notify_data;
static UINT taskbar_created_message;

static void copy_wide(wchar_t *dest, size_t cap, const wchar_t *src) {
    wcsncpy(dest, src, cap - 1);
    dest[cap - 1] = 0;
}

static int directory_exists(const wchar_t *path) {
    DWORD attrs = GetFileAttributesW(path);
    return attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0;
}

static int file_exists(const wchar_t *path) {
    DWORD attrs = GetFileAttributesW(path);
    return attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

static void executable_dir(wchar_t *out, size_t cap) {
    GetModuleFileNameW(NULL, out, (DWORD)cap);
    wchar_t *slash = wcsrchr(out, L'\\');
    if (slash) *slash = 0;
}

static void join_path(wchar_t *out, size_t cap, const wchar_t *left, const wchar_t *right) {
    _snwprintf(out, cap, L"%s\\%s", left, right);
    out[cap - 1] = 0;
}

static void parent_dir(wchar_t *path) {
    wchar_t *slash = wcsrchr(path, L'\\');
    if (slash) *slash = 0;
}

static void read_registry_string(const wchar_t *name, wchar_t *out, size_t cap) {
    HKEY key;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, registry_key, 0, KEY_READ, &key) != ERROR_SUCCESS) return;
    DWORD type = 0;
    DWORD size = (DWORD)(cap * sizeof(wchar_t));
    if (RegQueryValueExW(key, name, NULL, &type, (BYTE *)out, &size) != ERROR_SUCCESS || type != REG_SZ) out[0] = 0;
    RegCloseKey(key);
}

static void write_registry_string(const wchar_t *name, const wchar_t *value) {
    HKEY key;
    if (RegCreateKeyExW(HKEY_CURRENT_USER, registry_key, 0, NULL, 0, KEY_WRITE, NULL, &key, NULL) != ERROR_SUCCESS) return;
    RegSetValueExW(key, name, 0, REG_SZ, (const BYTE *)value, (DWORD)((wcslen(value) + 1) * sizeof(wchar_t)));
    RegCloseKey(key);
}

static DWORD read_registry_dword(const wchar_t *name, DWORD fallback) {
    HKEY key;
    DWORD value = fallback;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, registry_key, 0, KEY_READ, &key) != ERROR_SUCCESS) return fallback;
    DWORD type = 0;
    DWORD size = sizeof(value);
    if (RegQueryValueExW(key, name, NULL, &type, (BYTE *)&value, &size) != ERROR_SUCCESS || type != REG_DWORD) value = fallback;
    RegCloseKey(key);
    return value;
}

static void write_registry_dword(const wchar_t *name, DWORD value) {
    HKEY key;
    if (RegCreateKeyExW(HKEY_CURRENT_USER, registry_key, 0, NULL, 0, KEY_WRITE, NULL, &key, NULL) != ERROR_SUCCESS) return;
    RegSetValueExW(key, name, 0, REG_DWORD, (const BYTE *)&value, sizeof(value));
    RegCloseKey(key);
}

static int read_environment_path(const wchar_t *name, wchar_t *out, size_t cap) {
    DWORD len = GetEnvironmentVariableW(name, out, (DWORD)cap);
    return len > 0 && len < cap;
}

static void make_log_path(void) {
    wchar_t base[PATH_CAP] = L"";
    if (!read_environment_path(L"LOCALAPPDATA", base, PATH_CAP)) {
        GetTempPathW(PATH_CAP, base);
    }
    wchar_t dir[PATH_CAP];
    join_path(dir, PATH_CAP, base, L"cgi-zig");
    CreateDirectoryW(dir, NULL);
    join_path(log_path, PATH_CAP, dir, L"cgid.log");
}

static void load_settings(void) {
    wchar_t exe_dir[PATH_CAP];
    executable_dir(exe_dir, PATH_CAP);
    wchar_t bundled[PATH_CAP];
    join_path(bundled, PATH_CAP, exe_dir, L"examples");
    if (directory_exists(bundled)) {
        copy_wide(examples_dir, PATH_CAP, bundled);
    } else {
        wchar_t repo[PATH_CAP];
        copy_wide(repo, PATH_CAP, exe_dir);
        parent_dir(repo);
        parent_dir(repo);
        join_path(examples_dir, PATH_CAP, repo, L"examples");
    }

    document_root[0] = 0;
    cgi_root[0] = 0;
    read_registry_string(L"documentRoot", document_root, PATH_CAP);
    read_registry_string(L"cgiRoot", cgi_root, PATH_CAP);
    server_port = read_registry_dword(L"port", 8080);
    auto_start = read_registry_dword(L"autoStart", 1);
    open_browser_on_start = read_registry_dword(L"openBrowserOnStart", 0);

    if (!read_environment_path(L"CGI_ZIG_DOCUMENT_ROOT", document_root, PATH_CAP) || document_root[0] == 0) {
        if (document_root[0] == 0) join_path(document_root, PATH_CAP, examples_dir, L"www");
    }
    if (!read_environment_path(L"CGI_ZIG_CGI_ROOT", cgi_root, PATH_CAP) || cgi_root[0] == 0) {
        if (cgi_root[0] == 0) join_path(cgi_root, PATH_CAP, examples_dir, L"cgi-bin");
    }
    wchar_t port_text[32];
    if (read_environment_path(L"CGI_ZIG_PORT", port_text, 32)) {
        DWORD value = (DWORD)_wtoi(port_text);
        if (value > 0 && value < 65536) server_port = value;
    }
    if (!read_environment_path(L"CGID_PATH", server_path, PATH_CAP) || server_path[0] == 0) {
        join_path(server_path, PATH_CAP, exe_dir, L"cgid.exe");
    }
}

static void server_url(wchar_t *out, size_t cap) {
    _snwprintf(out, cap, L"http://127.0.0.1:%lu/", (unsigned long)server_port);
    out[cap - 1] = 0;
}

static HICON create_icon(void) {
    wchar_t icon_path[PATH_CAP];
    wchar_t exe_dir[PATH_CAP];
    executable_dir(exe_dir, PATH_CAP);
    join_path(icon_path, PATH_CAP, exe_dir, L"cgi-zig.ico");
    if (file_exists(icon_path)) {
        HICON loaded = (HICON)LoadImageW(NULL, icon_path, IMAGE_ICON, 0, 0, LR_LOADFROMFILE | LR_DEFAULTSIZE);
        if (loaded) return loaded;
    }

    HDC screen = GetDC(NULL);
    HDC dc = CreateCompatibleDC(screen);
    HBITMAP color = CreateCompatibleBitmap(screen, 32, 32);
    HBITMAP mask = CreateBitmap(32, 32, 1, 1, NULL);
    HBITMAP old = (HBITMAP)SelectObject(dc, color);
    HBRUSH brush = CreateSolidBrush(RGB(31, 78, 121));
    RECT rect = {0, 0, 32, 32};
    FillRect(dc, &rect, brush);
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, RGB(255, 255, 255));
    HFONT font = CreateFontW(15, 0, 0, 0, FW_BOLD, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Arial");
    HFONT old_font = (HFONT)SelectObject(dc, font);
    TextOutW(dc, 3, 8, L"CG", 2);
    SelectObject(dc, old_font);
    DeleteObject(font);
    DeleteObject(brush);
    SelectObject(dc, old);
    DeleteDC(dc);
    ReleaseDC(NULL, screen);
    ICONINFO info;
    info.fIcon = TRUE;
    info.xHotspot = 0;
    info.yHotspot = 0;
    info.hbmMask = mask;
    info.hbmColor = color;
    HICON icon = CreateIconIndirect(&info);
    DeleteObject(color);
    DeleteObject(mask);
    if (icon) return icon;
    return LoadIconW(NULL, IDI_APPLICATION);
}

static void update_tip(void) {
    if (server_running) {
        _snwprintf(notify_data.szTip, sizeof(notify_data.szTip) / sizeof(notify_data.szTip[0]), L"cgi.zig running at http://127.0.0.1:%lu/", (unsigned long)server_port);
    } else if (server_stopping) {
        copy_wide(notify_data.szTip, sizeof(notify_data.szTip) / sizeof(notify_data.szTip[0]), L"cgi.zig server stopping");
    } else {
        copy_wide(notify_data.szTip, sizeof(notify_data.szTip) / sizeof(notify_data.szTip[0]), L"cgi.zig local server");
    }
    notify_data.szTip[sizeof(notify_data.szTip) / sizeof(notify_data.szTip[0]) - 1] = 0;
    Shell_NotifyIconW(NIM_MODIFY, &notify_data);
}

static void open_url(const wchar_t *url) {
    ShellExecuteW(NULL, L"open", url, NULL, NULL, SW_SHOWNORMAL);
}

static void open_browser(void) {
    wchar_t url[128];
    server_url(url, 128);
    open_url(url);
}

static void start_server(void) {
    if (server_process) return;
    if (!file_exists(server_path)) {
        wchar_t message[PATH_CAP + 160];
        _snwprintf(message, sizeof(message) / sizeof(message[0]), L"cgid.exe was not found. Build the project first or set CGID_PATH.\n\nExpected: %s", server_path);
        MessageBoxW(tray_window, message, L"cgid not found", MB_ICONWARNING | MB_OK);
        return;
    }
    if (!directory_exists(document_root) || !directory_exists(cgi_root)) {
        MessageBoxW(tray_window, L"Choose existing document and CGI roots before starting the server.", L"Invalid roots", MB_ICONWARNING | MB_OK);
        return;
    }

    HANDLE log = CreateFileW(log_path, GENERIC_WRITE, FILE_SHARE_READ, NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (log == INVALID_HANDLE_VALUE) log = NULL;
    if (log) {
        SetFilePointer(log, 0, NULL, FILE_END);
        SetHandleInformation(log, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
    }

    wchar_t command[PATH_CAP * 2];
    _snwprintf(command, sizeof(command) / sizeof(command[0]), L"\"%s\" --host 127.0.0.1 --root \"%s\" --cgi-root \"%s\" --port %lu", server_path, document_root, cgi_root, (unsigned long)server_port);
    command[sizeof(command) / sizeof(command[0]) - 1] = 0;

    STARTUPINFOW si;
    PROCESS_INFORMATION pi;
    ZeroMemory(&si, sizeof(si));
    ZeroMemory(&pi, sizeof(pi));
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_HIDE;
    si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
    si.hStdOutput = log ? log : GetStdHandle(STD_OUTPUT_HANDLE);
    si.hStdError = log ? log : GetStdHandle(STD_ERROR_HANDLE);
    if (!CreateProcessW(NULL, command, NULL, NULL, TRUE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi)) {
        if (log) CloseHandle(log);
        MessageBoxW(tray_window, L"cgid.exe could not be started.", L"Server did not start", MB_ICONWARNING | MB_OK);
        return;
    }
    if (log) CloseHandle(log);
    server_process = pi.hProcess;
    server_thread = pi.hThread;
    server_running = 1;
    server_stopping = 0;
    update_tip();
    if (open_browser_on_start) open_browser();
}

static void stop_server(void) {
    if (!server_process) {
        server_running = 0;
        update_tip();
        return;
    }
    server_stopping = 1;
    TerminateProcess(server_process, 0);
    update_tip();
}

static void restart_server(void) {
    if (!server_process) {
        start_server();
        return;
    }
    pending_restart = 1;
    stop_server();
}

static void poll_server(void) {
    if (!server_process) return;
    if (WaitForSingleObject(server_process, 0) != WAIT_OBJECT_0) return;
    GetExitCodeProcess(server_process, &server_exit_code);
    CloseHandle(server_process);
    CloseHandle(server_thread);
    server_process = NULL;
    server_thread = NULL;
    server_running = 0;
    server_stopping = 0;
    update_tip();
    if (pending_restart) {
        pending_restart = 0;
        start_server();
    }
}

static void copy_url(void) {
    wchar_t url[128];
    server_url(url, 128);
    size_t bytes = (wcslen(url) + 1) * sizeof(wchar_t);
    if (!OpenClipboard(tray_window)) return;
    EmptyClipboard();
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, bytes);
    if (memory) {
        void *target = GlobalLock(memory);
        memcpy(target, url, bytes);
        GlobalUnlock(memory);
        SetClipboardData(CF_UNICODETEXT, memory);
    }
    CloseClipboard();
}

static void choose_directory(const wchar_t *title, wchar_t *out, size_t cap) {
    BROWSEINFOW info;
    wchar_t display[PATH_CAP];
    ZeroMemory(&info, sizeof(info));
    info.hwndOwner = tray_window;
    info.lpszTitle = title;
    info.pszDisplayName = display;
    info.ulFlags = BIF_RETURNONLYFSDIRS | BIF_NEWDIALOGSTYLE;
    LPITEMIDLIST selected = SHBrowseForFolderW(&info);
    if (!selected) return;
    SHGetPathFromIDListW(selected, out);
    out[cap - 1] = 0;
    CoTaskMemFree(selected);
}

static void restart_if_running(void) {
    if (server_process) restart_server();
}

static void reset_roots(void) {
    HKEY key;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, registry_key, 0, KEY_WRITE, &key) == ERROR_SUCCESS) {
        RegDeleteValueW(key, L"documentRoot");
        RegDeleteValueW(key, L"cgiRoot");
        RegCloseKey(key);
    }
    join_path(document_root, PATH_CAP, examples_dir, L"www");
    join_path(cgi_root, PATH_CAP, examples_dir, L"cgi-bin");
    restart_if_running();
}

static void show_menu(void) {
    HMENU menu = CreatePopupMenu();
    wchar_t text[PATH_CAP + 256];
    if (server_running) {
        wchar_t url[128];
        server_url(url, 128);
        _snwprintf(text, sizeof(text) / sizeof(text[0]), L"Running at %s", url);
    } else if (server_stopping) {
        copy_wide(text, sizeof(text) / sizeof(text[0]), L"Server stopping…");
    } else {
        copy_wide(text, sizeof(text) / sizeof(text[0]), L"Server stopped");
    }
    AppendMenuW(menu, MF_STRING | MF_DISABLED, ID_STATUS, text);
    _snwprintf(text, sizeof(text) / sizeof(text[0]), L"www: %s  cgi: %s", document_root, cgi_root);
    AppendMenuW(menu, MF_STRING | MF_DISABLED, ID_PATHS, text);
    AppendMenuW(menu, MF_SEPARATOR, 0, NULL);
    AppendMenuW(menu, MF_STRING, ID_START_STOP, server_process ? L"Stop Server" : L"Start Server");
    AppendMenuW(menu, MF_STRING | (server_process ? 0 : MF_GRAYED), ID_RESTART, L"Restart Server");
    AppendMenuW(menu, MF_SEPARATOR, 0, NULL);
    AppendMenuW(menu, MF_STRING | (server_running ? 0 : MF_GRAYED), ID_OPEN_SITE, L"Open Site");
    AppendMenuW(menu, MF_STRING | (server_running ? 0 : MF_GRAYED), ID_OPEN_DEMO, L"Open CGI Demo");
    AppendMenuW(menu, MF_STRING | (server_running ? 0 : MF_GRAYED), ID_COPY_URL, L"Copy Server URL");
    AppendMenuW(menu, MF_SEPARATOR, 0, NULL);

    HMENU settings = CreatePopupMenu();
    AppendMenuW(settings, MF_STRING, ID_CHOOSE_ROOT, L"Choose Document Root…");
    AppendMenuW(settings, MF_STRING, ID_CHOOSE_CGI_ROOT, L"Choose CGI Root…");
    AppendMenuW(settings, MF_SEPARATOR, 0, NULL);
    HMENU ports = CreatePopupMenu();
    const DWORD values[] = {8080, 8081, 8090, 9000};
    for (int i = 0; i < 4; i++) {
        wchar_t port_text[16];
        _snwprintf(port_text, 16, L"%lu", (unsigned long)values[i]);
        AppendMenuW(ports, MF_STRING | (server_port == values[i] ? MF_CHECKED : 0), ID_PORT_BASE + i, port_text);
    }
    AppendMenuW(settings, MF_POPUP, (UINT_PTR)ports, L"Port");
    AppendMenuW(settings, MF_STRING | (auto_start ? MF_CHECKED : 0), ID_AUTOSTART, L"Start Server When Opened");
    AppendMenuW(settings, MF_STRING | (open_browser_on_start ? MF_CHECKED : 0), ID_OPEN_BROWSER, L"Open Browser After Start");
    AppendMenuW(menu, MF_POPUP, (UINT_PTR)settings, L"Settings");
    AppendMenuW(menu, MF_SEPARATOR, 0, NULL);
    AppendMenuW(menu, MF_STRING, ID_OPEN_LOG, L"Open Server Log");
    AppendMenuW(menu, MF_STRING, ID_RESET_ROOTS, L"Reset Example Roots");
    AppendMenuW(menu, MF_SEPARATOR, 0, NULL);
    AppendMenuW(menu, MF_STRING, ID_QUIT, L"Quit cgi.zig");

    POINT point;
    GetCursorPos(&point);
    SetForegroundWindow(tray_window);
    UINT command = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON, point.x, point.y, 0, tray_window, NULL);
    DestroyMenu(menu);
    PostMessageW(tray_window, WM_NULL, 0, 0);
    if (command == 0) return;

    if (command == ID_START_STOP) {
        if (server_process) stop_server(); else start_server();
    } else if (command == ID_RESTART) {
        restart_server();
    } else if (command == ID_OPEN_SITE) {
        open_browser();
    } else if (command == ID_OPEN_DEMO) {
        wchar_t url[160];
        server_url(url, 160);
        wcscat(url, L"cgi-bin/dynamic.pl");
        open_url(url);
    } else if (command == ID_COPY_URL) {
        copy_url();
    } else if (command == ID_CHOOSE_ROOT) {
        wchar_t selected[PATH_CAP] = L"";
        choose_directory(L"Choose Document Root", selected, PATH_CAP);
        if (selected[0]) {
            copy_wide(document_root, PATH_CAP, selected);
            write_registry_string(L"documentRoot", document_root);
            restart_if_running();
        }
    } else if (command == ID_CHOOSE_CGI_ROOT) {
        wchar_t selected[PATH_CAP] = L"";
        choose_directory(L"Choose CGI Root", selected, PATH_CAP);
        if (selected[0]) {
            copy_wide(cgi_root, PATH_CAP, selected);
            write_registry_string(L"cgiRoot", cgi_root);
            restart_if_running();
        }
    } else if (command >= ID_PORT_BASE && command < ID_PORT_BASE + 4) {
        const DWORD values[] = {8080, 8081, 8090, 9000};
        server_port = values[command - ID_PORT_BASE];
        write_registry_dword(L"port", server_port);
        restart_if_running();
        update_tip();
    } else if (command == ID_AUTOSTART) {
        auto_start = !auto_start;
        write_registry_dword(L"autoStart", auto_start);
    } else if (command == ID_OPEN_BROWSER) {
        open_browser_on_start = !open_browser_on_start;
        write_registry_dword(L"openBrowserOnStart", open_browser_on_start);
    } else if (command == ID_OPEN_LOG) {
        if (!file_exists(log_path)) {
            HANDLE created = CreateFileW(log_path, GENERIC_WRITE, FILE_SHARE_READ, NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
            if (created != INVALID_HANDLE_VALUE) CloseHandle(created);
        }
        ShellExecuteW(NULL, L"open", log_path, NULL, NULL, SW_SHOWNORMAL);
    } else if (command == ID_RESET_ROOTS) {
        reset_roots();
    } else if (command == ID_QUIT) {
        PostMessageW(tray_window, WM_CLOSE, 0, 0);
    }
}

static LRESULT CALLBACK window_proc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
    if (message == taskbar_created_message) {
        Shell_NotifyIconW(NIM_ADD, &notify_data);
        update_tip();
        return 0;
    }
    switch (message) {
    case WM_CREATE:
        SetTimer(hwnd, TIMER_ID, 250, NULL);
        return 0;
    case WM_TIMER:
        if (wparam == TIMER_ID) poll_server();
        return 0;
    case TRAY_MESSAGE:
        if (lparam == WM_RBUTTONUP || lparam == WM_CONTEXTMENU || lparam == WM_LBUTTONUP) show_menu();
        return 0;
    case WM_CLOSE:
        if (server_process) TerminateProcess(server_process, 0);
        DestroyWindow(hwnd);
        return 0;
    case WM_DESTROY:
        Shell_NotifyIconW(NIM_DELETE, &notify_data);
        KillTimer(hwnd, TIMER_ID);
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(hwnd, message, wparam, lparam);
}

int WINAPI WinMain(HINSTANCE instance, HINSTANCE previous, LPSTR command_line, int show_command) {
    (void)previous;
    (void)command_line;
    (void)show_command;
    if (!SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)) SetProcessDPIAware();

    HANDLE instance_mutex = CreateMutexW(NULL, TRUE, L"Local\\cgi-zig-tray");
    if (!instance_mutex) return 1;
    if (GetLastError() == ERROR_ALREADY_EXISTS) {
        CloseHandle(instance_mutex);
        return 0;
    }

    load_settings();
    make_log_path();

    WNDCLASSEXW wc;
    ZeroMemory(&wc, sizeof(wc));
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = window_proc;
    wc.hInstance = instance;
    wc.lpszClassName = window_class;
    if (!RegisterClassExW(&wc)) return 1;
    tray_window = CreateWindowExW(0, window_class, L"cgi.zig", 0, 0, 0, 0, 0, NULL, NULL, instance, NULL);
    if (!tray_window) return 1;

    taskbar_created_message = RegisterWindowMessageW(L"TaskbarCreated");
    ZeroMemory(&notify_data, sizeof(notify_data));
    notify_data.cbSize = sizeof(notify_data);
    notify_data.hWnd = tray_window;
    notify_data.uID = 1;
    notify_data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
    notify_data.uCallbackMessage = TRAY_MESSAGE;
    notify_data.hIcon = create_icon();
    copy_wide(notify_data.szTip, sizeof(notify_data.szTip) / sizeof(notify_data.szTip[0]), L"cgi.zig local server");
    if (!Shell_NotifyIconW(NIM_ADD, &notify_data)) {
        DestroyWindow(tray_window);
        return 1;
    }
    if (auto_start) start_server();

    MSG message;
    while (GetMessageW(&message, NULL, 0, 0) > 0) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    if (notify_data.hIcon) DestroyIcon(notify_data.hIcon);
    ReleaseMutex(instance_mutex);
    CloseHandle(instance_mutex);
    return 0;
}
