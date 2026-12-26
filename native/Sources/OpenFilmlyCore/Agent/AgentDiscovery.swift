import Foundation

/// 把明确的筛选条件与用于排序的口味词分开。带书名号的片名不拆词。
enum AgentDiscovery {
    private static let genres = "科幻|悬疑|犯罪|惊悚|恐怖|动作|喜剧|爱情|动画|冒险|奇幻|剧情|战争|历史|家庭|音乐|西部|纪录"

    /// 仅处理明确针对上一轮的筛选，不能把无法理解的追问变成全库操作。
    static func refinement(_ prompt: String) -> [String: AnyCodableValue]? {
        guard let prefix = prompt.range(of: #"^(?:(?:这几部|这些|上面这些)(?:里|中)(?:面)?[，, ]*|其中)?(?:只保留|只要|只看|筛出)\s*"#, options: .regularExpression) else { return nil }
        let filters = parse(String(prompt[prefix.upperBound...]))
        guard !filters.isEmpty, filters["query"] == nil else { return nil }
        return filters
    }

    static func parse(_ input: String, recommendation: Bool = false, stripIntent: Bool = true) -> [String: AnyCodableValue] {
        var args: [String: AnyCodableValue] = [:]
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        @discardableResult
        func take(_ pattern: String) -> String? {
            let regex = AgentRegex.make(pattern, caseInsensitive: true)
            guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range, in: text),
                  let value = Range(match.range(at: match.numberOfRanges > 1 ? 1 : 0), in: text) else { return nil }
            let result = String(text[value])
            text.removeSubrange(range)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return result
        }

        let title = take(#"[《「“"](.+?)[》」”"]"#)
        if stripIntent { take(#"^(?:请|帮我|给我|我想看|想看|我想|想要|推荐|找一下|找找|查找|找|搜索|搜一下|查一下|有没有|关于|今晚看|看什么|片荒|一下|recommend\b|search\b|find\b|\s)+"#) }
        if let count = take(#"(\d{1,2}|[一二两三四五六七八九十几])\s*部"#), count != "几" {
            let digits = Array("零一二三四五六七八九十")
            if let limit = Int(count) ?? count.first.flatMap({ digits.firstIndex(of: $0 == "两" ? "二" : $0) }) {
                args["limit"] = .int(limit)
            }
        }
        if take(#"不要看过|排除看过|未观看过|未观看|还没看过|没看过|没看|未看过|未看|unwatched\b"#) != nil {
            args["unwatchedOnly"] = .bool(true)
        }
        let rating = take(#"(?<![\d.])(?:评分|至少|不低于)?\s*(10|[1-9](?:\.\d+)?)\s*分(?!钟)(?:以上|及以上|起)?"#)
        let high = take("高评分|高分")
        if let rating, let minimum = Double(rating) { args["minRating"] = .double(minimum) }
        else if high != nil { args["minRating"] = .double(8) }

        if let rawYear = take(#"((?:19|20)\d{2})年"#), let year = Int(rawYear) {
            if take("以前|之前|及以前") == nil { args["minYear"] = .int(year) }
            if take("以后|之后|以来|及以后") == nil { args["maxYear"] = .int(year) }
        }
        if !recommendation {
            if take(#"最近加入|新加入|新入库|recently\s*added"#) != nil { args["sortBy"] = .string("recent") }
            else if args["unwatchedOnly"] != nil || args["minRating"] != nil { args["sortBy"] = .string("rating") }
        }
        if let excluded = take(#"(?:不要|排除|不想看|不看)\s*(\#(genres))(?:片)?"#) {
            args["excludeGenre"] = .string(excluded)
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " ，。？！?!,"))
        if let genre = take(#"(\#(genres))(?=片|电影|电视剧|剧集|剧$|的|\s|$)"#) {
            args["genre"] = .string(genre)
        }
        if take("电视剧|剧集|^的*剧$") != nil { args["mediaType"] = .string("tv") }
        else if take("电影|^的*片$") != nil { args["mediaType"] = .string("movie") }
        let rest = title ?? text.trimmingCharacters(in: CharacterSet(charactersIn: " 的，。？?吧"))
        if !rest.isEmpty { args[recommendation ? "preference" : "query"] = .string(rest) }
        return args
    }
}
