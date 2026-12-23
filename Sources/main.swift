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

    var port: String? { value(of: "port") }
    var presetsURL: URL {
        value(of: "models-preset").map { URL(fileURLWithPath: $0) }
            ?? defaultPresetsURL
    }
    /// The binary's name, escaped because pgrep and pkill take a regular expression.
    var processPattern: String {
        NSRegularExpression.escapedPattern(for: URL(fileURLWithPath: binary).lastPathComponent)
    }

    private func value(of key: String) -> String? {
        guard let index = arguments.firstIndex(of: "--" + key),
              index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    /// `key = value` becomes `--key value`, a bare `key` becomes `--key`,
    /// and `env.NAME = value` sets an environment variable.
    static func load() throws -> ServerConfig {
        var config = ServerConfig()
        let text = try String(contentsOf: configURL, encoding: .utf8)
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }

            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            let key = parts[0]
            var value = parts.count > 1 ? parts[1] : nil
            // A half-written line is ignored, leaving the server's default.
            if key.isEmpty || value == "" { continue }
            // Only a leading ~/ is expanded, so URLs and JSON pass through untouched.
            if let path = value, path.hasPrefix("~/") {
                value = fileURL(String(path.dropFirst(2))).path
            }

            if key == "binary" {
                if let value { config.binary = value }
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
    // Only the default location: a mistyped custom path should still be reported.
    if (try? ServerConfig.load())?.presetsURL.path == defaultPresetsURL.path,
       !files.fileExists(atPath: defaultPresetsURL.path) {
        try? files.createDirectory(at: defaultPresetsURL.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
        try? Data("; Model presets for llama-server.\n".utf8).write(to: defaultPresetsURL)
    }
}

@discardableResult
func run(_ tool: String, _ arguments: [String]) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    do { try process.run() } catch { return -1 }
    process.waitUntilExit()
    return process.terminationStatus
}

func isRunning(_ config: ServerConfig) -> Bool {
    run("/usr/bin/pgrep", ["-x", config.processPattern]) == 0
}

func stopServer(_ config: ServerConfig) {
    run("/usr/bin/pkill", ["-x", config.processPattern])
}

/// Whether the server ended on its own with an error, as opposed to being told to quit.
func failed(_ process: Process) -> Bool {
    if process.terminationReason == .uncaughtSignal {
        return ![SIGTERM, SIGINT].contains(process.terminationStatus)
    }
    return process.terminationStatus != 0
}

/// Starts the server with its output going to the log. It keeps running if the app quits.
@discardableResult
func startServer(_ config: ServerConfig,
                 onExit: (@Sendable (_ status: Int32, _ failed: Bool) -> Void)? = nil) throws -> Process {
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
    process.terminationHandler = { onExit?($0.terminationStatus, failed($0)) }
    try process.run()
    return process
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var toggleItem = NSMenuItem()
    private var stopRequested = false
    /// Until when a server that was told to stop is shown as stopping.
    private var stoppingUntil = Date.distantPast

    /// The llama.cpp logo, tinted by macOS to match the menu bar.
    private let icon: NSImage? = {
        let image = Bundle.main.image(forResource: "llama")
        image?.size = NSSize(width: 16, height: 16)
        image?.isTemplate = true
        image?.accessibilityDescription = "llama"
        return image
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        createConfigIfMissing()

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(statusLine)
        toggleItem = entry("Start", #selector(toggle))
        menu.addItem(toggleItem)
        menu.addItem(.separator())
        menu.addItem(entry("Edit Server Settings", #selector(editSettings)))
        menu.addItem(entry("Edit Model Presets", #selector(editPresets)))
        menu.addItem(entry("Open Log", #selector(openLog)))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit LlamaLaunch",
                     action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        item.menu = menu
        item.button?.image = icon

        refresh()
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
    }

    func menuNeedsUpdate(_ menu: NSMenu) { refresh() }

    private func entry(_ title: String, _ action: Selector) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
        menuItem.target = self
        return menuItem
    }

    private func refresh() {
        let config = (try? ServerConfig.load()) ?? ServerConfig()
        let running = isRunning(config)
        let port = config.port.map { " on port \($0)" } ?? ""
        if !running { stoppingUntil = .distantPast }
        let stopping = Date() < stoppingUntil
        statusLine.title = stopping ? "llama is stopping…"
            : running ? "llama is running\(port)" : "llama is stopped"
        toggleItem.title = running ? "Stop" : "Start"
        // A second signal makes llama-server quit abruptly. No action greys the item out.
        toggleItem.action = stopping ? nil : #selector(toggle)

        item.button?.appearsDisabled = !running
        item.button?.toolTip = statusLine.title
    }

    @objc private func toggle() {
        do {
            let config = try ServerConfig.load()
            if isRunning(config) {
                stopRequested = true
                stoppingUntil = Date(timeIntervalSinceNow: 10)
                stopServer(config)
            } else {
                stopRequested = false
                try startServer(config) { [weak self] status, failed in
                    Task { @MainActor in self?.serverExited(status, failed: failed) }
                }
            }
        } catch {
            alert("Could not start or stop llama", error.localizedDescription)
        }
        refresh()
    }

    private func serverExited(_ status: Int32, failed: Bool) {
        refresh()
        if failed && !stopRequested {
            alert("llama-server exited with status \(status)", "See Open Log for details.")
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
        openInTextEditor(((try? ServerConfig.load()) ?? ServerConfig()).presetsURL)
    }
    @objc private func openLog() { openInTextEditor(logURL) }
}

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(code)
}

// Command-line use: LlamaLaunch --status | --start | --stop | --print-command
if let command = CommandLine.arguments.dropFirst().first, command.hasPrefix("--") {
    createConfigIfMissing()
    do {
        let config = try ServerConfig.load()
        switch command {
        case "--status":
            print(isRunning(config) ? "running" : "stopped")
        case "--start":
            if !isRunning(config) {
                let server = try startServer(config)
                Thread.sleep(forTimeInterval: 1) // long enough to catch a bad option
                if !server.isRunning && failed(server) {
                    fail("llama-server exited with status \(server.terminationStatus), see \(logURL.path)",
                         code: 1)
                }
            }
        case "--stop":
            stopServer(config)
        case "--print-command":
            print(([config.binary] + config.arguments).joined(separator: "\n"))
        default:
            fail("unknown option \(command)", code: 2)
        }
    } catch {
        fail(error.localizedDescription, code: 1)
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
