import Foundation

struct AccountConfig: Decodable, Equatable {
    enum Kind: String, Decodable { case codex, claude, copilot, command }
    var name: String
    var type: Kind
    var home: String
    var command: String?
    var show: [String]?
}

struct ConfigError: Error, Equatable { var message: String }

let configPath = "~/.config/usage-bar/config.json"

func loadConfig() throws -> [AccountConfig] {
    guard let data = FileManager.default.contents(atPath: (configPath as NSString).expandingTildeInPath) else {
        throw ConfigError(message: "No config found. Create \(configPath) to add your accounts.")
    }
    return try parseConfig(data)
}

func parseConfig(_ data: Data) throws -> [AccountConfig] {
    struct File: Decodable { var accounts: [AccountConfig] }
    let accounts: [AccountConfig]
    do {
        accounts = try JSONDecoder().decode(File.self, from: data).accounts
    } catch let error as DecodingError {
        throw ConfigError(message: "Config error: \(describe(error))")
    }
    guard !accounts.isEmpty else { throw ConfigError(message: "Config error: \"accounts\" is empty.") }
    for account in accounts {
        guard !account.name.isEmpty else { throw ConfigError(message: "Config error: every account needs a name.") }
        guard account.home.hasPrefix("/") || account.home.hasPrefix("~") else {
            throw ConfigError(message: "Config error: \"home\" for \(account.name) must start with / or ~.")
        }
        guard account.show?.isEmpty != true else {
            throw ConfigError(message: "Config error: \"show\" for \(account.name) is empty.")
        }
        guard account.type != .command || account.command?.isEmpty == false else {
            throw ConfigError(message: "Config error: \(account.name) needs a \"command\".")
        }
    }
    guard Set(accounts.map(\.name)).count == accounts.count else {
        throw ConfigError(message: "Config error: account names must be unique.")
    }
    return accounts
}

private func describe(_ error: DecodingError) -> String {
    func place(_ path: [CodingKey]) -> String {
        guard let index = path.compactMap(\.intValue).first else { return "" }
        return " in account \(index + 1)"
    }
    switch error {
    case .keyNotFound(let key, let context):
        return "missing \"\(key.stringValue)\"\(place(context.codingPath))."
    case .typeMismatch(_, let context), .valueNotFound(_, let context):
        return "wrong value for \"\(context.codingPath.last?.stringValue ?? "config")\"\(place(context.codingPath))."
    case .dataCorrupted(let context) where context.codingPath.last?.stringValue == "type":
        return "\"type\"\(place(context.codingPath)) must be codex, claude, copilot, or command."
    default:
        return "the file isn't valid JSON."
    }
}
