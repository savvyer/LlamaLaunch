import AppKit

/// A file under the home folder, unless the environment variable names another.
func fileURL(_ relativePath: String, override variable: String? = nil) -> URL {
    if let variable, let path = ProcessInfo.processInfo.environment[variable] {
        return URL(fileURLWithPath: path)
    }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(relativePath)
}

let serverConfigURL = fileURL(".config/llama/server.ini", override: "LLAMALAUNCH_CONFIG")
/// Splash's settings and models, next to server.ini.
let splashConfigURL = serverConfigURL.deletingLastPathComponent().appendingPathComponent("splash.ini")
let defaultPresetsURL = fileURL(".config/llama/models.user.ini")

/// The program that serves the models. Only one runs at a time.
enum Engine: String, CaseIterable {
    case llama = "llama.cpp"
    case splash = "Splash"

    /// The file with its settings.
    var configURL: URL { self == .llama ? serverConfigURL : splashConfigURL }
    /// The example in the app that the file is first made from.
    var exampleName: String { self == .llama ? "server.ini" : "splash.ini" }
    var logURL: URL {
        fileURL(self == .llama ? "Library/Logs/llama-server.log" : "Library/Logs/splash-server.log",
                override: "LLAMALAUNCH_LOG")
    }
    /// The variable it reads its API key from.
    var keyVariable: String { self == .llama ? "LLAMA_API_KEY" : "SPLASH_API_KEY" }
    var defaultPort: String { self == .llama ? "8080" : "8000" }
    /// How long it may take to quit. Splash first finishes requests and writes its cache,
    /// and killing it sooner could leave its engine behind with the model in memory.
    var quitTime: TimeInterval { self == .llama ? 15 : 50 }
}

/// The Splash inside the app.
let bundledSplash = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/splash").path

struct ServerConfig {
    var engine = Engine.llama
    var binary = "/opt/homebrew/bin/llama-server"
    var arguments: [String] = []
    /// The models in splash.ini, and the one to serve. llama-server picks its own.
    var models: [String] = []
    var model: String?
    /// Variables set for the server on top of the app's own.
    var environment: [String: String] = [:]

    var port: String { value(of: "port") ?? engine.defaultPort }
    var host: String { value(of: "host") ?? "127.0.0.1" }
    /// A key the server accepts, to ask it things with.
    var apiKey: String? {
        let keys = environment[engine.keyVariable]
            ?? ProcessInfo.processInfo.environment[engine.keyVariable]
        if engine == .splash { return keys }
        if let key = keys?.split(separator: ",").first { return String(key) }
        guard let path = value(of: "api-key-file"),
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return text.split(whereSeparator: \.isNewline).first { !$0.hasPrefix("#") }.map(String.init)
    }
    /// Looked up once, since that may wait on the network.
    private static let hostName = ProcessInfo.processInfo.hostName
    private var isOnEveryInterface: Bool { ["0.0.0.0", "::"].contains(host) }
    /// Reachable from other machines. llama-server's default is this Mac only.
    var isOnNetwork: Bool { !["127.0.0.1", "localhost", "::1"].contains(host) }
    var presetsURL: URL {
        value(of: "models-preset").map { URL(fileURLWithPath: $0) }
            ?? defaultPresetsURL
    }
    var binaryName: String { URL(fileURLWithPath: binary).lastPathComponent }

    /// Where this Mac reaches the server, to ask it which model is loaded.
    func url(_ path: String) -> URL? {
        URL(string: "http://\(Self.inURL(isOnEveryInterface ? "127.0.0.1" : host)):\(port)/\(path)")
    }

    /// Where clients reach the server.
    var address: String {
        let name = isOnEveryInterface ? Self.hostName : host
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

    /// The name in a `[name]` line.
    static func section(_ rawLine: some StringProtocol) -> String? {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("["), line.hasSuffix("]") else { return nil }
        return line.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
    }

    /// The settings of the server to run: server.ini names it, and holds llama-server's.
    static func load() throws -> ServerConfig {
        var config = ServerConfig()
        try config.read(serverConfigURL)
        guard config.engine == .splash else { return config }

        config = ServerConfig(engine: .splash, binary: "")
        try config.read(splashConfigURL)
        config.arguments.insert("serve", at: 0)
        if config.binary.isEmpty {
            config.binary = bundledSplash + "/python/bin/python3"
            config.arguments.insert(contentsOf: ["-u", bundledSplash + "/install/launcher.py"], at: 0)
            // Compiled files written into the app would break its signature.
            config.environment["PYTHONDONTWRITEBYTECODE"] = "1"
        }
        // A model on disk goes by its name in splash.ini. Splash wants an owner before it,
        // and takes only Latin letters, digits, underscores and single dots and dashes.
        if let model = config.model, config.value(of: "model") == nil,
           config.value(of: "model-dir") != nil {
            let name = model.split(separator: ".").map { part in
                part.split { !($0.isASCII && ($0.isLetter || $0.isNumber) || $0 == "_") }
                    .joined(separator: "-")
            }.filter { !$0.isEmpty }.joined(separator: ".")
            config.arguments += ["--model", "splash/" + (name.isEmpty ? "model" : name)]
        }
        // Splash refuses requests to the Mac's name unless told of it.
        if config.isOnEveryInterface {
            config.arguments += ["--allowed-host", hostName]
        }
        return config
    }

    /// `key = value` becomes `--key value`, a bare `key` becomes `--key`,
    /// and `env.NAME = value` sets an environment variable. Lines under a `[name]`
    /// apply only when that model is the selected one, or the first if none is.
    private mutating func read(_ file: URL) throws {
        let lines = try String(contentsOf: file, encoding: .utf8).split(whereSeparator: \.isNewline)
        var section: String?
        models = lines.compactMap { Self.section($0) }
        model = models.first
        for rawLine in lines {
            if let name = Self.section(rawLine) {
                section = name
                continue
            }
            // A comment or a half-written line is ignored, leaving the server's default.
            guard section == nil || section == model,
                  let (key, written) = Self.parse(rawLine), written != "" else { continue }
            var value = written
            // Only a leading ~/ is expanded, so URLs and JSON pass through untouched.
            if let path = value, path.hasPrefix("~/") {
                value = fileURL(String(path.dropFirst(2))).path
            }

            if key == "binary" {
                if let value { binary = value }
                continue
            }
            if key == "engine", engine == .llama {
                if value?.lowercased() == "splash" { engine = .splash }
                continue
            }
            if key == "selected", engine == .splash {
                if let value, models.contains(value) { model = value }
                continue
            }
            // By environment, so that the key does not show in the process list.
            if key == "api-key" {
                if let value { environment[engine.keyVariable] = value }
                continue
            }
            if key.hasPrefix("env.") {
                if let value { environment[String(key.dropFirst(4))] = value }
                continue
            }
            arguments.append("--" + key)
            if let value { arguments.append(value) }
        }
    }
}

/// Writes `key = value` to a settings file, or removes the key when there is no value.
/// Comments, other lines and the models' own settings stay as they are.
func saveSetting(_ key: String, _ value: String?, in url: URL) throws {
    var lines = try String(contentsOf: url, encoding: .utf8)
        .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
    if lines.last == "" { lines.removeLast() }
    func isSetting(_ line: String) -> Bool { ServerConfig.parse(line)?.key == key }
    let end = lines.firstIndex { ServerConfig.section($0) != nil } ?? lines.count
    var general = Array(lines[..<end])
    let last = general.lastIndex { ServerConfig.parse($0) != nil }.map { $0 + 1 }
    let index = general.firstIndex(where: isSetting) ?? last ?? general.count
    general.removeAll(where: isSetting)
    if let value { general.insert("\(key) = \(value)", at: index) }
    lines.replaceSubrange(..<end, with: general)
    // Through a symlink, so that a linked settings file stays linked.
    let file = url.resolvingSymlinksInPath()
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file, options: .atomic)
    protectConfig()
}

/// The settings files may hold an API key, so only their owner may read them.
func protectConfig() {
    for engine in Engine.allCases {
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: engine.configURL.resolvingSymlinksInPath().path)
    }
}

/// On first run, creates the settings and presets files so there is something to edit
/// and llama-server does not refuse to start over a missing presets file.
func createConfigIfMissing() {
    let files = FileManager.default
    for engine in Engine.allCases where !files.fileExists(atPath: engine.configURL.path) {
        let url = engine.configURL
        guard let example = Bundle.main.url(forResource: engine.exampleName,
                                            withExtension: "example") else { continue }
        try? files.createDirectory(at: url.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
        try? files.copyItem(at: example, to: url)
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
func end(_ pid: pid_t, within time: TimeInterval, while isAlive: () -> Bool) {
    kill(pid, SIGTERM)
    let deadline = Date(timeIntervalSinceNow: time)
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
/// listening there, and servers on other ports, are left alone.
func endLeftoverServer(_ config: ServerConfig) {
    for pid in listeners(on: config.port) {
        let path = output("/bin/ps", ["-o", "comm=", "-p", "\(pid)"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // The app's Splash runs under a Python of its own, in whichever copy of the app.
        let isBundledSplash = path.contains("/LlamaLaunch.app/Contents/Resources/splash/python/")
        if isBundledSplash || URL(fileURLWithPath: path).lastPathComponent == config.binaryName {
            end(pid, within: config.engine.quitTime) { kill(pid, 0) == 0 }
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
    let logURL = config.engine.logURL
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

/// The part of Splash's `/status` reply that says whether the model is in memory.
struct SplashStatus: Decodable {
    struct Weights: Decodable { var released: Bool }
    var weights: Weights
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
    private let engineItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let splashModelItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private lazy var settingsItem = entry("", #selector(editSettings))
    private lazy var presetsItem = entry("Edit Model Presets", #selector(editPresets))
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
        engineItem.submenu = NSMenu()
        splashModelItem.submenu = NSMenu()
        menu.addItem(engineItem)
        menu.addItem(splashModelItem)
        menu.addItem(portItem)
        menu.addItem(keyItem)
        menu.addItem(networkItem)
        menu.addItem(.separator())
        menu.addItem(settingsItem)
        menu.addItem(presetsItem)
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
        end(server.processIdentifier, within: config.engine.quitTime) { server.isRunning }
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
            if config.engine == .splash && config.model == nil {
                alertFromTask("No model for Splash", "Add one with Edit Splash Settings and Models, "
                              + "then choose it under Splash Model.")
                refresh()
                return
            }
            server = try startServer(config) { [weak self] process in
                let (pid, status, failed) = (process.processIdentifier,
                                             process.terminationStatus, failed(process))
                Task { @MainActor in self?.serverExited(pid, status, failed: failed) }
            }
            show(nil) // "starting", until it answers
        } catch {
            alert("Could not start \(config.engine.rawValue)", error.localizedDescription)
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
        engineItem.title = "Server: \(saved.engine.rawValue)"
        fill(engineItem, Engine.allCases.map(\.rawValue), saved.engine.rawValue, #selector(chooseEngine))
        let isSplash = saved.engine == .splash
        splashModelItem.isHidden = !isSplash
        splashModelItem.title = "Splash Model: \(saved.model ?? "none")"
        fill(splashModelItem, saved.models, saved.model, #selector(chooseSplashModel))
        settingsItem.title = isSplash ? "Edit Splash Settings and Models" : "Edit Server Settings"
        presetsItem.isHidden = isSplash
        portItem.title = "Port: \(saved.port)…"
        keyItem.title = saved.apiKey == nil ? "API Key: none…" : "API Key: set…"
        networkItem.title = saved.isOnNetwork && saved.apiKey == nil
            ? "Allow Local Network Access (no API key!)" : "Allow Local Network Access"
        networkItem.state = saved.isOnNetwork ? .on : .off
    }

    /// Lists choices in an item's submenu, with a tick at the current one.
    private func fill(_ parent: NSMenuItem, _ choices: [String], _ current: String?, _ action: Selector) {
        parent.submenu?.items = choices.map { choice in
            let menuItem = entry(choice, action)
            menuItem.state = choice == current ? .on : .off
            return menuItem
        }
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
        guard let server, server.isRunning else {
            show(nil)
            return
        }
        let config = config
        Task {
            let list = await models(of: config)
            // Another server may have been started while we waited.
            guard server === self.server else { return }
            show(list)
        }
    }

    /// The server's models and their states, or nil while it does not answer.
    private func models(of config: ServerConfig) async -> ModelList? {
        if config.engine == .splash {
            guard let url = config.url("status"),
                  let status = await fetch(SplashStatus.self, url) else { return nil }
            return ModelList(data: [.init(id: config.model ?? "", status: .init(
                value: status.weights.released ? "sleeping" : "loaded"))])
        }
        guard let url = config.url("models"), let props = config.url("props") else { return nil }
        var list = await fetch(ModelList.self, url)
        if list?.data.first?.status == nil, list?.data.isEmpty == false,
           await fetch(Props.self, props)?.is_sleeping == true {
            list?.data[0].status = .init(value: "sleeping")
        }
        return list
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
        guard let id = sender.representedObject as? String else { return }
        // Splash has one model, which it loads again at the next request.
        let (path, body) = config.engine == .splash
            ? ("v1/memory/release", [:]) : ("models/unload", ["model": id])
        guard let url = config.url(path) else { return }
        var unload = request(url)
        unload.httpMethod = "POST"
        unload.timeoutInterval = 30 // Splash may write its cache first
        unload.setValue("application/json", forHTTPHeaderField: "Content-Type")
        unload.httpBody = try? JSONEncoder().encode(body)
        Task {
            let reply = try? await URLSession.shared.data(for: unload)
            if (reply?.1 as? HTTPURLResponse)?.statusCode != 200 {
                alertFromTask("Could not unload the model", "The server may be busy. Try again when it is idle, "
                              + "or see Open Log.")
            }
            refresh()
        }
    }

    /// Updates the menu and icon. No list means the server is stopped or not answering yet.
    private func show(_ reply: ModelList?) {
        let running = server?.isRunning == true
        // The server may have gone while we waited for its reply.
        let list = running ? reply : nil
        let name = config.engine.rawValue
        statusLine.title = !running ? "\(name) is stopped, quit and reopen to retry"
            : list == nil ? "\(name) is starting…"
            : "\(name) is running at \(config.address)"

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
    private func apply(_ key: String, _ value: String?, replacing other: String? = nil,
                       in file: URL? = nil) {
        let file = file ?? saved.engine.configURL
        do {
            createConfigIfMissing()
            if let other { try saveSetting(other, nil, in: file) }
            try saveSetting(key, value, in: file)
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

    /// Whether a choice is already saved and running. If not, choosing it restarts the server.
    private func isCurrent(_ choice: NSMenuItem, _ running: String?) -> Bool {
        choice.state == .on && choice.title == running && server?.isRunning == true
    }

    @objc private func chooseEngine(_ sender: NSMenuItem) {
        if isCurrent(sender, config.engine.rawValue) { return }
        apply("engine", sender.title.lowercased(), in: serverConfigURL)
    }

    @objc private func chooseSplashModel(_ sender: NSMenuItem) {
        if isCurrent(sender, config.model) { return }
        apply("selected", sender.title)
    }

    @objc private func editPort() {
        let current = saved.port
        guard let port = ask("Server port", "Restarting unloads the model.", current),
              port != current else { return }
        guard let number = UInt16(port), number > 0 else {
            alert("Not a port number", "Enter a number from 1 to 65535.")
            return
        }
        // Restarting would end a server that is already there.
        guard listeners(on: String(number)).allSatisfy({ $0 == server?.processIdentifier }) else {
            alert("Port \(number) is in use", "Choose another one.")
            return
        }
        apply("port", String(number))
    }

    @objc private func editKey() {
        let saved = saved
        let variable = saved.engine.keyVariable
        let current = saved.environment[variable] ?? ""
        guard let key = ask("API key", "Clients must send this key. Leave it empty for none. "
                            + "Restarting unloads the model.", current),
              key != current else { return }
        apply("api-key", key.isEmpty ? nil : key, replacing: "env.\(variable)")
    }

    @objc private func toggleNetwork() {
        apply("host", saved.isOnNetwork ? "127.0.0.1" : "0.0.0.0")
    }

    private func serverExited(_ pid: pid_t, _ status: Int32, failed: Bool) {
        refresh()
        // A server we stopped on purpose is no longer `server`.
        if failed && pid == server?.processIdentifier {
            alertFromTask("\(config.engine.rawValue) exited with status \(status)", "See Open Log for details.")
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
        openInTextEditor(saved.engine.configURL)
    }

    @objc private func editPresets() {
        openInTextEditor(saved.presetsURL)
    }
    @objc private func openLog() { openInTextEditor(config.engine.logURL) }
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
let lock = open(serverConfigURL.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
if lock >= 0 && flock(lock, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK {
    fail("LlamaLaunch is already running", code: 0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
