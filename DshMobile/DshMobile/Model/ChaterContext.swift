import Foundation

/// One line of the material read from the Session when the companion opened.
///
/// A tool call arrives complete — name, arguments, result, status — because it
/// is part of what happened and the person may want to discuss it. What the
/// companion lacks is not the record but the ability: its toolset is empty, so
/// nothing it says can be mistaken for something it did.
struct ChaterEntry: Decodable, Equatable {
    /// `user`, `assistant`, `notice`, or `tool`.
    let role: String
    /// The visible text. Empty for a tool call.
    let text: String?
    /// The model's reasoning, when the Session recorded any.
    let reasoning: String?
    /// Whether this is the assistant message still being generated.
    let partial: Bool?
    /// The tool's name, for a `tool` entry.
    let name: String?
    /// The arguments the tool was called with.
    let arguments: String?
    /// `running`, `done`, or `error`.
    let status: String?
    /// What the tool returned.
    let result: String?
    /// Why it failed, when it did.
    let reason: String?

    /// The text used when building a prompt, preferring visible text.
    var material: String {
        if let text, !text.isEmpty { return text }
        if let reasoning, !reasoning.isEmpty { return reasoning }
        return ""
    }

    /// Whether this entry is a tool that has not finished.
    var isRunningTool: Bool {
        role == "tool" && status == "running"
    }

    /// The status label in Chinese.
    var statusLabel: String {
        switch status {
        case "running": return "运行中"
        case "done": return "已完成"
        case "error": return "失败"
        default: return "未知"
        }
    }
}

/// How much was read.
struct ChaterStats: Decodable, Equatable {
    let messages: Int?
    let toolCalls: Int?
    /// Always zero now that tool calls are kept in full; retained so the app
    /// still decodes a payload from an older bridge without failing.
    let droppedToolCalls: Int?
    let runningTools: Int?

    /// The message count, defaulting to zero.
    var messageCount: Int { messages ?? 0 }

    /// The tool call count, defaulting to zero.
    var toolCount: Int { toolCalls ?? 0 }

    /// The dropped tool count, defaulting to zero.
    var droppedCount: Int { droppedToolCalls ?? 0 }

    /// The running tool count, defaulting to zero.
    var runningCount: Int { runningTools ?? 0 }

    /// One line describing the agent's state, for the header.
    var statusLine: String {
        if runningCount > 0 { return "主 Agent 正在工作 · \(runningCount) 个工具运行中" }
        return "主 Agent 空闲"
    }
}

/// The Session material the companion was opened with.
///
/// This is a snapshot: the companion never re-reads the Session, so a long
/// conversation cannot drift out of step with the agent's turn.
struct ChaterContext: Decodable, Equatable {
    let sessionId: String
    let title: String?
    let entries: [ChaterEntry]
    let stats: ChaterStats

    /// Decode a payload, filling in what a bridge may omit.
    /// @param decoder - the decoder to read from.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = (try? container.decode(String.self, forKey: .sessionId)) ?? ""
        title = try? container.decode(String.self, forKey: .title)
        entries = (try? container.decode([ChaterEntry].self, forKey: .entries)) ?? []
        stats = (try? container.decode(ChaterStats.self, forKey: .stats)) ?? ChaterStats(
            messages: 0,
            toolCalls: 0,
            droppedToolCalls: 0,
            runningTools: 0
        )
    }

    /// Memberwise construction, used by the offline checks.
    init(sessionId: String, title: String?, entries: [ChaterEntry], stats: ChaterStats) {
        self.sessionId = sessionId
        self.title = title
        self.entries = entries
        self.stats = stats
    }

    enum CodingKeys: String, CodingKey {
        case sessionId
        case title
        case entries
        case stats
    }

    /// The title to show, falling back when the Session is untitled.
    var displayTitle: String {
        guard let title, !title.trimmingCharacters(in: .whitespaces).isEmpty else {
            return "当前会话"
        }
        return title
    }

    /// Build the system prompt that explains the situation to the companion.
    ///
    /// The prompt separates two things that are easy to conflate: the record of
    /// what tools did, which the companion has in full, and the ability to call
    /// one, which it does not have at all. Stating both plainly is what stops
    /// the model from either refusing to discuss a command or offering to run
    /// it.
    /// @returns the system message text.
    var systemPrompt: String {
        var lines: [String] = []
        lines.append("你是一个伴聊助手（Chater），正在与用户聊天。")
        lines.append("")
        lines.append("重要背景，请务必理解：")
        lines.append("- 用户的主 Agent 正在另一台电脑上工作，它会继续完成任务。")
        lines.append("- 你现在看到的是那个主会话的完整上下文快照，用于让你了解情况。")
        lines.append("")
        lines.append("关于工具，请注意这两件事是分开的：")
        lines.append("- 你**能看到**工具调用的完整记录：工具名、参数、返回结果、成功或失败。这些属于已发生的事情，你可以正常引用、分析、解释。")
        lines.append("- 你**自己没有任何工具**：你的工具列表是空的。你不能执行命令、读写文件、联网搜索或修改任何东西。")
        lines.append("- 所以你可以讨论「那次 bash 调用为什么失败」，但不能说「我来跑一下看看」。")
        lines.append("- 不要自称正在执行操作，不要承诺替主 Agent 做事，也不要编造工具结果。")
        lines.append("- 主 Agent 的工作由它自己继续，你只需要陪用户聊天、回答问题、帮他理清思路。")
        if stats.runningCount > 0 {
            lines.append("")
            lines.append("当前主 Agent 有 \(stats.runningCount) 个工具调用正在运行中，尚未返回结果。")
            lines.append("如果用户问起进度，据实说明它还在跑，不要编造结果。")
        }
        let partials = entries.filter { $0.role == "assistant" && $0.partial == true }
        if !partials.isEmpty {
            lines.append("")
            lines.append("注意：下面最后一段助手内容仍在生成中，可能是半句话。")
        }
        lines.append("")
        lines.append("以下是主会话的上下文（包含完整的工具调用记录）：")
        return lines.joined(separator: "\n")
    }

    /// Render the entries as one transcript block.
    ///
    /// Roles are labelled because the companion receives a single block rather
    /// than a real multi-turn history: pretending it is a conversation would
    /// make the model answer the old user turns again. Tool calls are rendered
    /// with their arguments and output for the same reason a log is quoted to a
    /// colleague — without them there is nothing specific to talk about.
    /// @returns the rendered transcript.
    var transcriptBlock: String {
        var lines: [String] = []
        for entry in entries {
            switch entry.role {
            case "user":
                let text = entry.text ?? ""
                if !text.isEmpty { lines.append("【用户】\(text)") }
            case "assistant":
                var body = entry.text ?? ""
                if body.isEmpty { body = entry.reasoning ?? "" }
                if body.isEmpty { continue }
                let suffix = entry.partial == true ? "（生成中，可能不完整）" : ""
                lines.append("【助手】\(body)\(suffix)")
            case "notice":
                let text = entry.text ?? ""
                if !text.isEmpty { lines.append("【系统提示】\(text)") }
            case "tool":
                lines.append(Self.renderTool(entry))
            default:
                continue
            }
        }
        return lines.joined(separator: "\n\n")
    }

    /// Render one tool call as a labelled block.
    /// @param entry - the tool entry.
    /// @returns the rendered block.
    private static func renderTool(_ entry: ChaterEntry) -> String {
        var lines: [String] = []
        let name = entry.name ?? "tool"
        lines.append("【工具调用】\(name)（状态：\(entry.statusLabel)）")
        if let arguments = entry.arguments, !arguments.isEmpty {
            lines.append("参数：\(arguments)")
        }
        if let result = entry.result, !result.isEmpty {
            lines.append("结果：\(result)")
        }
        if let reason = entry.reason, !reason.isEmpty {
            lines.append("失败原因：\(reason)")
        }
        if entry.isRunningTool {
            lines.append("（这次调用仍在运行中，尚未返回结果）")
        }
        return lines.joined(separator: "\n")
    }
}
