import SwiftUI

/// 会话详情面板：把目标、待办、上下文占用和可用命令收在一张弹窗里。
///
/// 这四段数据来自两个互不依赖的接口，所以打开时并行请求；任意一段缺失
/// 都不影响其它段显示，只有整个请求失败才落到错误页。
struct SessionExtrasSheet: View {
    /// 被查看的会话。
    let sessionID: String
    /// 导航栏标题，通常就是会话标题。
    let title: String
    /// 桥接客户端，整张面板的所有请求都走它。
    let api: BridgeAPI

    @Environment(\.dismiss) private var dismiss

    /// 目标、待办与上下文占用的快照；首次加载完成前为 nil。
    @State private var extras: SessionExtrasPayload?
    /// 这个会话可用的命令。
    @State private var commands: [HarnessCommand] = []
    /// 是否正在加载：只在首次加载时占满整屏显示进度指示。
    @State private var isLoading = true
    /// 最近一次请求失败的原因，成功一次之后自动清空。
    @State private var error: String?

    /// 界面主体：深色背景、标题栏和随加载状态切换的内容。
    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                content
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task { await load() }
        }
    }

    // MARK: - 内容

    /// 在加载中、数据、失败三种状态之间切换。
    @ViewBuilder
    private var content: some View {
        if isLoading && extras == nil {
            ProgressView("读取会话信息…")
                .tint(Theme.accent)
        } else if let extras {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let error {
                        ErrorBanner(message: error)
                    }
                    if extras.isEmpty {
                        emptyCard
                    }
                    if let goal = extras.goal {
                        goalCard(goal)
                    }
                    if let todos = extras.todos, !todos.isEmpty {
                        todosCard(todos)
                    }
                    if let context = extras.context {
                        contextCard(context)
                    }
                    if !commands.isEmpty {
                        commandsCard
                    }
                }
                .padding(16)
                .padding(.bottom, 24)
            }
        } else {
            failure
        }
    }

    /// 三段数据都为空的说明块。
    private var emptyCard: some View {
        card("概览") {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "square.dashed")
                    .font(.system(size: 16, weight: .light))
                    .foregroundStyle(Theme.textTertiary)
                Text("这个会话还没有目标、待办或上下文数据")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
    }

    /// 整个请求失败时的说明与重试入口。
    private var failure: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Theme.textTertiary)
            Text(error ?? "无法读取会话信息。")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
            Button("重试") {
                Task { await load() }
            }
            .buttonStyle(PrimaryButtonStyle())
            .frame(maxWidth: 200)
        }
        .padding(32)
    }

    // MARK: - 卡片

    /// 一项目标：状态徽标、正文与轮次。
    /// @param goal - 从 `extras` 里取出的目标。
    /// @returns 目标卡片的视图。
    private func goalCard(_ goal: SessionGoal) -> some View {
        card("目标") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    statusBadge(for: goal.status)
                    Spacer(minLength: 0)
                    if let rounds = roundsText(for: goal) {
                        Text(rounds)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                if let objective = goal.objective,
                   !objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(objective)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("这个目标没有正文。")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        }
    }

    /// 待办列表：每条前面一个状态图标，完成的加删除线。
    /// @param todos - 从 `extras` 里取出的待办。
    /// @returns 待办卡片的视图。
    private func todosCard(_ todos: [SessionTodo]) -> some View {
        card("待办") {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(todos.enumerated()), id: \.offset) { item in
                    todoRow(item.element)
                }
            }
        }
    }

    /// 上下文占用：百分比、token 数和一个进度条。
    /// @param usage - 从 `extras` 里取出的用量。
    /// @returns 上下文卡片的视图。
    private func contextCard(_ usage: SessionContextUsage) -> some View {
        card("上下文") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(usage.percentText)
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer(minLength: 0)
                    Text("\(tokensText(usage.pressureTokens)) / \(tokensText(usage.contextWindow))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                }
                progressBar(usage.fraction)
            }
        }
    }

    /// 可用命令：命令名等宽，说明用次要色。
    private var commandsCard: some View {
        card("可用命令") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(commands.enumerated()), id: \.offset) { item in
                    let command = item.element
                    VStack(alignment: .leading, spacing: 2) {
                        Text(command.name)
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(Theme.textPrimary)
                        if let description = command.description, !description.isEmpty {
                            Text(description)
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// 一张统一风格的卡片：小标题在上，内容在下。
    ///
    /// `Card` 的圆角与内边距跟这里的要求不同，所以按面板自己的样式内联实现。
    /// @param label - 小标题，交给 `SectionLabel` 大写渲染。
    /// @param content - 卡片主体。
    /// @returns 卡片视图。
    private func card<Content: View>(
        _ label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: label)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
    }

    // MARK: - 行与小组件

    /// 一行待办。
    /// @param todo - 要呈现的待办。
    /// @returns 该行的视图。
    private func todoRow(_ todo: SessionTodo) -> some View {
        let done = todo.status == "completed"
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: todoGlyph(for: todo.status))
                .font(.system(size: 13))
                .foregroundStyle(todoColor(for: todo.status))
                .frame(width: 16, height: 16)
            Text(todo.content)
                .font(.system(size: 13))
                .foregroundStyle(done ? Theme.textTertiary : Theme.textPrimary)
                .strikethrough(done, color: Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    /// 目标的状态徽标。
    /// @param status - 宿主返回的状态原文，可能为空。
    /// @returns 带底色的胶囊徽标。
    private func statusBadge(for status: String?) -> some View {
        let style = statusStyle(for: status)
        return Text(style.label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(style.color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(style.color.opacity(0.15), in: Capsule())
    }

    /// 上下文占用进度条。
    ///
    /// 轨道用 `Theme.surfaceRaised`，填充按比例画；比例缺失时只留空轨道。
    /// @param fraction - 已用比例，可能为空。
    /// @returns 固定高度的进度条视图。
    private func progressBar(_ fraction: Double?) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Theme.surfaceRaised)
                Capsule()
                    .fill(Theme.accent)
                    .frame(width: proxy.size.width * CGFloat(clamped(fraction)))
            }
        }
        .frame(height: 6)
    }

    // MARK: - 取值与格式化

    /// 目标的状态文案与配色。
    ///
    /// 状态是宿主定义的字符串，这里只翻译已知的几个；未知状态原样显示，
    /// 总比显示成“未知”更接近宿主真实状态。
    /// @param status - 宿主返回的状态原文。
    /// @returns 徽标文案与颜色。
    private func statusStyle(for status: String?) -> (label: String, color: Color) {
        switch status ?? "" {
        case "active": return ("进行中", Theme.accentAlt)
        case "paused": return ("已暂停", Theme.warning)
        case "completed": return ("已完成", Theme.success)
        case "cancelled": return ("已取消", Theme.textTertiary)
        default:
            guard let status, !status.isEmpty else { return ("未知", Theme.textSecondary) }
            return (status, Theme.textSecondary)
        }
    }

    /// 轮次文案。
    /// @param goal - 目标。
    /// @returns 有轮次时为「第 3 / 10 轮」这类文案，否则为 nil。
    private func roundsText(for goal: SessionGoal) -> String? {
        switch (goal.rounds, goal.maxRounds) {
        case let (rounds?, maxRounds?): return "第 \(rounds) / \(maxRounds) 轮"
        case let (rounds?, nil): return "第 \(rounds) 轮"
        case let (nil, maxRounds?): return "上限 \(maxRounds) 轮"
        default: return nil
        }
    }

    /// 待办状态对应的 SF Symbol。
    /// @param status - `pending`、`in_progress` 或 `completed`。
    /// @returns 图标名。
    private func todoGlyph(for status: String) -> String {
        switch status {
        case "completed": return "checkmark.circle.fill"
        case "in_progress": return "circle.dotted"
        default: return "circle"
        }
    }

    /// 待办状态对应的颜色。
    /// @param status - `pending`、`in_progress` 或 `completed`。
    /// @returns 完成用成功色，进行中用强调色，其余用三级文字色。
    private func todoColor(for status: String) -> Color {
        switch status {
        case "completed": return Theme.success
        case "in_progress": return Theme.accent
        default: return Theme.textTertiary
        }
    }

    /// 把比例夹到 0…1，避免超限用量画出轨道。
    /// @param fraction - 原始比例，可能为空。
    /// @returns 可见宽度比例，缺失时为 0。
    private func clamped(_ fraction: Double?) -> Double {
        guard let fraction else { return 0 }
        return min(1, max(0, fraction))
    }

    /// token 数的千分位文案。
    /// @param value - token 数，可能为空。
    /// @returns 形如 `12,345` 的文案；缺失时为「—」。
    private func tokensText(_ value: Int?) -> String {
        guard let value else { return "—" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    // MARK: - 加载

    /// 并行读取扩展数据与命令列表。
    ///
    /// 两个请求互不依赖，用 `async let` 同时发出；任一失败都会取消另一个并
    /// 落到错误页，因为那时连“有没有数据”都无法确定。
    private func load() async {
        isLoading = true
        defer { isLoading = false }
        async let extrasTask = api.extras(sessionID: sessionID)
        async let commandsTask = api.commands(sessionID: sessionID)
        do {
            let (payload, commandPayload) = try await (extrasTask, commandsTask)
            extras = payload
            commands = commandPayload.items
            error = nil
        } catch {
            // 关闭面板导致的取消不是错误，静默返回，避免闪一下错误条。
            if RetryPolicy.isCancellation(error) { return }
            self.error = Self.describe(error)
        }
    }

    /// 把任意错误转成一句可以直接展示的中文说明。
    /// @param error - 捕获到的错误。
    /// @returns 可以交给界面展示的文案。
    private static func describe(_ error: Error) -> String {
        if let bridge = error as? BridgeError {
            return bridge.errorDescription ?? "请求失败。"
        }
        return error.localizedDescription
    }
}
