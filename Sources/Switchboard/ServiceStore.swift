#if canImport(AppKit)
import AppKit
import Darwin
import ServiceManagement
import SwitchboardCore

enum RunState: Equatable {
    case stopped
    /// Process started; waiting for its `port` or `url` to answer.
    case starting(since: Date)
    case running(since: Date)
    case stopping
    case failed(String)

    var isRunning: Bool { if case .running = self { return true } else { return false } }
    var isStarting: Bool { if case .starting = self { return true } else { return false } }
    var isActive: Bool { isRunning || isStarting || self == .stopping }
}

/// Owns the config, the child processes and their state. Used only from the main thread.
final class ServiceStore: ObservableObject {
    @Published private(set) var services: [ServiceConfig] = []
    @Published private(set) var states: [String: RunState] = [:]
    @Published private(set) var configError: String?

    let configURL: URL
    let logsURL: URL

    private struct Child {
        let pid: pid_t
        let source: DispatchSourceProcess
    }

    private var children: [String: Child] = [:]
    private var readinessChecks: [String: Task<Void, Never>] = [:]
    private var pendingRestarts: Set<String> = []
    private var configuredNames: Set<String> = []
    private var watchers: [DispatchSourceFileSystemObject] = []
    private var reloadScheduled = false

    /// Sample data for README screenshots. Reads and writes nothing on disk.
    init(preview services: [ServiceConfig], states: [String: RunState]) {
        configURL = URL(fileURLWithPath: "/dev/null")
        logsURL = FileManager.default.temporaryDirectory
        self.services = services
        self.states = states
    }

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        configURL = home.appendingPathComponent(".config/switchboard/services.yaml")
        logsURL = home.appendingPathComponent("Library/Logs/Switchboard", isDirectory: true)
        createConfigIfMissing()
        reload()
    }

    func state(of service: ServiceConfig) -> RunState { states[service.name] ?? .stopped }
    var runningCount: Int { states.values.filter(\.isActive).count }

    // MARK: Config

    func reload() {
        defer { watchConfig() }
        do {
            let text = try String(contentsOf: configURL, encoding: .utf8)
            let loaded = try SwitchboardConfig.parse(text)
            configuredNames = Set(loaded.map(\.name))
            // Services removed from the file stay listed while they are still running.
            let orphans = services.filter { !configuredNames.contains($0.name) && children[$0.name] != nil }
            services = loaded + orphans
            configError = nil
        } catch {
            configError = error.localizedDescription
        }
    }

    private func createConfigIfMissing() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: configURL.path) else { return }
        try? fm.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        fm.createFile(atPath: configURL.path, contents: Data(SwitchboardConfig.sample.utf8),
                      attributes: [.posixPermissions: 0o600])
    }

    /// Reloads when the file is saved. Watches the folder too, because many editors save by replacing the file.
    private func watchConfig() {
        watchers.forEach { $0.cancel() }
        watchers = []
        let targets: [(String, DispatchSource.FileSystemEvent)] = [
            (configURL.deletingLastPathComponent().path, .write),
            (configURL.path, [.write, .extend, .delete, .rename]),
        ]
        for (path, events) in targets {
            let fd = Darwin.open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: events, queue: .main)
            source.setEventHandler { [weak self] in self?.scheduleReload() }
            source.setCancelHandler { Darwin.close(fd) }
            source.resume()
            watchers.append(source)
        }
    }

    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.reloadScheduled = false
            self?.reload()
        }
    }

    // MARK: Start and stop

    func startAutostartServices() {
        services.filter(\.autostart).forEach(start)
    }

    func startAll() { services.forEach(start) }
    func stopAll() { services.forEach(stop) }

    func start(_ service: ServiceConfig) {
        guard children[service.name] == nil else { return }
        do {
            let pid = try spawn(service)
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { [weak self] in self?.reap(service.name, pid: pid) }
            children[service.name] = Child(pid: pid, source: source)
            if let url = service.url {
                states[service.name] = .starting(since: Date())
                waitUntilServing(service.name, pid: pid, url: url)
            } else {
                states[service.name] = .running(since: Date())
            }
            source.resume()
            // Covers a process that exited before the source was armed.
            DispatchQueue.main.async { [weak self] in self?.reap(service.name, pid: pid) }
        } catch {
            states[service.name] = .failed(error.localizedDescription)
        }
    }

    /// Sends SIGTERM to the service's whole process group, then SIGKILL after 5 seconds.
    func stop(_ service: ServiceConfig) {
        guard let child = children[service.name], states[service.name] != .stopping else { return }
        states[service.name] = .stopping
        Darwin.kill(-child.pid, SIGTERM)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.children[service.name]?.pid == child.pid { Darwin.kill(-child.pid, SIGKILL) }
        }
    }

    func restart(_ service: ServiceConfig) {
        if children[service.name] != nil {
            pendingRestarts.insert(service.name)
            stop(service)
        } else {
            start(service)
        }
    }

    private func reap(_ name: String, pid: pid_t) {
        guard let child = children[name], child.pid == pid else { return }
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == 0 || (result == -1 && errno != ECHILD) { return }  // still running

        child.source.cancel()
        children[name] = nil
        readinessChecks.removeValue(forKey: name)?.cancel()
        Darwin.kill(-pid, SIGTERM)  // clean up anything the shell left behind in its group

        let signal = status & 0x7f
        let code = (status >> 8) & 0xff
        if states[name] == .stopping || (result == pid && signal == 0 && code == 0) {
            states[name] = .stopped
        } else if result == pid {
            states[name] = .failed(signal == 0 ? "Exited with code \(code)" : "Ended by signal \(signal)")
        } else {
            states[name] = .stopped
        }

        if pendingRestarts.remove(name) != nil, let service = services.first(where: { $0.name == name }) {
            start(service)
        } else if !configuredNames.contains(name) {
            services.removeAll { $0.name == name }  // was removed from the config while running
            states[name] = nil
        }
    }

    // MARK: Readiness

    /// Polls the service's `port` or `url` until it answers, then turns the service green.
    private func waitUntilServing(_ name: String, pid: pid_t, url: URL) {
        readinessChecks[name]?.cancel()
        readinessChecks[name] = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let ready = await Self.isServing(url)
                guard let self, self.children[name]?.pid == pid, self.states[name]?.isStarting == true else { return }
                if ready {
                    self.states[name] = .running(since: Date())
                    self.readinessChecks[name] = nil
                    return
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    private static let probeSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 10  // a dev server may take a while to build the first page
        return URLSession(configuration: config)
    }()

    /// One GET request. Returns as soon as the response headers arrive, without downloading the page.
    private static func isServing(_ url: URL) async -> Bool {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        do {
            let (bytes, response) = try await probeSession.bytes(for: request, delegate: NoRedirects.shared)
            bytes.task.cancel()
            guard let http = response as? HTTPURLResponse else { return true }
            return Readiness.isReady(statusCode: http.statusCode)
        } catch let error as URLError {
            return Readiness.isReady(error: error.code)
        } catch {
            return false
        }
    }

    /// A redirect is an answer: don't follow it (it may point to a login page on another host).
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        static let shared = NoRedirects()
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    /// Called when the app quits: stop everything and wait briefly, so nothing is left running.
    func terminateAll() {
        var remaining = children.values.map(\.pid)
        remaining.forEach { Darwin.kill(-$0, SIGTERM) }
        let deadline = Date().addingTimeInterval(3)
        while !remaining.isEmpty && Date() < deadline {
            remaining.removeAll { pid in
                var status: Int32 = 0
                return waitpid(pid, &status, WNOHANG) != 0
            }
            usleep(50_000)
        }
        remaining.forEach { Darwin.kill(-$0, SIGKILL) }
    }

    // MARK: Spawning

    private struct SpawnError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private func spawn(_ service: ServiceConfig) throws -> pid_t {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: service.workingDirectory, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw SpawnError("Folder not found: \(service.workingDirectory)")
        }

        let logFD = try openLog(for: service)
        defer { Darwin.close(logFD) }

        var environment = ProcessInfo.processInfo.environment
        service.environment.forEach { environment[$0.key] = $0.value }
        let shell = environment["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
        // A login shell picks up PATH from ~/.zprofile (Homebrew, pyenv, nvm and so on).
        let arguments = [shell, "-l", "-c", service.command]
        let envStrings = environment.map { "\($0.key)=\($0.value)" }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Own process group (so stop reaches every child), default signals, and no inherited file descriptors.
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT
        posix_spawnattr_setflags(&attributes, Int16(flags))
        posix_spawnattr_setpgroup(&attributes, 0)
        var defaultSignals = sigset_t()
        sigfillset(&defaultSignals)
        posix_spawnattr_setsigdefault(&attributes, &defaultSignals)
        var noMask = sigset_t()
        sigemptyset(&noMask)
        posix_spawnattr_setsigmask(&attributes, &noMask)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, logFD, 1)
        posix_spawn_file_actions_adddup2(&actions, logFD, 2)
        posix_spawn_file_actions_addchdir_np(&actions, service.workingDirectory)

        var pid: pid_t = 0
        let result = withCStrings(arguments) { argv in
            withCStrings(envStrings) { envp in
                posix_spawn(&pid, shell, &actions, &attributes, argv, envp)
            }
        }
        guard result == 0 else {
            throw SpawnError("Could not run \(shell): \(String(cString: strerror(result)))")
        }
        return pid
    }

    private func withCStrings<R>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) -> R) -> R {
        let pointers = strings.map { strdup($0) } + [nil]
        defer { pointers.forEach { free($0) } }
        return body(pointers)
    }

    // MARK: Logs

    func logURL(for service: ServiceConfig) -> URL {
        let safe = service.name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return logsURL.appendingPathComponent(String(safe) + ".log")
    }

    /// Opens the service's log for appending. Private to the user; rotated at 10 MB.
    private func openLog(for service: ServiceConfig) throws -> Int32 {
        let fm = FileManager.default
        try fm.createDirectory(at: logsURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = logURL(for: service)
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 10_000_000 {
            let previous = url.deletingPathExtension().appendingPathExtension("1.log")
            try? fm.removeItem(at: previous)
            try? fm.moveItem(at: url, to: previous)
        }
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw SpawnError("Could not open log file: \(String(cString: strerror(errno)))")
        }
        fchmod(fd, 0o600)
        let header = "\n=== \(Date().formatted(date: .abbreviated, time: .standard)) · \(service.command)\n"
        _ = header.withCString { Darwin.write(fd, $0, strlen($0)) }
        return fd
    }

    // MARK: Finder, browser and login item

    func openInBrowser(_ service: ServiceConfig) {
        if let url = service.url { NSWorkspace.shared.open(url) }
    }

    func openLog(_ service: ServiceConfig) {
        let url = logURL(for: service)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)  // Console.app by default
        } else {
            revealLogs()
        }
    }

    func revealLogs() {
        try? FileManager.default.createDirectory(at: logsURL, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        NSWorkspace.shared.open(logsURL)
    }

    func openConfig() {
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        if NSWorkspace.shared.urlForApplication(toOpen: configURL) == nil {
            NSWorkspace.shared.open([configURL], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(configURL)
        }
    }

    var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            configError = "Launch at login: \(error.localizedDescription)"
        }
        objectWillChange.send()
    }
}
#endif
