import Foundation

public struct APIValue: Codable, Equatable, Sendable {
    public let reviewed: String
    public let total: ValueGroup
    public let devices: [String: ValueGroup]
}

public struct ValueGroup: Codable, Equatable, Sendable {
    public let name: String?
    public let tokens: Int
    public let priced: Int
    public let nano: Int
    public let reference: Int
    public let providers: [ValueGroup]?
    public let models: [ValueGroup]?

    public var dollars: String {
        guard tokens > 0 else { return "$0" }
        guard priced > 0, priced <= tokens, nano >= 0 else { return "—" }
        return nano > 0 && nano < 1_000_000_000 ? "<$1" :
            "$" + ((nano + 500_000_000) / 1_000_000_000).formatted(.number.locale(Locale(identifier: "en_US")))
    }

    public var helpText: String {
        guard priced > 0 || tokens == 0 else { return "暂无可用价格" }
        var lines = ["按标准 API 价格估算，非实际扣款。"]
        if priced < tokens { lines.append("未包含 " + TokenFormat.compact(tokens - priced) + " Token。") }
        if reference > 0 { lines.append("部分历史用量按参考价折算。") }
        return lines.joined(separator: "\n")
    }
}

public enum StatusDisplay: String, CaseIterable {
    case both, tokens, usd

    public var label: String {
        switch self {
        case .both: "Token + 美元"
        case .tokens: "仅 Token"
        case .usd: "仅美元"
        }
    }

    public func title(tokens: String, value: ValueGroup?) -> String {
        switch self {
        case .both: tokens + " · " + (value?.dollars ?? "—")
        case .tokens: tokens
        case .usd: value?.dollars ?? "—"
        }
    }

    public static func load(root: URL) -> StatusDisplay {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("display.json")),
              let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mode = settings["display_mode"] as? String else { return .both }
        return StatusDisplay(rawValue: mode) ?? .both
    }

    public func save(root: URL) throws {
        let file = root.appendingPathComponent("display.json")
        var settings = [String: Any]()
        if FileManager.default.fileExists(atPath: file.path) {
            guard let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            settings = json
        }
        settings["display_mode"] = rawValue
        try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys]).write(to: file, options: .atomic)
    }
}
