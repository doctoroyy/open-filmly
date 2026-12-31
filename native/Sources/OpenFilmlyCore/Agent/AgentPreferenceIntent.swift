import Foundation

/// 只有明确的长期指令才写入。未命名的口味与排除项分别保存，字幕、设备等可指定键名。
enum AgentPreferenceIntent {
    private static let list = AgentRegex.make(#"^(?:查看|看看|列出|显示)?(?:我的|已保存的?)?(?:长期)?(?:观影)?偏好(?:有哪些|是什么)?[?？]?$"#)
    private static let forget = AgentRegex.make(#"^(?:忘记|忘掉|删除偏好|删除记忆)[:：\s]*(.+)$"#)
    private static let update = AgentRegex.make(#"^(?:把|将|更新|修改)(.+?)(?:改成|改为|换成|设为|为|[:：])(.+)$"#)
    private static let save = AgentRegex.make(#"^(?:记住|记一下|保存偏好)[:：，,\s]*(.+)$"#)
    private static let stable = AgentRegex.make(#"^以后(?:也)?(?:别再?|不要再?|不再|优先|多)(?:给我)?推荐.+"#)
    static let negative = AgentRegex.make("避免|不喜欢|讨厌|不看|不想看|不爱看|不要|排除|(?:别再?|不再|不)(?:给我)?推荐")
    static let clauseBreak = AgentRegex.make(#"[，,。；;\n]|但是?|不过|可是|却"#)
    private static let genre = AgentRegex.make(AgentDiscovery.genres)

    private static func key(_ raw: String) -> String {
        let name = raw.replacingOccurrences(of: #"^我的"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if ["偏好", "长期偏好", "观影偏好", "长期观影偏好"].contains(name) { return "观影偏好" }
        if let type = AgentRegex.allMatches(genre, name).first,
           [type, type + "片", type + "偏好", type + "片偏好"].contains(name) { return "排除" + type }
        return name
    }

    static func route(_ prompt: String) -> AgentLoop.LocalToolRoute? {
        let text = prompt.replacingOccurrences(of: #"^(?:请|帮我)+|[。！!]+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        func command(_ action: String, name: String? = nil, content: String? = nil, mode: String? = nil) -> AgentLoop.LocalToolRoute {
            var args: [String: AnyCodableValue] = ["action": .string(action)]
            if let name { args["key"] = .string(name) }
            if let mode { args["mode"] = .string(mode) }
            if let content { args["content"] = .string(content) }
            return .init(toolName: "remember_preference", arguments: args)
        }
        if AgentRegex.matches(list, text) { return command("list") }
        guard !text.hasSuffix("？"), !text.hasSuffix("?"), !text.hasSuffix("吗") else { return nil }
        if let name = AgentRegex.groups(forget, text)?[1] {
            return command("delete", name: key(name))
        }
        if let parts = AgentRegex.groups(update, text), let name = parts[1], let content = parts[2],
           name.contains("偏好") || name.hasPrefix("排除") {
            let normalized = key(name)
            return command("save", name: normalized, content: content, mode: normalized == "观影偏好" ? "replace" : nil)
        }
        guard let content = AgentRegex.groups(save, text)?[1] ?? (AgentRegex.matches(stable, text) ? text : nil) else { return nil }
        let pair = content.split(maxSplits: 1, whereSeparator: { $0 == "：" || $0 == ":" })
        if pair.count == 2 { return command("save", name: key(String(pair[0])), content: String(pair[1])) }
        let types = AgentRegex.allMatches(genre, content)
        let name = types.count == 1 && !AgentRegex.matches(clauseBreak, content) && AgentRegex.matches(negative, content) ? "排除" + types[0] : "观影偏好"
        return command("save", name: name, content: content, mode: "append")
    }

    static func singleGenre(_ content: String) -> String? {
        let types = Set(AgentRegex.allMatches(genre, content))
        guard types.count == 1, !AgentRegex.matches(clauseBreak, content) else { return nil }
        return types.first
    }

    /// 只从明确偏好中提取类型，避免把“字幕”“设备”等设置当成筛选条件。
    static func genres(_ entries: [AgentMemoryEntry], requested: String) -> (liked: Set<String>, excluded: Set<String>) {
        var liked = Set<String>(), excluded = Set<String>()
        for entry in entries where entry.category == "preference" || entry.category == "rule" {
            guard !["字幕", "音轨", "设备"].contains(where: entry.key.contains) else { continue }
            let clauses = AgentRegex.replacing(clauseBreak, in: entry.content, with: "\n")
            for clause in clauses.components(separatedBy: "\n") {
                let types = AgentRegex.allMatches(genre, clause)
                if entry.key.hasPrefix("排除") || AgentRegex.matches(negative, clause) {
                    excluded.formUnion(types)
                } else if entry.key.contains("偏好") || clause.range(of: "喜欢|偏爱|优先推荐|多推荐", options: .regularExpression) != nil {
                    liked.formUnion(types)
                }
            }
        }
        excluded.remove(requested)
        return (liked, excluded)
    }
}
