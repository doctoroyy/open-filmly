import Foundation

/// 仅在当前在线轮次中使用。模型只能引用上一条回复和本轮成功工具提供的影片。
struct AgentTurnTools: Sendable {
    private var cards: [String: AgentResultItem] = [:]
    private var hasProposedCollection = false

    init(previous: [AgentResultItem]) {
        register(previous)
    }

    private mutating func register(_ items: [AgentResultItem]) {
        for item in items {
            guard let id = item.mediaId, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            cards[id] = item
        }
    }

    mutating func record(_ result: AgentToolOutcome) {
        if result.success {
            register(result.resultItems)
            if result.plan != nil { hasProposedCollection = true }
        }
    }

    static let definitions: [AgentToolDefinition] = {
        func strings(_ max: Int, _ description: String) -> AnyCodableValue {
            .object([
                "type": .string("array"), "items": .object(["type": .string("string")]),
                "minItems": .int(1), "maxItems": .int(max), "description": .string(description),
            ])
        }
        func tool(_ name: String, _ label: String, _ description: String,
                  _ fields: [String: AnyCodableValue], _ required: [String]) -> AgentToolDefinition {
            AgentToolDefinition(
                name: name, displayName: label, description: description,
                parametersSchema: [
                    "type": .string("object"), "properties": .object(fields),
                    "required": .array(required.map(AnyCodableValue.string)),
                ], isWriteProposal: name == "propose_smart_collection"
            )
        }
        let ids = strings(50, "按展示顺序列出已核实且不重复的影片 ID")
        let text: AnyCodableValue = .object(["type": .string("string")])
        return AgentToolbox.definitions.filter { $0.name != "propose_smart_collection" } + [
            tool("update_task_plan", "调整任务步骤", "说明或修订当前任务的执行步骤、当前步骤序号和原因。仅限本轮，不执行操作。", [
                "steps": strings(8, "按顺序列出 1 至 8 个简短步骤"),
                "current": .object(["type": .string("integer"), "minimum": .int(1), "maximum": .int(8)]),
                "reason": text,
            ], ["steps", "current", "reason"]),
            tool("present_selection", "展示选片结果", "选定最终展示的影片与顺序，替代中间检索结果。", [
                "mediaIds": ids,
            ], ["mediaIds"]),
            tool("propose_smart_collection", "生成智能合集方案", "仅为用户要求的片单生成待审批方案，按已核实的影片 ID 顺序预览。", [
                "collectionName": text, "query": text, "mediaIds": ids,
            ], ["collectionName", "mediaIds"]),
        ]
    }()

    static func handles(_ name: String) -> Bool {
        name == "update_task_plan" || name == "present_selection" || name == "propose_smart_collection"
    }

    private func strings(_ field: AnyCodableValue?, maximum: Int) -> [String]? {
        guard case .array(let raw)? = field, (1...maximum).contains(raw.count) else { return nil }
        var result: [String] = []
        for value in raw {
            guard case .string(let text) = value, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            result.append(text)
        }
        return result
    }

    func invoke(_ name: String, args: [String: AnyCodableValue], toolbox: AgentToolbox) async -> AgentToolOutcome {
        func reject(_ message: String) -> AgentToolOutcome {
            AgentToolOutcome(success: false, summary: message, output: ["error": .string("invalid_turn_arguments")])
        }
        if name == "update_task_plan" {
            guard let steps = strings(args["steps"], maximum: 8),
                  steps.allSatisfy({ $0.count <= 120 }),
                  case .int(let current)? = args["current"], (1...steps.count).contains(current),
                  case .string(let reason)? = args["reason"], !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return reject("请提供 1 至 8 个步骤（每步不超过 120 字）、从 1 开始的有效步骤编号及调整原因。")
            }
            return AgentToolOutcome(
                success: true, summary: "第 \(current)/\(steps.count) 步：\(steps[current - 1]) · \(reason)",
                output: ["steps": .array(steps.map(AnyCodableValue.string)), "current": .int(current), "reason": .string(reason)]
            )
        }
        guard let ids = strings(args["mediaIds"], maximum: 50), Set(ids).count == ids.count,
              ids.allSatisfy({ cards[$0] != nil }) else {
            return reject("请仅使用本轮工具或上轮卡片返回的 1 至 50 个不重复影片 ID，先核实再提交。")
        }
        if name == "present_selection" {
            for id in ids {
                guard !Task.isCancelled, let media = try? await toolbox.mediaRepository.findById(id) else {
                    return reject("所选影片已失效，请重新搜索并核对。")
                }
                if media.title != cards[id]?.title {
                    return reject("候选片名已变化，请重新搜索并核对。")
                }
            }
            return AgentToolOutcome(
                success: true, summary: "已选定 \(ids.count) 部影片",
                output: ["mediaIds": .array(ids.map(AnyCodableValue.string)), "count": .int(ids.count)],
                resultItems: ids.compactMap { cards[$0] }
            )
        }
        if hasProposedCollection {
            return reject("已有待审批片单，不要重复提交。")
        }
        guard case .string(let title)? = args["collectionName"], !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return reject("请提供片单名称。")
        }
        let result = await toolbox.invoke("propose_smart_collection", arguments: args)
        guard result.success, let plan = result.plan else { return result }
        let preview = plan.preview.compactMap(\.mediaId)
        var output = result.output
        output["mediaIds"] = .array(preview.map(AnyCodableValue.string))
        return AgentToolOutcome(success: true, summary: result.summary, output: output,
                                resultItems: preview.compactMap { cards[$0] }, plan: plan)
    }

    static func recovery(_ name: String, result: AgentToolOutcome) -> String? {
        if !result.success { return "工具执行失败。核对参数并换一种方法，只使用用户授权的备选条件。仍无法完成时说明限制，不能声称成功。" }
        if ["search_library", "recommend_media", "search_dialogue", "list_collections", "list_sources"].contains(name),
           result.output["count"] == .int(0) {
            return "结果为空。请检查条件并修订步骤，只有用户明确允许时才能放宽条件。不得编造结果或宣称已完成。"
        }
        return nil
    }
}
