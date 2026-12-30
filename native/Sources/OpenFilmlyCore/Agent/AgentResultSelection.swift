import Foundation

/// 只接受完整的序号指令。片名中的数字、季数和集数仍交给普通意图解析处理。
struct AgentResultSelection {
    private static let command = AgentRegex.make(
        #"^(?:请)?(?:帮我)?(播放|打开|收藏|取消收藏)\s*第\s*([0-9]+|[一二两三四五六七八九十]+)\s*[部个项](?:吧)?[。！!]?$"#
    )
    private static let numerals = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十",
                                         "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十"]
    let action: String
    let position: Int

    init?(_ prompt: String) {
        guard let parts = AgentRegex.groups(Self.command, prompt),
              let verb = parts[1], let number = parts[2] else { return nil }
        action = verb
        position = Self.ordinal(number)
    }

    private static func ordinal(_ number: String) -> Int {
        if let decimal = Int(number) { return decimal }
        if number == "两" { return 2 }
        return numerals.firstIndex(of: number) ?? 0
    }

    func route(in cards: [AgentResultItem]) -> AgentLoop.LocalToolRoute? {
        guard position > 0, position <= cards.count,
              let id = cards[position - 1].mediaId, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        if action.hasSuffix("收藏") {
            return .init(toolName: "toggle_favorite", arguments: ["mediaId": .string(id), "favorite": .bool(action == "收藏")])
        }
        let metadata = cards[position - 1].metadata
        var args: [String: AnyCodableValue] = ["mediaId": .string(id)]
        for key in ["seasonNumber", "episodeNumber", "startMs"] {
            if let value = metadata[key].flatMap(Int.init) { args[key] = .int(value) }
        }
        if let episodeId = metadata["episodeId"] { args["episodeId"] = .string(episodeId) }
        if metadata["fromStart"] == "true" { args["fromStart"] = .bool(true) }
        return .init(toolName: "play_media", arguments: args)
    }
}
