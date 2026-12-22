import Foundation

struct Limit: Codable, Equatable {
    var label: String
    var left: Double
    var resetsAt: Date?
    var blocksAccount = true
}

struct Account: Codable, Equatable {
    var name: String
    var limits: [Limit] = []
    var checkedAt: Date?
    var error: String?

    /// The icon shows the weekly limit, or the lowest one for accounts without it.
    var iconLevel: Double? {
        limits.first { $0.label == "Week" }?.left
            ?? limits.filter(\.blocksAccount).map(\.left).min()
            ?? limits.map(\.left).min()
    }
}

struct ResetEvent: Equatable {
    var title: String
    var body: String
}

struct FetchError: Error { var message: String }

func fetch(_ entry: AccountConfig) -> Account {
    do {
        let home = (entry.home as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: home) else { throw FetchError(message: "\(entry.home) not found") }
        let limits = switch entry.type {
        case .codex: try fetchCodex(home: home)
        case .claude: try fetchClaude(home: home)
        case .copilot: try fetchCopilot(home: home)
        case .command: try fetchCommand(entry.command ?? "", home: home)
        }
        guard !limits.isEmpty else { throw FetchError(message: "No limits reported. Is it signed in?") }
        return Account(name: entry.name, limits: try choose(entry.show, from: limits), checkedAt: Date())
    } catch {
        return Account(name: entry.name, error: (error as? FetchError)?.message ?? error.localizedDescription)
    }
}

func choose(_ show: [String]?, from limits: [Limit]) throws -> [Limit] {
    guard let show else { return limits }
    let chosen = show.compactMap { name in limits.first { $0.label.lowercased() == name.lowercased() } }
    guard !chosen.isEmpty else {
        throw FetchError(message: "Nothing to show. Available: \(limits.map(\.label).joined(separator: ", "))")
    }
    return chosen
}

private let homePath = NSHomeDirectory()

private func fetchCodex(home: String) throws -> [Limit] {
    let tool = try Tool("codex", ["app-server"], extraEnv: ["CODEX_HOME": home])
    defer { tool.stop() }
    tool.send(["id": 1, "method": "initialize",
               "params": ["clientInfo": ["name": "usage-bar", "version": "1.0"]]])
    _ = try tool.reply { $0["id"] as? Int == 1 }
    tool.send(["method": "initialized"])
    tool.send(["id": 2, "method": "account/rateLimits/read"])
    let reply = try tool.reply { $0["id"] as? Int == 2 }
    if let error = reply["error"] as? [String: Any] {
        let message = error["message"] as? String ?? "Codex returned an error"
        throw FetchError(message: message.contains("error sending request") ? "Can't connect" : message)
    }
    return parseCodex(reply["result"] as? [String: Any] ?? [:])
}

private func fetchClaude(home: String) throws -> [Limit] {
    // Claude Code looks signed out if CLAUDE_CONFIG_DIR is set to its own default.
    let isDefault = URL(filePath: home).standardizedFileURL.path == "\(homePath)/.claude"
    let tool = try Tool("claude", ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
                                   "--verbose", "--no-session-persistence", "--strict-mcp-config",
                                   "--setting-sources", ""],
                        extraEnv: isDefault ? [:] : ["CLAUDE_CONFIG_DIR": home])
    defer { tool.stop() }
    tool.send(["type": "control_request", "request_id": "usage",
               "request": ["subtype": "get_usage", "skip_behaviors": true]])
    let reply = try tool.reply { $0["type"] as? String == "control_response" }
    let response = reply["response"] as? [String: Any] ?? [:]
    guard response["subtype"] as? String == "success" else {
        throw FetchError(message: response["error"] as? String ?? "Claude returned an error")
    }
    return parseClaude(response["response"] as? [String: Any] ?? [:])
}

private func fetchCopilot(home: String) throws -> [Limit] {
    let tool = try Tool("gh", ["api", "copilot_internal/user"], extraEnv: ["GH_CONFIG_DIR": home])
    guard let result = try JSONSerialization.jsonObject(with: tool.readAll()) as? [String: Any] else { return [] }
    return parseCopilot(result)
}

private func fetchCommand(_ command: String, home: String) throws -> [Limit] {
    try parseCommand(Tool(path: "/bin/sh", ["-c", command], folder: home).readAll())
}

func parseCommand(_ data: Data) throws -> [Limit] {
    guard let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
        throw FetchError(message: "Command didn't print a JSON list")
    }
    return try items.map { item in
        guard let label = item["label"] as? String, let left = number(item["left"]) else {
            throw FetchError(message: "Command output needs label and left")
        }
        return Limit(label: label, left: min(100, max(0, left)), resetsAt: isoDate(item["resetsAt"]))
    }
}

func parseCopilot(_ user: [String: Any]) -> [Limit] {
    let quotas = user["quota_snapshots"] as? [String: Any] ?? [:]
    return [("completions", "Code"), ("chat", "Chat"), ("premium_interactions", "Month")].compactMap { key, label in
        guard let quota = quotas[key] as? [String: Any], quota["unlimited"] as? Bool != true,
              let entitlement = number(quota["entitlement"]), entitlement > 0,
              let left = number(quota["percent_remaining"]) else { return nil }
        return Limit(label: label, left: min(100, max(0, left)), resetsAt: isoDate(user["quota_reset_date_utc"]))
    }
}

func parseCodex(_ result: [String: Any]) -> [Limit] {
    let limits = result["rateLimits"] as? [String: Any] ?? [:]
    return ["primary", "secondary"].compactMap { key in
        guard let window = limits[key] as? [String: Any], let used = number(window["usedPercent"]) else { return nil }
        let minutes = Int(number(window["windowDurationMins"]) ?? (key == "primary" ? 300 : 10080))
        return Limit(label: windowLabel(minutes), left: remaining(used),
                     resetsAt: number(window["resetsAt"]).map { Date(timeIntervalSince1970: $0) })
    }
}

func parseClaude(_ usage: [String: Any]) -> [Limit] {
    let rates = usage["rate_limits"] as? [String: Any] ?? [:]
    func window(_ key: String, _ label: String) -> Limit? {
        guard let value = rates[key] as? [String: Any], let used = number(value["utilization"]) else { return nil }
        return Limit(label: label, left: remaining(used), resetsAt: isoDate(value["resets_at"]))
    }
    let models: [Limit] = (rates["limits"] as? [[String: Any]] ?? []).compactMap { item in
        guard item["kind"] as? String == "weekly_scoped", let used = number(item["percent"]),
              let scope = item["scope"] as? [String: Any], let model = scope["model"] as? [String: Any],
              let name = model["display_name"] as? String else { return nil }
        return Limit(label: name, left: remaining(used), resetsAt: isoDate(item["resets_at"]), blocksAccount: false)
    }
    return [window("five_hour", "5h")].compactMap { $0 } + models + [window("seven_day", "Week")].compactMap { $0 }
}

func resetEvents(old: Account, new: Account, now: Date = Date()) -> [ResetEvent] {
    new.limits.compactMap { limit in
        guard let before = old.limits.first(where: { $0.label == limit.label }),
              limit.left - before.left >= 10 else { return nil }
        let early = before.resetsAt.map { $0.timeIntervalSince(now) > 300 } ?? false
        let kind = ["5h": "5-hour", "Week": "weekly", "Month": "monthly"][limit.label] ?? limit.label
        return ResetEvent(title: "\(new.name) \(kind) limit reset\(early ? " early" : "")",
                          body: "\(percent(limit.left)) left, up from \(percent(before.left)).")
    }
}

func percent(_ value: Double) -> String { "\(Int(value.rounded()))%" }

func countdown(to date: Date?, now: Date = Date()) -> String? {
    guard let date else { return nil }
    let minutes = Int(date.timeIntervalSince(now) / 60)
    if minutes < 1 { return "now" }
    if minutes < 60 { return "\(minutes)m" }
    if minutes < 1440 { return "\(minutes / 60)h \(minutes % 60)m" }
    return "\(minutes / 1440)d \(minutes % 1440 / 60)h"
}

private func remaining(_ used: Double) -> Double { min(100, max(0, 100 - used)) }
private func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

private func windowLabel(_ minutes: Int) -> String {
    if minutes == 10080 { return "Week" }
    return minutes < 1440 ? "\(minutes / 60)h" : "\(minutes / 1440)d"
}

private func isoDate(_ value: Any?) -> Date? {
    guard let text = value as? String else { return nil }
    let formatter = ISO8601DateFormatter()
    if let date = formatter.date(from: text) { return date }
    formatter.formatOptions.insert(.withFractionalSeconds)
    return formatter.date(from: text)
}

final class Tool {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let name: String
    private var buffer = Data()

    private static let folders = ["\(homePath)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]

    convenience init(_ name: String, _ arguments: [String], extraEnv: [String: String] = [:]) throws {
        guard let path = Self.folders.map({ "\($0)/\(name)" }).first(where: FileManager.default.isExecutableFile) else {
            throw FetchError(message: "\(name) command not found")
        }
        let support = URL.applicationSupportDirectory.appending(path: "UsageBar")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try self.init(path: path, arguments, folder: support.path, extraEnv: extraEnv)
    }

    init(path: String, _ arguments: [String], folder: String, extraEnv: [String: String] = [:]) throws {
        name = (path as NSString).lastPathComponent
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.currentDirectoryURL = URL(filePath: folder)
        process.environment = ["HOME": homePath, "USER": NSUserName(), "TMPDIR": NSTemporaryDirectory(),
                               "LANG": "en_US.UTF-8",
                               "PATH": (Self.folders + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")]
            .merging(extraEnv) { $1 }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { [weak self] in self?.stop() }
    }

    func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        try? input.fileHandleForWriting.write(contentsOf: data + Data("\n".utf8))
    }

    func reply(where matches: ([String: Any]) -> Bool) throws -> [String: Any] {
        while true {
            while let end = buffer.firstIndex(of: 10) {
                let line = Data(buffer[..<end])
                buffer = Data(buffer[buffer.index(after: end)...])
                if let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any], matches(message) {
                    return message
                }
            }
            let chunk = output.fileHandleForReading.availableData
            guard !chunk.isEmpty else { throw FetchError(message: "\(name) didn't answer") }
            buffer.append(chunk)
        }
    }

    func readAll() throws -> Data {
        try? input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw FetchError(message: name == "sh" ? "Command failed" : "\(name) failed. Is it signed in?") }
        return data
    }

    func stop() { if process.isRunning { process.terminate() } }
}
