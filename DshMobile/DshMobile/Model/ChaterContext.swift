import Foundation

/// One line of the material read from the Session when the companion opened.
///
/// A tool call arrives complete — name, arguments, result, status — because it
/// is part of what happened and the person may want to discuss it. What the
/// companion lacks is not the record but the ability: its toolset is empty, so
/// nothing it says can be mistaken for something it did.
struct ChaterEntry: Decodable, Equatable {
    /// The event that produced this entry, when the bridge knew it.
    ///
    /// Null for the assistant message still being generated: it has no event yet.
    let seq: Int?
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
    /// Whether the bridge shortened this call's arguments or output.
    ///
    /// Long output is clamped before it reaches the phone, because the whole
    /// transcript is re-sent before every question and an unbounded one stalled
    /// the chat. The flag exists so the companion says the log was cut rather
    /// than claiming the log contains nothing.
    let truncated: Bool?

    /// Whether the whole output was shed to keep the transcript within budget.
    ///
    /// Distinct from `truncated`: the middle was cut there, while here the entire
    /// result is gone and only the call's name and status survive.
    let dropped: Bool?

    /// The text used when building a prompt, preferring visible text.
    var material: String {
        if let text, !text.isEmpty { return text }
        if let reasoning, !reasoning.isEmpty { return reasoning }
        return ""
    }

    /// A stable identity for this entry across reads.
    ///
    /// `seq` alone will not do: the assistant message being generated has no
    /// event to point at, and when the turn commits, the same words come back
    /// with a `seq`. Keying on `seq` would report that message twice — once as
    /// it streamed, once as it was committed. The fingerprint uses the content
    /// instead, which is identical either way, so a commit is not new material.
    ///
    /// `hashValue` is deliberately avoided: Swift seeds it per process, so a
    /// fingerprint written to storage would stop matching after a relaunch and
    /// every entry would look new. This is a plain FNV-1a digest for that reason.
    var fingerprint: String {
        let payload = [
            role,
            text ?? "",
            reasoning ?? "",
            name ?? "",
            arguments ?? "",
            status ?? "",
            result ?? "",
            reason ?? "",
            truncated == true ? "cut" : "",
        ].joined(separator: "\u{1f}")
        var digest: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in payload.utf8 {
            digest ^= UInt64(byte)
            digest = digest &* 0x0000_0100_0000_01b3
        }
        return "\(role):\(String(digest, radix: 16))"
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
/// The first read is a snapshot: it is what the companion was opened against.
/// After that the Session keeps moving, so before each question the app reads it
/// again and appends only the entries that moved — the conversation reads as the
/// opening snapshot, then the questions asked about it, then whatever the agent
/// did next, then the next question.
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
        lines.append("- 你对那个主会话有一份**持续更新的记忆**，不是一次性的快照。")
        lines.append("")
        lines.append("关于这份记忆，请这样理解：")
        lines.append("- 每次用户发来新消息，应用都会在提问前重新读取主会话，把这段时间主 Agent 新做的事情追加进来，以「【主 Agent 新进展】」开头。")
        lines.append("- 所以你的记忆会随着对话一轮一轮**增长**：后面看到的永远比前面新。这是你**自己记忆的延续**，不是别人塞给你的提示。")
        lines.append("- 请把这当作用户与你共享的、会持续更新的事实依据。回答时把它当作你知道的最新情况，而不是「我只看到一个旧版本」。")
        lines.append("- 相对地，两次更新之间主 Agent 仍在继续工作，那部分你还不知道。若用户的问法需要更新的信息而你的记忆里没有，就说明你手上的记忆停在哪个时间点，请用户再发一条消息让记忆刷新，不要靠猜测填补。")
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
        lines.append("以下是这份记忆的起点，即主会话到目前为止的上下文（包含完整的工具调用记录）：")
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
        rendered()
    }

    /// Every fingerprint, in order, for recording what has been delivered.
    /// @returns one fingerprint per entry.
    var fingerprints: [String] {
        entries.map { $0.fingerprint }
    }

    /// The entries that appeared or changed since a previous read.
    ///
    /// The companion is opened once and then keeps its own conversation while
    /// the agent works on. Re-sending the whole transcript before every question
    /// would repeat what the model already read and drown the new material; this
    /// returns only what moved, which is what gets appended as one block.
    ///
    /// A changed entry is reported again rather than merged: a tool that has now
    /// finished, or an assistant message that has finished generating, is a new
    /// fact even though its identity is unchanged.
    /// @param delivered - fingerprints handed over on the previous sends.
    /// @returns the entries not yet delivered, in transcript order.
    func freshEntries(since delivered: [String]) -> [ChaterEntry] {
        let known = Set(delivered)
        return entries.filter { !known.contains($0.fingerprint) }
    }

    /// Render entries as one block for appending to a conversation.
    ///
    /// This is the same rendering used for the opening snapshot, so appended
    /// material reads like the transcript it came from rather than like a
    /// separate kind of message.
    /// @param entries - the entries to render; defaults to all of them.
    /// @returns the rendered block, empty when there is nothing to render.
    func rendered(entries: [ChaterEntry]? = nil) -> String {
        let chosen = entries ?? self.entries
        return chosen.map { Self.render($0) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Render one entry.
    /// @param entry - the entry to render.
    /// @returns the rendered block, or an empty string when it has no content.
    static func render(_ entry: ChaterEntry) -> String {
        switch entry.role {
        case "user":
            let text = entry.text ?? ""
            return text.isEmpty ? "" : "【用户】\(text)"
        case "assistant":
            var body = entry.text ?? ""
            if body.isEmpty { body = entry.reasoning ?? "" }
            if body.isEmpty { return "" }
            let suffix = entry.partial == true ? "（生成中，可能不完整）" : ""
            return "【助手】\(body)\(suffix)"
        case "notice":
            let text = entry.text ?? ""
            return text.isEmpty ? "" : "【系统提示】\(text)"
        case "tool":
            return renderTool(entry)
        default:
            return ""
        }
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
        if entry.dropped == true {
            lines.append("（这次调用的输出因为整段对话过长已被省略，只保留了调用名和状态）")
        } else if entry.truncated == true {
            // 输出被截断过就必须说明，否则模型会以为日志本来就这么长，
            // 进而断言「日志里没有相关记录」。
            lines.append("（这次调用的参数或结果过长，中间部分已被省略）")
        }
        if entry.isRunningTool {
            lines.append("（这次调用仍在运行中，尚未返回结果）")
        }
        return lines.joined(separator: "\n")
    }
}
