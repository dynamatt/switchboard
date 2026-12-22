import Foundation

public struct ServiceConfig: Identifiable, Equatable {
    public var id: String { name }
    public let name: String
    public let command: String
    /// Page opened by the browser button (http/https only).
    public let url: URL?
    /// Folder the command runs in, with `~` expanded. Defaults to the home folder.
    public let workingDirectory: String
    public let environment: [String: String]
    public let autostart: Bool

    public init(name: String, command: String, url: URL? = nil, workingDirectory: String = NSHomeDirectory(),
                environment: [String: String] = [:], autostart: Bool = false) {
        self.name = name
        self.command = command
        self.url = url
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.autostart = autostart
    }
}

public struct ConfigError: LocalizedError, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
    public var errorDescription: String? { message }
}

public enum SwitchboardConfig {
    static let allowedKeys: Set<String> = ["name", "command", "url", "port", "cwd", "env", "autostart"]

    public static func parse(_ text: String, homeDirectory: String = NSHomeDirectory()) throws -> [ServiceConfig] {
        let root = try YAML.parse(text)
        if root == .null { return [] }
        guard case .mapping = root else { throw ConfigError("The file must start with \"services:\"") }
        guard let list = root["services"] else { throw ConfigError("Missing \"services:\" list") }
        if list == .null { return [] }
        guard case .sequence(let items) = list else {
            throw ConfigError("\"services\" must be a list (each entry starts with \"- \")")
        }

        var services: [ServiceConfig] = []
        for (offset, item) in items.enumerated() {
            let service = try parseService(item, number: offset + 1, home: homeDirectory)
            if services.contains(where: { $0.name == service.name }) {
                throw ConfigError("Two services are named \"\(service.name)\"")
            }
            services.append(service)
        }
        return services
    }

    private static func parseService(_ node: YAMLNode, number: Int, home: String) throws -> ServiceConfig {
        guard case .mapping(let pairs) = node else {
            throw ConfigError("Service \(number) must be a set of \"key: value\" lines")
        }
        let label = node["name"].flatMap(scalar).map { "\"\($0)\"" } ?? "\(number)"
        func fail(_ message: String) -> ConfigError { ConfigError("Service \(label): \(message)") }

        if let unknown = pairs.first(where: { !allowedKeys.contains($0.key) }) {
            let known = allowedKeys.sorted().joined(separator: ", ")
            throw fail("unknown key \"\(unknown.key)\" (expected one of: \(known))")
        }
        guard let name = node["name"].flatMap(scalar), !name.isEmpty else { throw fail("missing \"name\"") }
        guard let command = node["command"].flatMap(scalar), !command.isEmpty else {
            throw fail("missing \"command\"")
        }

        var url: URL?
        if let raw = node["url"].flatMap(scalar) {
            guard let parsed = URL(string: raw), ["http", "https"].contains(parsed.scheme?.lowercased() ?? ""),
                  parsed.host != nil else {
                throw fail("\"url\" must start with http:// or https://")
            }
            url = parsed
        }
        if let raw = node["port"].flatMap(scalar) {
            guard url == nil else { throw fail("use either \"url\" or \"port\", not both") }
            guard let port = Int(raw), (1...65535).contains(port) else {
                throw fail("\"port\" must be a number from 1 to 65535")
            }
            url = URL(string: "http://localhost:\(port)")
        }

        var directory = home
        if let raw = node["cwd"].flatMap(scalar), !raw.isEmpty {
            if raw == "~" { directory = home }
            else if raw.hasPrefix("~/") { directory = home + raw.dropFirst(1) }
            else { directory = raw }
        }

        var environment: [String: String] = [:]
        switch node["env"] {
        case nil, .null?: break
        case .mapping(let vars)?:
            for pair in vars {
                switch pair.value {
                case .null: environment[pair.key] = ""
                case .scalar(let value): environment[pair.key] = value
                default: throw fail("env value for \"\(pair.key)\" must be text")
                }
            }
        default: throw fail("\"env\" must be a set of KEY: value pairs")
        }

        var autostart = false
        if let raw = node["autostart"].flatMap(scalar) {
            switch raw.lowercased() {
            case "true", "yes", "on": autostart = true
            case "false", "no", "off": autostart = false
            default: throw fail("\"autostart\" must be true or false")
            }
        }

        return ServiceConfig(name: name, command: command, url: url, workingDirectory: directory,
                             environment: environment, autostart: autostart)
    }

    private static func scalar(_ node: YAMLNode) -> String? {
        if case .scalar(let value) = node { return value }
        return nil
    }

    /// Written to disk the first time Switchboard runs.
    public static let sample = """
    # Switchboard services. Save this file and the menu updates automatically.
    #
    # Each service needs a name and a command. Optional keys:
    #   port: 8000                       adds a browser button for http://localhost:8000; green once it answers
    #   url: http://localhost:8000/docs  same, with a custom address (use instead of port)
    #   cwd: ~/projects/site             folder to run the command in (default: your home folder)
    #   env: { DEBUG: "1" }              extra environment variables
    #   autostart: true                  start when Switchboard launches
    #
    # Commands run in your login shell, so your usual PATH applies.
    # Quote a value if it contains " #" or starts with a special character.

    services:
      - name: Python web server
        command: python3 -m http.server 8000
        port: 8000

    """
}
