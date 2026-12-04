import SwiftUI

/// 后台任务列表：展示 Harness 正在运行、已经结束以及被终止的后台任务。
///
/// 任务状态几秒内就会变化，所以界面在做完首次加载后每 3 秒重新拉一次
/// `GET /api/jobs`；下拉刷新用来手动补一次。
struct JobsView: View {
    /// 桥接客户端，负责把请求发到已配对的电脑。
    let api: BridgeAPI

    @Environment(\.dismiss) private var dismiss

    /// 当前列表里的任务，顺序沿用服务端返回的顺序。
    @State private var jobs: [HarnessJob] = []
    /// 是否还在首次加载：只有这时才占满整屏显示进度指示。
    @State private var isLoading = true
    /// 最近一次请求失败的原因，成功一次之后自动清空。
    @State private var error: String?

    /// 界面主体：深色背景、标题栏和任务列表。
    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                content
            }
            .navigationTitle("后台任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task { await poll() }
        }
    }

    /// 在首次加载、列表、空态之间切换。
    @ViewBuilder
    private var content: some View {
        if isLoading && jobs.isEmpty {
            ProgressView("读取后台任务…")
                .tint(Theme.accent)
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    if !jobs.isEmpty {
                        header
                    }
                    if let error {
                        ErrorBanner(message: error)
                    }
                    if jobs.isEmpty {
                        emptyState
                    } else {
                        ForEach(jobs) { job in
                            row(job)
                        }
                    }
                }
                .padding(16)
                .padding(.bottom, 24)
            }
            .refreshable { await load() }
        }
    }

    /// 列表顶部的任务数量，与文件列表的抬头保持一致。
    private var header: some View {
        HStack {
            Text("\(jobs.count) 个任务")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
            Spacer(minLength: 0)
        }
        .padding(.bottom, 4)
    }

    /// 列表为空时的占位说明。
    ///
    /// 占位块给足高度，这样空列表下依然可以下拉刷新。
    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "gearshape.2")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(Theme.textTertiary)
            Text("当前没有后台任务")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            Text("在会话里启动的后台命令或工作流会出现在这里。")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 260)
        .padding(24)
    }

    /// 一行后台任务：状态圆点、主标题，以及「状态 + 开始时间」。
    /// @param job - 要呈现的任务。
    /// @returns 该行的视图。
    private func row(_ job: HarnessJob) -> some View {
        HStack(spacing: 12) {
            StatusDot(color: dotColor(for: job.status))
            VStack(alignment: .leading, spacing: 3) {
                Text(title(for: job))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    Text(statusLabel(for: job.status))
                    Text(startedText(for: job))
                }
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Theme.textTertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
    }

    /// 主标题：描述优先，其次类型，最后退回任务 id。
    /// @param job - 任务。
    /// @returns 这一行要显示的主标题。
    private func title(for job: HarnessJob) -> String {
        if let description = job.description, !description.isEmpty { return description }
        if let kind = job.kind, !kind.isEmpty { return kind }
        return job.id
    }

    /// 状态中文标签。
    /// @param status - 服务端返回的状态原文，可能为 nil。
    /// @returns 对应的中文文案，未知状态显示「未知」。
    private func statusLabel(for status: String?) -> String {
        // 先兜住 null 再分支，避免可选值直接参与模式匹配。
        switch status ?? "" {
        case "running": return "运行中"
        case "completed": return "已完成"
        case "failed": return "失败"
        case "killed": return "已终止"
        case "pending": return "等待中"
        default: return "未知"
        }
    }

    /// 状态对应的圆点颜色，只取 Theme 里现成的颜色。
    /// @param status - 服务端返回的状态原文，可能为 nil。
    /// @returns 运行中用主色，完成用成功色，失败与终止用危险色，其余用三级文字色。
    private func dotColor(for status: String?) -> Color {
        switch status ?? "" {
        case "running": return Theme.accent
        case "completed": return Theme.success
        case "failed", "killed": return Theme.danger
        default: return Theme.textTertiary
        }
    }

    /// 开始时间的相对文案，例如「3 分钟前」。
    ///
    /// `startedAt` 是毫秒时间戳，先除以 1000 换算成 `Date`，再交给
    /// `RelativeDateTimeFormatter` 生成相对时间。
    /// @param job - 任务。
    /// @returns 相对时间；没有开始时间时返回「—」。
    private func startedText(for job: HarnessJob) -> String {
        guard let startedAt = job.startedAt else { return "—" }
        let date = Date(timeIntervalSince1970: startedAt / 1000)
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    /// 循环刷新列表，直到界面消失或任务被取消。
    private func poll() async {
        while !Task.isCancelled {
            await load()
            // 睡 3 秒后再来一次；界面消失时 sleep 立刻抛错，
            // 下一轮的取消判断会把循环收掉。
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }

    /// 拉取一次后台任务列表。
    ///
    /// 取消（界面关闭或请求被撤回）不算错误，静默返回，避免闪一下错误条。
    private func load() async {
        defer { isLoading = false }
        do {
            let payload = try await api.jobs()
            jobs = payload.items
            error = nil
        } catch {
            if RetryPolicy.isCancellation(error) { return }
            self.error = Self.describe(error)
        }
    }

    /// 把任意错误转成一句可以直接展示的中文说明。
    /// @param error - 捕获到的错误。
    /// @returns 可以交给 `ErrorBanner` 的文案。
    private static func describe(_ error: Error) -> String {
        if let bridge = error as? BridgeError {
            return bridge.errorDescription ?? "请求失败。"
        }
        return error.localizedDescription
    }
}
