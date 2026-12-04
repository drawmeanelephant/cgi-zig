import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate {
    enum ServerState {
        case stopped
        case starting
        case running
        case stopping
        case failed(String)
    }

    private let defaults = UserDefaults.standard
    private let fileManager = FileManager.default
    private var statusItem: NSStatusItem!
    private var statusMenuItem: NSMenuItem!
    private var pathMenuItem: NSMenuItem!
    private var startStopItem: NSMenuItem!
    private var restartItem: NSMenuItem!
    private var openSiteItem: NSMenuItem!
    private var openDemoItem: NSMenuItem!
    private var copyURLItem: NSMenuItem!
    private var process: Process?
    private var state: ServerState = .stopped
    private var pendingRestart = false

    private var serverPath: String {
        if let override = ProcessInfo.processInfo.environment["CGID_PATH"], !override.isEmpty {
            return override
        }
        return executableDirectory.appendingPathComponent("cgid").path
    }

    private var executableDirectory: URL {
        URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
    }

    private var repositoryDirectory: URL {
        executableDirectory.deletingLastPathComponent().deletingLastPathComponent()
    }

    private var examplesDirectory: URL {
        let bundled = executableDirectory.deletingLastPathComponent().appendingPathComponent("Resources/examples", isDirectory: true)
        var isDirectory = ObjCBool(false)
        if fileManager.fileExists(atPath: bundled.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return bundled
        }
        return repositoryDirectory.appendingPathComponent("examples", isDirectory: true)
    }

    private var root: String {
        if let override = ProcessInfo.processInfo.environment["CGI_ZIG_DOCUMENT_ROOT"], !override.isEmpty {
            return override
        }
        return defaults.string(forKey: "documentRoot") ?? examplesDirectory.appendingPathComponent("www").path
    }

    private var cgiRoot: String {
        if let override = ProcessInfo.processInfo.environment["CGI_ZIG_CGI_ROOT"], !override.isEmpty {
            return override
        }
        return defaults.string(forKey: "cgiRoot") ?? examplesDirectory.appendingPathComponent("cgi-bin").path
    }

    private var port: Int {
        if let override = ProcessInfo.processInfo.environment["CGI_ZIG_PORT"], let value = Int(override), value > 0, value < 65536 {
            return value
        }
        let configured = defaults.integer(forKey: "port")
        return configured == 0 ? 8080 : configured
    }

    private var serverURL: URL {
        URL(string: "http://127.0.0.1:\(port)/")!
    }

    private var logURL: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("cgi-zig", isDirectory: true)
        try? fileManager.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("cgid.log")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        defaults.register(defaults: [
            "autoStart": true,
            "openBrowserOnStart": false,
            "port": 8080,
        ])
        buildStatusItem()
        if defaults.bool(forKey: "autoStart") {
            startServer()
        } else {
            updateInterface()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        process?.terminationHandler = nil
        process?.terminate()
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            if let image = NSImage(systemSymbolName: "server.rack", accessibilityDescription: "cgi.zig") {
                image.isTemplate = true
                button.image = image
            } else {
                button.title = "cgi"
            }
            button.toolTip = "cgi.zig local server"
        }

        let menu = NSMenu()
        statusMenuItem = NSMenuItem(title: "Server stopped", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        pathMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        pathMenuItem.isEnabled = false
        pathMenuItem.toolTip = "Configured document and CGI roots"
        menu.addItem(pathMenuItem)
        menu.addItem(.separator())

        startStopItem = NSMenuItem(title: "Start Server", action: #selector(toggleServer), keyEquivalent: "s")
        startStopItem.target = self
        menu.addItem(startStopItem)

        restartItem = NSMenuItem(title: "Restart Server", action: #selector(restartServer), keyEquivalent: "r")
        restartItem.target = self
        menu.addItem(restartItem)
        menu.addItem(.separator())

        openSiteItem = NSMenuItem(title: "Open Site", action: #selector(openSite), keyEquivalent: "o")
        openSiteItem.target = self
        menu.addItem(openSiteItem)

        openDemoItem = NSMenuItem(title: "Open CGI Demo", action: #selector(openDemo), keyEquivalent: "d")
        openDemoItem.target = self
        menu.addItem(openDemoItem)

        copyURLItem = NSMenuItem(title: "Copy Server URL", action: #selector(copyServerURL), keyEquivalent: "c")
        copyURLItem.target = self
        menu.addItem(copyURLItem)
        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        let settings = NSMenu()
        settingsItem.submenu = settings

        let chooseRoot = NSMenuItem(title: "Choose Document Root…", action: #selector(chooseDocumentRoot), keyEquivalent: "")
        chooseRoot.target = self
        settings.addItem(chooseRoot)

        let chooseCGI = NSMenuItem(title: "Choose CGI Root…", action: #selector(chooseCGIRoot), keyEquivalent: "")
        chooseCGI.target = self
        settings.addItem(chooseCGI)
        settings.addItem(.separator())

        let portMenuItem = NSMenuItem(title: "Port", action: nil, keyEquivalent: "")
        let portMenu = NSMenu()
        for value in [8080, 8081, 8090, 9000] {
            let item = NSMenuItem(title: String(value), action: #selector(selectPort(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = value == port ? .on : .off
            portMenu.addItem(item)
        }
        portMenuItem.submenu = portMenu
        settings.addItem(portMenuItem)

        let autoStart = NSMenuItem(title: "Start Server When Opened", action: #selector(toggleAutoStart(_:)), keyEquivalent: "")
        autoStart.target = self
        autoStart.state = defaults.bool(forKey: "autoStart") ? .on : .off
        settings.addItem(autoStart)

        let openBrowser = NSMenuItem(title: "Open Browser After Start", action: #selector(toggleOpenBrowser(_:)), keyEquivalent: "")
        openBrowser.target = self
        openBrowser.state = defaults.bool(forKey: "openBrowserOnStart") ? .on : .off
        settings.addItem(openBrowser)
        menu.addItem(settingsItem)
        menu.addItem(.separator())

        let logItem = NSMenuItem(title: "Open Server Log", action: #selector(openLog), keyEquivalent: "l")
        logItem.target = self
        menu.addItem(logItem)

        let resetItem = NSMenuItem(title: "Reset Example Roots", action: #selector(resetExampleRoots), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit cgi.zig", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        statusItem.menu = menu
    }

    private func validateDirectory(_ path: String, label: String) -> Bool {
        var isDirectory = ObjCBool(false)
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            showAlert(title: "Missing \(label)", message: "Choose an existing \(label.lowercased()) before starting the server.\n\n\(path)")
            return false
        }
        return true
    }

    private func startServer() {
        guard process == nil else { return }
        guard fileManager.isExecutableFile(atPath: serverPath) else {
            state = .failed("cgid executable not found")
            updateInterface()
            showAlert(title: "cgid not found", message: "Build the project with zig build first, or set CGID_PATH to a cgid executable.\n\nExpected: \(serverPath)")
            return
        }
        guard validateDirectory(root, label: "Document Root"), validateDirectory(cgiRoot, label: "CGI Root") else {
            state = .failed("invalid roots")
            updateInterface()
            return
        }

        if !fileManager.fileExists(atPath: logURL.path) {
            _ = fileManager.createFile(atPath: logURL.path, contents: nil)
        }
        let server = Process()
        server.executableURL = URL(fileURLWithPath: serverPath)
        server.arguments = [
            "--host", "127.0.0.1",
            "--root", root,
            "--cgi-root", cgiRoot,
            "--port", String(port),
        ]
        if let log = try? FileHandle(forWritingTo: logURL) {
            _ = log.seekToEndOfFile()
            server.standardOutput = log
            server.standardError = log
        }
        state = .starting
        updateInterface()
        server.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                self?.serverDidTerminate(finished)
            }
        }
        do {
            try server.run()
            process = server
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak server] in
                guard let self, let server, self.process === server, server.isRunning else { return }
                self.state = .running
                self.updateInterface()
                if self.defaults.bool(forKey: "openBrowserOnStart") {
                    NSWorkspace.shared.open(self.serverURL)
                }
            }
        } catch {
            state = .failed(error.localizedDescription)
            updateInterface()
            showAlert(title: "Server did not start", message: error.localizedDescription)
        }
    }

    private func serverDidTerminate(_ finished: Process) {
        guard process === finished else { return }
        process = nil
        let wasStopping: Bool
        if case .stopping = state {
            wasStopping = true
        } else {
            wasStopping = false
        }
        if wasStopping {
            state = .stopped
        } else {
            state = .failed("cgid exited with status \(finished.terminationStatus)")
        }
        updateInterface()
        if pendingRestart {
            pendingRestart = false
            startServer()
        }
    }

    private func stopServer() {
        guard let server = process else {
            state = .stopped
            updateInterface()
            return
        }
        state = .stopping
        updateInterface()
        server.terminate()
    }

    @objc private func toggleServer() {
        if process == nil {
            startServer()
        } else {
            stopServer()
        }
    }

    @objc private func restartServer() {
        if process == nil {
            startServer()
        } else {
            pendingRestart = true
            stopServer()
        }
    }

    @objc private func openSite() {
        NSWorkspace.shared.open(serverURL)
    }

    @objc private func openDemo() {
        NSWorkspace.shared.open(serverURL.appendingPathComponent("cgi-bin").appendingPathComponent("dynamic.pl"))
    }

    @objc private func copyServerURL() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(serverURL.absoluteString, forType: .string)
    }

    @objc private func openLog() {
        if !fileManager.fileExists(atPath: logURL.path) {
            _ = fileManager.createFile(atPath: logURL.path, contents: nil)
        }
        NSWorkspace.shared.open(logURL)
    }

    @objc private func chooseDocumentRoot() {
        if let selected = chooseDirectory(startingAt: root, prompt: "Choose Document Root") {
            defaults.set(selected, forKey: "documentRoot")
            restartIfRunning()
        }
    }

    @objc private func chooseCGIRoot() {
        if let selected = chooseDirectory(startingAt: cgiRoot, prompt: "Choose CGI Root") {
            defaults.set(selected, forKey: "cgiRoot")
            restartIfRunning()
        }
    }

    @objc private func resetExampleRoots() {
        defaults.removeObject(forKey: "documentRoot")
        defaults.removeObject(forKey: "cgiRoot")
        restartIfRunning()
        updateInterface()
    }

    @objc private func selectPort(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Int else { return }
        defaults.set(value, forKey: "port")
        if let submenu = sender.menu {
            for item in submenu.items {
                item.state = item == sender ? .on : .off
            }
        }
        restartIfRunning()
        updateInterface()
    }

    @objc private func toggleAutoStart(_ sender: NSMenuItem) {
        let enabled = !defaults.bool(forKey: "autoStart")
        defaults.set(enabled, forKey: "autoStart")
        sender.state = enabled ? .on : .off
    }

    @objc private func toggleOpenBrowser(_ sender: NSMenuItem) {
        let enabled = !defaults.bool(forKey: "openBrowserOnStart")
        defaults.set(enabled, forKey: "openBrowserOnStart")
        sender.state = enabled ? .on : .off
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    private func chooseDirectory(startingAt path: String, prompt: String) -> String? {
        let panel = NSOpenPanel()
        panel.title = prompt
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
        NSApplication.shared.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    private func restartIfRunning() {
        guard process != nil else {
            updateInterface()
            return
        }
        restartServer()
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        NSApplication.shared.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func updateInterface() {
        let running: Bool
        let title: String
        switch state {
        case .stopped:
            running = false
            title = "Server stopped"
        case .starting:
            running = false
            title = "Server starting…"
        case .running:
            running = true
            title = "Running at \(serverURL.absoluteString)"
        case .stopping:
            running = false
            title = "Server stopping…"
        case .failed(let reason):
            running = false
            title = "Server failed: \(reason)"
        }
        statusMenuItem.title = title
        pathMenuItem.title = "www: \(abbreviated(root))  cgi: \(abbreviated(cgiRoot))"
        startStopItem.title = process == nil ? "Start Server" : "Stop Server"
        startStopItem.isEnabled = true
        restartItem.isEnabled = process != nil
        openSiteItem.isEnabled = running
        openDemoItem.isEnabled = running
        copyURLItem.isEnabled = running
        if let button = statusItem.button {
            button.appearsDisabled = !running && process == nil
        }
    }

    private func abbreviated(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

@main
struct MenuBarMain {
    static var delegate: AppDelegate?

    static func main() {
        let application = NSApplication.shared
        let appDelegate = AppDelegate()
        delegate = appDelegate
        application.delegate = appDelegate
        application.setActivationPolicy(.accessory)
        application.run()
    }
}
