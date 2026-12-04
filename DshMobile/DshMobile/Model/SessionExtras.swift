import Foundation

// MARK: - 会话扩展数据

/// 一个会话正在推进的目标。
///
/// 字段全部可选：桥接插件在宿主没有目标服务时会把整个 `goal` 置为 null，
/// 而宿主有服务但某一项缺失时，只留空该项，不会凭空补值。
struct SessionGoal: Decodable {
    /// 目标正文。
    let objective: String?
    /// 宿主的原始状态值，例如 `active`、`paused`、`completed`。
    let status: String?
    /// 已经进行的轮次。
    let rounds: Int?
    /// 轮次上限；没有上限时为空。
    let maxRounds: Int?
}

/// 模型计划中的一条待办。
struct SessionTodo: Decodable {
    /// 待办正文。
    let content: String
    /// `pending`、`in_progress` 或 `completed`。
    let status: String
}

/// 会话对上下文窗口的占用情况。
struct SessionContextUsage: Decodable {
    /// 已经压在上下文里的 token 数。
    let pressureTokens: Int?
    /// 当前模型的上下文窗口大小。
    let contextWindow: Int?

    /// 已用比例。
    ///
    /// 只做除法，不做截断：调用方决定超限时怎么显示。窗口为 0 或负数时
    /// 无法定义比例，按缺失处理，避免除零得到无穷大。
    /// @returns 已用比例；任一数值缺失或窗口非正时返回 nil。
    var fraction: Double? {
        guard let pressureTokens, let contextWindow, contextWindow > 0 else { return nil }
        return Double(pressureTokens) / Double(contextWindow)
    }

    /// 百分比文案。
    /// @returns 形如 `37%` 的文案；无法计算时返回 `—`。
    var percentText: String {
        guard let fraction else { return "—" }
        return "\(Int((fraction * 100).rounded()))%"
    }
}

/// `GET /api/session/:id/extras` 的响应。
///
/// 三段彼此独立：一个只用过待办、没设过目标的会话，仍然会带回 `todos`。
struct SessionExtrasPayload: Decodable {
    /// 目标，没用过目标功能时为 nil。
    let goal: SessionGoal?
    /// 待办列表，没用过待办功能时为 nil。
    let todos: [SessionTodo]?
    /// 上下文占用，读不到用量信息时为 nil。
    let context: SessionContextUsage?

    /// 这个会话是否完全没有可展示的扩展数据。
    ///
    /// 空数组等同于没有待办：桥接插件读不到列表时会回空数组而不是 null，
    /// 对面板来说两者都是“没有内容”。
    /// @returns 三段都为空时返回 true。
    var isEmpty: Bool {
        goal == nil && (todos?.isEmpty ?? true) && context == nil
    }
}

// MARK: - 命令与后台任务

/// 宿主接受的一条对话命令。
struct HarnessCommand: Decodable {
    /// 命令名，例如 `compact`。
    let name: String
    /// 命令用途说明，宿主未提供时为空。
    let description: String?
}

/// `GET /api/session/:id/commands` 的响应。
struct CommandsPayload: Decodable {
    /// 这个会话可用的命令。
    let items: [HarnessCommand]
}

/// 宿主在后台运行的一个任务。
struct HarnessJob: Decodable, Identifiable {
    /// 任务身份。
    let id: String
    /// 任务类型，例如 `bash`。
    let kind: String?
    /// 宿主的原始状态值，例如 `running`、`completed`。
    let status: String?
    /// 开始时间，Unix 毫秒时间戳。
    let startedAt: Double?
    /// 任务描述，宿主未提供时为空。
    let description: String?
}

/// `GET /api/jobs` 的响应。
struct JobsPayload: Decodable {
    /// 全部后台任务。
    let items: [HarnessJob]
}
