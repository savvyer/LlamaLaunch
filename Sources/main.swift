import AppKit

let home = FileManager.default.homeDirectoryForCurrentUser
let configURL: URL = {
    if let path = ProcessInfo.processInfo.environment["LLAMALAUNCH_CONFIG"] {
        return URL(fileURLWithPath: path)
    }
    return home.appendingPathComponent(".config/llama/server.ini")
}()
let presetsURL = home.appendingPathComponent(".config/llama/models.user.ini")
let logURL: URL = {
    if let path = ProcessInfo.processInfo.environment["LLAMALAUNCH_LOG"] {
        return URL(fileURLWithPath: path)
    }
    return home.appendingPathComponent("Library/Logs/llama-server.log")
}()

struct ServerConfig {
    var binary = "/opt/homebrew/bin/llama-server"
    var arguments: [String] = []
    var port: String?

    var processName: String { URL(fileURLWithPath: binary).lastPathComponent }

    /// `key = value` becomes `--key value`, a bare `key` becomes `--key`.
    static func load() throws -> ServerConfig {
        var config = ServerConfig()
        let text = try String(contentsOf: configURL, encoding: .utf8)
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }

            let parts = line.split(separator: "=", maxSplits: 1)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            let key = parts[0]
            var value = parts.count > 1 ? parts[1] : nil
            if let v = value, v.hasPrefix("~/") {
                value = home.path + v.dropFirst(1)
            }

            if key == "binary" {
                if let value { config.binary = value }
                continue
            }
            config.arguments.append("--" + key)
            if let value { config.arguments.append(value) }
            if key == "port" { config.port = value }
        }
        return config
    }
}

/// Copies the bundled example on first run so there is always a file to edit.
func createConfigIfMissing() {
    let files = FileManager.default
    guard !files.fileExists(atPath: configURL.path),
          let example = Bundle.main.url(forResource: "server.ini", withExtension: "example")
    else { return }
    try? files.createDirectory(at: configURL.deletingLastPathComponent(),
                               withIntermediateDirectories: true)
    try? files.copyItem(at: example, to: configURL)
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
    run("/usr/bin/pgrep", ["-x", config.processName]) == 0
}

func stopServer(_ config: ServerConfig) {
    run("/usr/bin/pkill", ["-x", config.processName])
}

/// Starts the server with its output going to the log. It keeps running if the app quits.
func startServer(_ config: ServerConfig,
                 onExit: (@Sendable (Process) -> Void)? = nil) throws {
    FileManager.default.createFile(atPath: logURL.path, contents: nil)
    let log = try FileHandle(forWritingTo: logURL)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: config.binary)
    process.arguments = config.arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = log
    process.standardError = log
    process.terminationHandler = onExit
    try process.run()
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var toggleItem = NSMenuItem()
    private var stopRequested = false

    /// The llama.cpp logo, tinted by macOS to match the menu bar.
    private let icon: NSImage? = {
        let image = Bundle.main.url(forResource: "llama", withExtension: "svg")
            .flatMap { NSImage(contentsOf: $0) }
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
        menu.addItem(entry("Quit LlamaLaunch", #selector(quit)))
        item.menu = menu

        refresh()
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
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
        statusLine.title = running ? "llama is running\(port)" : "llama is stopped"
        toggleItem.title = running ? "Stop" : "Start"

        item.button?.image = icon
        item.button?.appearsDisabled = !running
        item.button?.toolTip = statusLine.title
    }

    @objc private func toggle() {
        do {
            let config = try ServerConfig.load()
            if isRunning(config) {
                stopRequested = true
                stopServer(config)
            } else {
                stopRequested = false
                try startServer(config) { [weak self] process in
                    let status = process.terminationStatus
                    Task { @MainActor in self?.serverExited(status) }
                }
            }
        } catch {
            alert("Could not start or stop llama", error.localizedDescription)
        }
        refresh()
    }

    private func serverExited(_ status: Int32) {
        refresh()
        if status != 0 && !stopRequested {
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
        run("/usr/bin/open", ["-t", url.path])
    }

    @objc private func editSettings() {
        createConfigIfMissing()
        openInTextEditor(configURL)
    }

    @objc private func editPresets() { openInTextEditor(presetsURL) }
    @objc private func openLog() { openInTextEditor(logURL) }
    @objc private func quit() { NSApp.terminate(nil) }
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
            if !isRunning(config) { try startServer(config) }
        case "--stop":
            stopServer(config)
        case "--print-command":
            print(([config.binary] + config.arguments).joined(separator: "\n"))
        default:
            FileHandle.standardError.write(Data("unknown option \(command)\n".utf8))
            exit(2)
        }
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
