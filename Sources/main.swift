import AppKit

/// A file under the home folder, unless the environment variable names another.
func fileURL(_ relativePath: String, override variable: String? = nil) -> URL {
    if let variable, let path = ProcessInfo.processInfo.environment[variable] {
        return URL(fileURLWithPath: path)
    }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(relativePath)
}

let configURL = fileURL(".config/llama/server.ini", override: "LLAMALAUNCH_CONFIG")
let defaultPresetsURL = fileURL(".config/llama/models.user.ini")
let logURL = fileURL("Library/Logs/llama-server.log", override: "LLAMALAUNCH_LOG")

struct ServerConfig {
    var binary = "/opt/homebrew/bin/llama-server"
    var arguments: [String] = []
    /// Variables set for the server on top of the app's own.
    var environment: [String: String] = [:]

    var port: String { value(of: "port") ?? "8080" }
    var host: String { value(of: "host") ?? "127.0.0.1" }
    /// A key the server accepts, to ask it things with.
    var apiKey: String? {
        let keys = environment["LLAMA_API_KEY"] ?? ProcessInfo.processInfo.environment["LLAMA_API_KEY"]
        if let key = keys?.split(separator: ",").first { return String(key) }
        guard let path = value(of: "api-key-file"),
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return text.split(whereSeparator: \.isNewline).first { !$0.hasPrefix("#") }.map(String.init)
    }
    private var isOnEveryInterface: Bool { ["0.0.0.0", "::"].contains(host) }
    /// Reachable from other machines. llama-server's default is this Mac only.
    var isOnNetwork: Bool { !["127.0.0.1", "localhost", "::1"].contains(host) }
    var presetsURL: URL {
        value(of: "models-preset").map { URL(fileURLWithPath: $0) }
            ?? defaultPresetsURL
    }
    var binaryName: String { URL(fileURLWithPath: binary).lastPathComponent }

    /// Where this Mac reaches the server, to ask it which model is loaded.
    var modelsURL: URL? {
        URL(string: "http://\(Self.inURL(isOnEveryInterface ? "127.0.0.1" : host)):\(port)/models")
    }

    /// Where clients reach the server.
    var address: String {
        let name = isOnEveryInterface ? ProcessInfo.processInfo.hostName : host
        return "\(Self.inURL(name)):\(port)"
    }

    /// An IPv6 address goes in brackets.
    private static func inURL(_ host: String) -> String {
        host.contains(":") ? "[\(host)]" : host
    }

    private func value(of key: String) -> String? {
        guard let index = arguments.lastIndex(of: "--" + key),
              index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    /// The key and value on a line, or nil for a blank line or a comment.
    static func parse(_ rawLine: some StringProtocol) -> (key: String, value: String?)? {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { return nil }
        let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if parts[0].isEmpty { return nil }
        return (parts[0], parts.count > 1 ? parts[1] : nil)
    }

    /// `key = value` becomes `--key value`, a bare `key` becomes `--key`,
    /// and `env.NAME = value` sets an environment variable.
    static func load() throws -> ServerConfig {
        var config = ServerConfig()
        let text = try String(contentsOf: configURL, encoding: .utf8)
        for rawLine in text.split(whereSeparator: \.isNewline) {
            // A comment or a half-written line is ignored, leaving the server's default.
            guard let (key, written) = parse(rawLine), written != "" else { continue }
            var value = written
            // Only a leading ~/ is expanded, so URLs and JSON pass through untouched.
            if let path = value, path.hasPrefix("~/") {
                value = fileURL(String(path.dropFirst(2))).path
            }

            if key == "binary" {
                if let value { config.binary = value }
                continue
            }
            // By environment, so that the key does not show in the process list.
            if key == "api-key" {
                if let value { config.environment["LLAMA_API_KEY"] = value }
                continue
            }
            if key.hasPrefix("env.") {
                if let value { config.environment[String(key.dropFirst(4))] = value }
                continue
            }
            config.arguments.append("--" + key)
            if let value { config.arguments.append(value) }
        }
        return config
    }
}

/// Writes `key = value` to server.ini, or removes the key when there is no value.
/// Comments and other lines stay as they are.
func saveSetting(_ key: String, _ value: String?) throws {
    var lines = try String(contentsOf: configURL, encoding: .utf8)
        .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
    if lines.last == "" { lines.removeLast() }
    func isSetting(_ line: String) -> Bool { ServerConfig.parse(line)?.key == key }
    let index = lines.firstIndex(where: isSetting)
    lines.removeAll(where: isSetting)
    if let value { lines.insert("\(key) = \(value)", at: index ?? lines.count) }
    // Through a symlink, so that a linked settings file stays linked.
    let file = configURL.resolvingSymlinksInPath()
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file, options: .atomic)
    protectConfig()
}

/// server.ini may hold the API key, so only its owner may read it.
func protectConfig() {
    try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                           ofItemAtPath: configURL.resolvingSymlinksInPath().path)
}

/// On first run, creates the settings and presets files so there is something to edit
/// and llama-server does not refuse to start over a missing presets file.
func createConfigIfMissing() {
    let files = FileManager.default
    if !files.fileExists(atPath: configURL.path),
       let example = Bundle.main.url(forResource: "server.ini", withExtension: "example") {
        try? files.createDirectory(at: configURL.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
        try? files.copyItem(at: example, to: configURL)
    }
    protectConfig()
    // Only the default location: a mistyped custom path should still be reported.
    if (try? ServerConfig.load())?.presetsURL.path == defaultPresetsURL.path,
       !files.fileExists(atPath: defaultPresetsURL.path) {
        try? files.createDirectory(at: defaultPresetsURL.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
        try? Data("; Model presets for llama-server.\n".utf8).write(to: defaultPresetsURL)
    }
}

/// What a tool prints, or nothing if it cannot be run.
func output(_ tool: String, _ arguments: [String]) -> String {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = pipe
    do { try process.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

/// Asks a server to quit and waits for it, forcing it if it takes too long.
/// Only one signal is sent first: a second one makes llama-server quit abruptly.
func end(_ pid: pid_t, while isAlive: () -> Bool) {
    kill(pid, SIGTERM)
    let deadline = Date(timeIntervalSinceNow: 15)
    while isAlive() {
        if Date() > deadline {
            kill(pid, SIGKILL)
            return
        }
        Thread.sleep(forTimeInterval: 0.1)
    }
}

/// The processes listening on a port.
func listeners(on port: String) -> [pid_t] {
    output("/usr/sbin/lsof", ["-nP", "-t", "-iTCP:\(port)", "-sTCP:LISTEN"])
        .split(whereSeparator: \.isNewline).compactMap { pid_t($0) }
}

/// Ends a server left on our port, by a crashed app for example. Anything else
/// listening there, and llama-server on other ports, is left alone.
func endLeftoverServer(_ config: ServerConfig) {
    for pid in listeners(on: config.port) {
        let path = output("/bin/ps", ["-o", "comm=", "-p", "\(pid)"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if URL(fileURLWithPath: path).lastPathComponent == config.binaryName {
            end(pid) { kill(pid, 0) == 0 }
        }
    }
}

/// Whether the server ended on its own with an error, as opposed to being told to quit.
func failed(_ process: Process) -> Bool {
    if process.terminationReason == .uncaughtSignal {
        return ![SIGTERM, SIGINT].contains(process.terminationStatus)
    }
    return process.terminationStatus != 0
}

/// Starts the server with its output going to the log.
func startServer(_ config: ServerConfig,
                 onExit: @escaping @Sendable (Process) -> Void) throws -> Process {
    FileManager.default.createFile(atPath: logURL.path, contents: nil)
    let log = try FileHandle(forWritingTo: logURL)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: config.binary)
    process.arguments = config.arguments
    process.environment = ProcessInfo.processInfo.environment
        .merging(config.environment) { _, fromFile in fromFile }
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = log
    process.standardError = log
    process.terminationHandler = onExit
    try process.run()
    return process
}

/// The part of a single model server's `/props` reply that says whether it sleeps.
struct Props: Decodable {
    var is_sleeping: Bool?
}

/// The part of the server's `/models` reply the menu shows.
struct ModelList: Decodable {
    struct Model: Decodable {
        struct Status: Decodable {
            var value: String
            var failed: Bool?
        }
        var id: String
        /// Absent when the server was started with a single model rather than presets.
        var status: Status?
        var state: String { status?.value ?? "loaded" }
    }
    var data: [Model]

    /// A line of text for a model that is in use or failed to load.
    struct Line: Equatable {
        var text: String
        /// The model to offer unloading, when it is loaded and the server can unload it.
        var unloadID: String?
    }

    var lines: [Line] {
        data.compactMap { model in
            let name = URL(fileURLWithPath: model.id).lastPathComponent
            let state: String? = switch model.state {
            case "loaded": "" // the name alone, to keep the line short
            case "loading": "loading…"
            case "sleeping": "asleep, wakes on request"
            case "downloading": "downloading…"
            default: model.status?.failed == true ? "failed to load" : nil
            }
            // A single model server gives no status, and cannot unload.
            let canUnload = model.status?.value == "loaded"
            return state.map {
                Line(text: $0.isEmpty ? name : "\(name): \($0)", unloadID: canUnload ? model.id : nil)
            }
        }
    }

    /// Whether a model is in memory, ready to answer.
    var isLoaded: Bool { data.contains { $0.state == "loaded" } }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private lazy var statusLine = text("")
    private let menu = NSMenu()
    private var modelLines: [ModelList.Line] = []
    private var modelItems: [NSMenuItem] = []
    private var config = ServerConfig()
    private var server: Process?
    private var address = ""
    private lazy var portItem = entry("", #selector(editPort))
    private lazy var keyItem = entry("", #selector(editKey))
    private lazy var networkItem = entry("", #selector(toggleNetwork))
    private var signalSources: [any DispatchSourceSignal] = []

    /// The llama.cpp logo, tinted by macOS to match the menu bar.
    private let icon: NSImage? = {
        let image = Bundle.main.image(forResource: "llama")
        image?.size = NSSize(width: 16, height: 16)
        image?.isTemplate = true
        image?.accessibilityDescription = "llama"
        return image
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        menu.addItem(statusLine)
        menu.addItem(.separator())
        menu.addItem(portItem)
        menu.addItem(keyItem)
        menu.addItem(networkItem)
        menu.addItem(.separator())
        menu.addItem(entry("Edit Server Settings", #selector(editSettings)))
        menu.addItem(entry("Edit Model Presets", #selector(editPresets)))
        menu.addItem(entry("Open Log", #selector(openLog)))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit LlamaLaunch",
                     action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        item.menu = menu
        item.button?.image = icon
        addEditShortcuts()
        show(nil)

        quitOnSignals()
        start()

        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
    }

    /// The server lives as long as the app does.
    func applicationWillTerminate(_ notification: Notification) {
        stop()
    }

    private func stop() {
        guard let server, server.isRunning else { return }
        self.server = nil // so that its exit is not reported as a failure
        end(server.processIdentifier) { server.isRunning }
    }

    /// Cut, copy and paste in a text field work only if a menu has their shortcuts.
    private func addEditShortcuts() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let holder = NSMenuItem()
        holder.submenu = edit
        NSApp.mainMenu = NSMenu()
        NSApp.mainMenu?.addItem(holder)
    }

    /// Without this, `kill` or Ctrl-C would end the app and leave the server behind.
    private func quitOnSignals() {
        for number in [SIGTERM, SIGINT] {
            // A handler that does nothing, not SIG_IGN, which the server would inherit.
            signal(number) { _ in }
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            source.resume()
            signalSources.append(source)
        }
    }

    private func start() {
        do {
            config = try ServerConfig.load()
            endLeftoverServer(config)
            address = config.address
            server = try startServer(config) { [weak self] process in
                let (pid, status, failed) = (process.processIdentifier,
                                             process.terminationStatus, failed(process))
                Task { @MainActor in self?.serverExited(pid, status, failed: failed) }
            }
        } catch {
            alert("Could not start llama", error.localizedDescription)
        }
        refresh()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        showSettings()
        refresh()
    }

    /// The settings in the file, which may have been edited since the server started.
    private var saved: ServerConfig { (try? ServerConfig.load()) ?? config }

    private func showSettings() {
        let saved = saved
        portItem.title = "Port: \(saved.port)…"
        keyItem.title = saved.apiKey == nil ? "API Key: none…" : "API Key: set…"
        networkItem.title = saved.isOnNetwork && saved.apiKey == nil
            ? "Allow Local Network Access (no API key!)" : "Allow Local Network Access"
        networkItem.state = saved.isOnNetwork ? .on : .off
    }

    /// A menu line that is only there to be read.
    private func text(_ title: String) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        // Said outright: an item added while the menu is open looks clickable until then.
        menuItem.isEnabled = false
        return menuItem
    }

    private func entry(_ title: String, _ action: Selector) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
        menuItem.target = self
        return menuItem
    }

    private func refresh() {
        guard server?.isRunning == true, let url = config.modelsURL else {
            show(nil)
            return
        }
        Task {
            var list = await fetch(ModelList.self, url)
            if list?.data.first?.status == nil, list?.data.isEmpty == false {
                let props = url.deletingLastPathComponent().appendingPathComponent("props")
                if await fetch(Props.self, props)?.is_sleeping == true {
                    list?.data[0].status = .init(value: "sleeping")
                }
            }
            show(list)
        }
    }

    private func fetch<Reply: Decodable>(_ type: Reply.Type, _ url: URL) async -> Reply? {
        let reply = try? await URLSession.shared.data(for: request(url))
        return reply.flatMap { try? JSONDecoder().decode(type, from: $0.0) }
    }

    private func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 2)
        if let key = config.apiKey {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    @objc private func unloadModel(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let url = config.modelsURL else { return }
        var unload = request(url.appendingPathComponent("unload"))
        unload.httpMethod = "POST"
        unload.setValue("application/json", forHTTPHeaderField: "Content-Type")
        unload.httpBody = try? JSONEncoder().encode(["model": id])
        Task {
            let reply = try? await URLSession.shared.data(for: unload)
            if (reply?.1 as? HTTPURLResponse)?.statusCode != 200 {
                alertFromTask("Could not unload the model", "See Open Log for details.")
            }
            refresh()
        }
    }

    /// Updates the menu and icon. No list means the server is stopped or not answering yet.
    private func show(_ reply: ModelList?) {
        let running = server?.isRunning == true
        // The server may have gone while we waited for its reply.
        let list = running ? reply : nil
        statusLine.title = !running ? "llama is stopped, quit and reopen to retry"
            : list == nil ? "llama is starting…"
            : "llama is running at \(address)"

        var lines = list?.lines ?? []
        if list != nil && lines.isEmpty { lines = [.init(text: "No model loaded")] }
        if lines != modelLines {
            modelLines = lines
            modelItems.forEach(menu.removeItem)
            modelItems = lines.flatMap { line in
                guard let id = line.unloadID else { return [text(line.text)] }
                let unload = entry("Unload Model", #selector(unloadModel))
                unload.representedObject = id
                return [text(line.text), unload]
            }
            for (offset, menuItem) in modelItems.enumerated() {
                menu.insertItem(menuItem, at: 1 + offset)
            }
        }

        item.button?.appearsDisabled = list?.isLoaded != true
        item.button?.toolTip = ([statusLine.title] + lines.map(\.text)).joined(separator: "\n")
    }

    /// Saves a setting and restarts the server so that it applies.
    private func apply(_ key: String, _ value: String?, replacing other: String? = nil) {
        do {
            createConfigIfMissing()
            if let other { try saveSetting(other, nil) }
            try saveSetting(key, value)
        } catch {
            alert("Could not save the setting", error.localizedDescription)
            return
        }
        stop()
        show(nil)
        start()
    }

    /// Asks for a line of text. Nil means cancelled.
    private func ask(_ title: String, _ message: String, _ current: String) -> String? {
        let box = NSAlert()
        box.messageText = title
        box.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = current
        box.accessoryView = field
        box.window.initialFirstResponder = field
        box.addButton(withTitle: "Save and Restart")
        box.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard box.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue.components(separatedBy: .newlines).joined()
            .trimmingCharacters(in: .whitespaces)
    }

    @objc private func editPort() {
        let current = saved.port
        guard let port = ask("Server port", "Restarting unloads the model.", current),
              port != current else { return }
        guard let number = UInt16(port), number > 0 else {
            alert("Not a port number", "Enter a number from 1 to 65535.")
            return
        }
        // Restarting would end a llama-server that is already there.
        guard listeners(on: String(number)).allSatisfy({ $0 == server?.processIdentifier }) else {
            alert("Port \(number) is in use", "Choose another one.")
            return
        }
        apply("port", String(number))
    }

    @objc private func editKey() {
        let current = saved.environment["LLAMA_API_KEY"] ?? ""
        guard let key = ask("API key", "Clients must send this key. Leave it empty for none. "
                            + "Restarting unloads the model.", current),
              key != current else { return }
        apply("api-key", key.isEmpty ? nil : key, replacing: "env.LLAMA_API_KEY")
    }

    @objc private func toggleNetwork() {
        apply("host", saved.isOnNetwork ? "127.0.0.1" : "0.0.0.0")
    }

    private func serverExited(_ pid: pid_t, _ status: Int32, failed: Bool) {
        refresh()
        // A server we stopped on purpose is no longer `server`.
        if failed && pid == server?.processIdentifier {
            alertFromTask("llama-server exited with status \(status)", "See Open Log for details.")
        }
    }

    /// An alert asked for by a task. Shown from inside one, it would hold up the main
    /// queue, and with it quit signals, until it is closed.
    private func alertFromTask(_ title: String, _ message: String) {
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated { self?.alert(title, message) }
        }
    }

    private func alert(_ title: String, _ message: String) {
        let box = NSAlert()
        box.messageText = title
        box.informativeText = message
        NSApp.activate()
        box.runModal()
    }

    private func openInTextEditor(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            alert("No file yet", "\(url.path) has not been created.")
            return
        }
        // Not `run`, which would hold up the menu bar until `open` returns.
        _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/open"), arguments: ["-t", url.path])
    }

    @objc private func editSettings() {
        createConfigIfMissing()
        openInTextEditor(configURL)
    }

    @objc private func editPresets() {
        openInTextEditor(saved.presetsURL)
    }
    @objc private func openLog() { openInTextEditor(logURL) }
}

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(code)
}

// Command-line use: LlamaLaunch --print-command
if let command = CommandLine.arguments.dropFirst().first, command.hasPrefix("--") {
    do {
        guard command == "--print-command" else { fail("unknown option \(command)", code: 2) }
        createConfigIfMissing()
        let config = try ServerConfig.load()
        print(([config.binary] + config.arguments).joined(separator: "\n"))
    } catch {
        fail(error.localizedDescription, code: 1)
    }
    exit(0)
}

// Only one copy may run, or each would replace the other's server. The lock lasts as
// long as this process, however it ends, and the server does not inherit it.
createConfigIfMissing()
let lock = open(configURL.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
if lock >= 0 && flock(lock, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK {
    fail("LlamaLaunch is already running", code: 0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
