import Cocoa
import WebKit

let resources = Bundle.main.resourceURL!
let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Relay")
let settings = support.appendingPathComponent("connections.json")

// The first entry is the active connection. Leave the old single-cluster file intact.
func readConnections() throws -> [[String: Any]] {
    let files = FileManager.default
    if files.fileExists(atPath: settings.path) {
        let data = try Data(contentsOf: settings)
        guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !list.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return list
    }
    let legacy = support.appendingPathComponent("config.json")
    let source = files.fileExists(atPath: legacy.path) ? legacy : resources.appendingPathComponent("config.example.json")
    guard let profile = try JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any]
        else { throw CocoaError(.fileReadCorruptFile) }
    return [profile]
}

// Keep the Kafka process and all blocking pipe reads on one serial queue.
final class KafkaWorker {
    private let config: [String: Any]
    private let queue = DispatchQueue(label: "relay.kafka")
    private var process = Process()
    private var input = Pipe()
    private var output = Pipe()

    init(_ config: [String: Any]) {
        self.config = config
    }

    deinit {
        // EOF ends the Rust reader, including when it runs under docker run -i.
        try? input.fileHandleForWriting.close()
    }

    private func start() throws {
        process = Process()
        input = Pipe()
        output = Pipe()
        if let network = config["dockerNetwork"] as? String {
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
            process.environment = env
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["docker", "run", "--rm", "-i", "--pull=never",
                                 "--network", network, "relay-kafka:local"]
        } else {
            process.executableURL = Bundle.main.executableURL!.deletingLastPathComponent()
                .appendingPathComponent("relay-kafka")
        }
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        try send(config)
    }

    private func send(_ value: Any) throws {
        var line = try JSONSerialization.data(withJSONObject: value)
        line.append(10)
        try input.fileHandleForWriting.write(contentsOf: line)
    }

    func request(_ body: Any, reply: @escaping (Any?, String?) -> Void) {
        queue.async { [self] in
            do {
                if !process.isRunning { try start() }
                try send(body)
                var data = Data()
                while data.last != 10 {
                    let bytes = output.fileHandleForReading.availableData
                    if bytes.isEmpty {
                        DispatchQueue.main.async {
                            reply(nil, "Kafka client stopped. Check Connections, Docker and the selected network.")
                        }
                        return
                    }
                    data.append(bytes)
                }
                let text = String(decoding: data, as: UTF8.self)
                DispatchQueue.main.async { reply(text, nil) }
            } catch {
                DispatchQueue.main.async { reply(nil, error.localizedDescription) }
            }
        }
    }
}

final class Relay: NSObject, NSApplicationDelegate, WKScriptMessageHandlerWithReply {
    private var includeNightlies: Bool {
        get { UserDefaults.standard.bool(forKey: "includeNightlies") }
        set { UserDefaults.standard.set(newValue, forKey: "includeNightlies") }
    }
    private var connections: [[String: Any]] = []
    private var worker: KafkaWorker!
    private var view: WKWebView!
    private var window: NSWindow!

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            connections = try readConnections()
            worker = KafkaWorker(connections[0])
        } catch {
            // Keep the connection editor available if the previous settings can't be read.
            connections = []
        }
        let bar = NSMenu()
        func menu(_ name: String) -> NSMenu {
            let item = NSMenuItem()
            let menu = NSMenu(title: name)
            bar.addItem(item)
            item.submenu = menu
            return menu
        }
        let app = menu("Relay")
        app.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Relay", action: #selector(NSApp.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Relay", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
        let edit = menu("Edit")
        for (title, key) in [("Cut","x"), ("Copy","c"), ("Paste","v"), ("Select All","a")] {
            edit.addItem(withTitle: title, action: Selector(key == "a" ? "selectAll:" : title.lowercased() + ":"), keyEquivalent: key)
        }
        let windowMenu = menu("Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.mainMenu = bar

        let config = WKWebViewConfiguration()
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "kafka")
        config.websiteDataStore = .nonPersistent()
        view = WKWebView(frame: .zero, configuration: config)
        view.allowsBackForwardNavigationGestures = true
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 850),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Relay — Kafka"
        window.contentView = view
        window.minSize = NSSize(width: 720, height: 500)
        window.center()
        window.setFrameAutosaveName("Relay")
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let web = resources.appendingPathComponent("web")
        view.loadFileURL(web.appendingPathComponent("index.html"), allowingReadAccessTo: web)
    }

    @objc func checkForUpdates() {
        guard window.attachedSheet == nil else { return }
        let progress = NSAlert()
        progress.messageText = "Checking for updates…"
        progress.addButton(withTitle: "Cancel")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as! String
        let nightly = Bundle.main.object(forInfoDictionaryKey: "RelayNightlyTag") as? String
        let task = Task { @MainActor in
            let result = await UpdateCheck.check(installed: version, installedNightly: nightly, includeNightlies: includeNightlies)
            guard window.attachedSheet === progress.window else { return }
            window.endSheet(progress.window)
            let alert = NSAlert()
            alert.messageText = result.title
            alert.informativeText = result.message
            if result.update != nil { alert.addButton(withTitle: "Install and Restart") }
            alert.addButton(withTitle: result.update == nil ? "OK" : "Later")
            alert.beginSheetModal(for: window) { [self] response in
                if response == .alertFirstButtonReturn, let update = result.update {
                    install(update)
                }
            }
        }
        progress.beginSheetModal(for: window) { _ in task.cancel() }
    }

    private func install(_ update: RelayUpdate) {
        let progress = NSAlert()
        progress.messageText = "Downloading and verifying Relay…"
        let cancel = progress.addButton(withTitle: "Cancel")
        let task = Task { @MainActor in
            do {
                try await RelayUpdate.install(over: Bundle.main.bundleURL) { directory in
                    let app = try await update.download(into: directory)
                    guard window.attachedSheet === progress.window else { throw CancellationError() }
                    cancel.isEnabled = false
                    return app
                } launch: { app in
                    let config = NSWorkspace.OpenConfiguration()
                    config.createsNewApplicationInstance = true
                    _ = try await NSWorkspace.shared.openApplication(at: app, configuration: config)
                }
                window.endSheet(progress.window)
                NSApp.terminate(nil)
            } catch {
                guard window.attachedSheet === progress.window else { return }
                window.endSheet(progress.window)
                let alert = NSAlert()
                alert.messageText = "Couldn’t install the update"
                alert.informativeText = error.localizedDescription
                alert.beginSheetModal(for: window, completionHandler: nil)
            }
        }
        progress.beginSheetModal(for: window) { _ in task.cancel() }
    }

    @objc func openSettings() {
        view.evaluateJavaScript("openConnections()")
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame,
              message.frameInfo.request.url?.isFileURL == true,
              message.frameInfo.request.url?.path == resources.appendingPathComponent("web/index.html").path,
              let body = message.body as? [String: Any] else {
            return replyHandler(nil, "Only Relay can access Kafka.")
        }
        switch body["command"] as? String {
        case "settings":
            replyHandler(["profiles": connections, "includeNightlies": includeNightlies], nil)
        case "setIncludeNightlies":
            guard let enabled = body["enabled"] as? Bool else { return replyHandler(nil, "Invalid update setting.") }
            includeNightlies = enabled
            replyHandler(true, nil)
        case "test":
            guard let profile = body["profile"] as? [String: Any] else {
                return replyHandler(nil, "Missing connection.")
            }
            KafkaWorker(profile).request(["command": "cluster"], reply: replyHandler)
        case "save":
            guard let list = body["profiles"] as? [[String: Any]], let active = list.first else {
                return replyHandler(nil, "Keep at least one connection.")
            }
            do {
                let data = try JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .sortedKeys])
                try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
                try data.write(to: settings, options: .atomic)
                if (connections.first as NSDictionary?)?.isEqual(to: active) != true {
                    worker = KafkaWorker(active)
                }
                connections = list
                replyHandler(true, nil)
            } catch {
                replyHandler(nil, error.localizedDescription)
            }
        default:
            guard let worker else { return replyHandler(nil, "Open Connections to set up Kafka.") }
            worker.request(body, reply: replyHandler)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

umask(0o077)
signal(SIGPIPE, SIG_IGN)
let app = NSApplication.shared
let delegate = Relay()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
