import Foundation
import SwiftUI

/// Chater 聊天界面：用一个完全独立的本机模型陪用户聊天，同时知道主 Agent 在做什么。
///
/// 这个界面不驱动主会话：上下文是只读的。打开时读一份快照交给模型，之后每次提问
/// 前再读一次，把这段时间新增的部分作为一条独立的上下文消息追加进来，所以对话读起
/// 来是「原上下文 → 我的问题 → Chater 的回答 → 新上下文 → 下一个问题」。没有新增
/// 就什么都不插。工具调用只作为记录出现在上下文里，这个界面没有任何「执行」入口。
struct ChaterView: View {
    /// 被聊到的会话标识，用来拉取上下文快照。
    private let sessionID: String
    /// 会话标题，上下文还没读回来时先用它当抬头。
    private let sessionTitle: String
    /// 桥接客户端，用来读上下文：打开时一次，之后每次提问前再一次。
    private let api: BridgeAPI
    /// 供应商仓库，提供当前选中的供应商与模型。
    @ObservedObject private var providers: ProviderStore
    /// 本地聊天记录，按会话分别持久化。
    @ObservedObject private var store: ChaterStore

    /// 关闭这个面板的能力。
    @Environment(\.dismiss) private var dismiss

    /// 打开时读到的主会话快照；读取完成前为 nil。
    @State private var context: ChaterContext?
    /// 是否还在读上下文。
    @State private var isLoadingContext = true
    /// 读上下文失败的原因，成功后自动清空。
    @State private var contextError: String?
    /// 输入框里的草稿。
    @State private var draft = ""
    /// 是否有一条回复正在流式生成。
    @State private var isStreaming = false
    /// 发送或接收失败的原因。
    @State private var sendError: String?
    /// 当前这轮流式任务的编号，用来丢掉已经过期的收尾回调。
    @State private var streamGeneration = 0
    /// 正在跑的流式任务，用来支持「停止」。
    @State private var streamTask: Task<Void, Never>?
    /// 排队中的一次滚动，用来把流式期间的多次请求合并成一次。
    @State private var pendingScroll: DispatchWorkItem?
    /// 是否已经把本地聊天记录打开过。
    @State private var didOpenStore = false
    /// 是否呈现供应商配置页。
    @State private var showsProviders = false
    /// 是否呈现上下文详情。
    @State private var showsDetails = false
    /// 是否在确认清空对话。
    @State private var showsClearConfirmation = false
    /// 输入框焦点，发送完主动收起键盘。
    @FocusState private var isComposerFocused: Bool

    /// 空态里可以直接点的问题。
    ///
    /// 这些问题都只问「现在怎么样」，因为 Chater 没有工具：给出需要动手的建议
    /// 只会让它承诺一件做不到的事。
    private static let suggestions = [
        "主 Agent 现在在做什么？",
        "帮我理一下刚才的进度",
        "这段报错大概是什么意思？",
    ]

    /// 消息列表底部的滚动锚点。
    private static let bottomAnchor = "chater-bottom"

    /// 构造这个界面。
    /// @param sessionID - 被聊到的会话标识。
    /// @param sessionTitle - 会话标题，用作上下文读取失败时的抬头。
    /// @param api - 已配对的桥接客户端，用来读取上下文快照。
    /// @param providers - 供应商仓库，决定能不能聊天。
    /// @param store - 这个会话的本地聊天记录。
    init(
        sessionID: String,
        sessionTitle: String,
        api: BridgeAPI,
        providers: ProviderStore,
        store: ChaterStore
    ) {
        self.sessionID = sessionID
        self.sessionTitle = sessionTitle
        self.api = api
        self._providers = ObservedObject(wrappedValue: providers)
        self._store = ObservedObject(wrappedValue: store)
    }

    /// 界面主体：深色背景、标题栏，以及按状态切换的内容。
    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                content
            }
            .navigationTitle("Chater")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    trailingActions
                }
            }
            .sheet(isPresented: $showsProviders) {
                ProvidersView()
            }
            .sheet(isPresented: $showsDetails) {
                if let loaded = context {
                    ChaterContextSheet(context: loaded)
                }
            }
            .confirmationDialog(
                "清空这段对话？",
                isPresented: $showsClearConfirmation,
                titleVisibility: .visible
            ) {
                Button("清空", role: .destructive) {
                    store.clear()
                    sendError = nil
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("清空后只保留主会话的上下文，聊天记录无法恢复。")
            }
            .task {
                openStoreIfNeeded()
                if context == nil {
                    await loadContext()
                }
            }
            .onChange(of: providers.selectedModel) { _ in
                // 供应商是在这个面板里配置的：配置成功后立刻补一次上下文读取，
                // 否则界面会卡在「没读到上下文」的错误页上。
                if isConfigured, context == nil, !isLoadingContext {
                    Task { await loadContext() }
                }
            }
            // 生成中不许下滑关闭：任务会继续在后台写聊天记录，人却看不见了。
            .interactiveDismissDisabled(isStreaming)
        }
    }

    // MARK: - 状态

    /// 当前是否已经把供应商、Key 和模型都准备好了。
    private var isConfigured: Bool {
        guard providers.keyIsUsable() else { return false }
        let model = (providers.selectedModel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return !model.isEmpty
    }

    /// 工具栏右侧的两个动作，只有能聊天时才出现。
    @ViewBuilder
    private var trailingActions: some View {
        if isConfigured {
            HStack(spacing: 16) {
                Button {
                    showsDetails = true
                } label: {
                    Image(systemName: "info.circle")
                        .foregroundStyle(context == nil ? Theme.textTertiary : Theme.accent)
                }
                .disabled(context == nil)
                .accessibilityLabel("上下文详情")

                Button {
                    showsClearConfirmation = true
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(store.messages.isEmpty ? Theme.textTertiary : Theme.danger)
                }
                .disabled(store.messages.isEmpty || isStreaming)
                .accessibilityLabel("清空对话")
            }
        }
    }

    /// 在引导页、加载中、读失败和聊天界面之间切换。
    @ViewBuilder
    private var content: some View {
        if !isConfigured {
            configureGuide
        } else if isLoadingContext && context == nil {
            loadingView
        } else if let contextError {
            failureView(contextError)
        } else if let context {
            chatBody(context)
        } else {
            failureView("上下文还没有读取完成，请重试一次。")
        }
    }

    // MARK: - 不可用状态

    /// 没有可用供应商时的引导页。
    private var configureGuide: some View {
        VStack(spacing: 14) {
            Image(systemName: "key.horizontal")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Theme.textTertiary)
            Text("还没有配置 API 供应商")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text("Chater 用你自己的 API Key 在本机聊天，不经过主会话。先添加一家 OpenAI 兼容供应商，再选好模型。")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("去配置") { showsProviders = true }
                .buttonStyle(PrimaryButtonStyle())
                .frame(maxWidth: 200)
                .padding(.top, 4)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 读取上下文时的占位。
    private var loadingView: some View {
        VStack(spacing: 10) {
            ProgressView()
                .tint(Theme.accent)
            Text("正在读取主会话上下文…")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 读上下文失败时的错误页。
    /// @param message - 已经转成中文的失败原因。
    private func failureView(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Theme.textTertiary)
            Text("没能读到主会话上下文")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 28)
            Button("重试") {
                Task { await loadContext() }
            }
            .buttonStyle(PrimaryButtonStyle())
            .frame(maxWidth: 180)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 聊天

    /// 聊天界面的三块：上下文条、消息列表、输入栏。
    /// @param context - 打开时读到的主会话快照，也是刷新后最近的一份。
    private func chatBody(_ context: ChaterContext) -> some View {
        VStack(spacing: 0) {
            contextBar(context)
            transcript()
            composer()
        }
    }

    /// 顶部上下文条：会话标题加一句主 Agent 的状态，点开可以看统计。
    /// @param context - 打开时读到的主会话快照。
    private func contextBar(_ context: ChaterContext) -> some View {
        let running = context.stats.runningCount
        return Button {
            showsDetails = true
        } label: {
            HStack(spacing: 8) {
                StatusDot(color: running > 0 ? Theme.success : Theme.textTertiary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.displayTitle)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    Text(context.stats.statusLine)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Theme.border)
                    .frame(height: 1)
            }
        }
        .buttonStyle(.plain)
    }

    /// 消息列表：气泡、空态引导和自动滚动。
    private func transcript() -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if store.messages.isEmpty {
                        emptyState()
                            .padding(.top, 20)
                    } else {
                        ForEach(store.messages) { message in
                            bubble(message)
                        }
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomAnchor)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: store.messages.count) { _ in
                scrollToBottom(proxy)
            }
            .onChange(of: store.messages.last?.text.count) { _ in
                // 只在流式过程中跟到底部：每来一个字都滚一次会把主线程压住，
                // 而这个列表里可能已经有一段很长的正文。
                guard isStreaming else { return }
                scheduleScrollToBottom(proxy)
            }
        }
    }

    /// 把列表滚到最后，带动画。
    /// @param proxy - 当前的滚动代理。
    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.18)) {
            proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
        }
    }

    /// 合并短时间内的多次滚动请求。
    ///
    /// 流式回复每来一段都会要求跟到底部，而滚动本身会触发一次布局；不去重的话
    /// 一次回复结束时界面会滞后好几秒。
    /// @param proxy - 当前的滚动代理。
    private func scheduleScrollToBottom(_ proxy: ScrollViewProxy) {
        pendingScroll?.cancel()
        let work = DispatchWorkItem {
            proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
        }
        pendingScroll = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// 画一条消息气泡：用户靠右、助手靠左、追加的上下文居中通栏。
    /// @param message - 要显示的消息。
    @ViewBuilder
    private func bubble(_ message: ChaterMessage) -> some View {
        if message.isContext {
            contextBubble(message)
        } else if message.isUser {
            userBubble(message)
        } else {
            assistantBubble(message)
        }
    }

    /// 追加上下文的通栏卡片。
    ///
    /// 它不是谁说的话，所以既不该靠右（会被当成用户的提问），也不该用助手气泡
    /// （会被当成 Chater 的回答）。整块降饱和、加边框，读起来像插在对话里的
    /// 一段记录。
    /// @param message - 承载上下文的本地消息。
    private func contextBubble(_ message: ChaterMessage) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.textTertiary)
                Text("主 Agent 新进展")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.textTertiary)
                Spacer(minLength: 0)
            }
            Text(message.text)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surfaceRaised.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
    }

    /// 用户气泡：强调色底、白字、靠右。
    /// @param message - 用户消息。
    private func userBubble(_ message: ChaterMessage) -> some View {
        HStack(spacing: 0) {
            Spacer(minLength: 48)
            Text(message.text)
                .font(.system(size: 15))
                .foregroundStyle(Color.white)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// 助手气泡：表面色底、靠左，正在生成时显示「正在输入…」。
    /// @param message - 助手消息，可能是还在生成的那条。
    private func assistantBubble(_ message: ChaterMessage) -> some View {
        let isLast = message.id == store.messages.last?.id
        let isPending = isStreaming && isLast
        let isBlank = message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.accentAlt)
                Text("Chater")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.textTertiary)
                if isPending {
                    ProgressView()
                        .tint(Theme.accentAlt)
                }
            }
            if isBlank {
                Text(isPending ? "正在输入…" : "（没有收到回复）")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textTertiary)
            } else {
                Text(message.text)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
    }

    /// 空态引导：一句说明加几个可以直接点的问题。
    private func emptyState() -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("你可以问我主 Agent 现在在做什么")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Chater 是一个单独的本机模型：它看过主会话的进度，但没有工具，不会替你执行任何操作。")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Self.suggestions, id: \.self) { question in
                    Button {
                        Task { await send(question) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.accentAlt)
                            Text(question)
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.textSecondary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Theme.border, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// 底部输入栏：最多五行的输入框，以及发送或停止按钮。
    private func composer() -> some View {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let canSend = !trimmed.isEmpty && !isStreaming
        return VStack(spacing: 8) {
            if let sendError {
                ErrorBanner(message: sendError)
                    .padding(.horizontal, 14)
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("和 Chater 聊聊…", text: $draft, axis: .vertical)
                    .focused($isComposerFocused)
                    .lineLimit(1...5)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                if isStreaming {
                    Button {
                        stopStreaming()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Theme.danger)
                            .frame(width: 42, height: 42)
                            .background(Theme.surfaceRaised, in: Circle())
                    }
                    .accessibilityLabel("停止回复")
                } else {
                    Button {
                        submit()
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Color.white)
                            .frame(width: 42, height: 42)
                            .background(
                                Circle().fill(canSend ? Theme.accent : Theme.surfaceRaised)
                            )
                    }
                    .disabled(!canSend)
                    .accessibilityLabel("发送")
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
        .padding(.top, 8)
        .background(Theme.background.opacity(0.98))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
        }
    }

    // MARK: - 动作

    /// 打开这个会话的本地聊天记录，只做一次。
    private func openStoreIfNeeded() {
        guard !didOpenStore else { return }
        didOpenStore = true
        store.open(sessionId: sessionID, title: sessionTitle)
    }

    /// 读一次主会话快照，失败时留下中文原因给界面显示。
    private func loadContext() async {
        isLoadingContext = true
        contextError = nil
        do {
            let loaded = try await api.chaterContext(sessionID: sessionID)
            context = loaded
            isLoadingContext = false
        } catch {
            // 面板被关掉时任务会被取消，这不算失败，也不需要留下错误页。
            if Task.isCancelled { return }
            contextError = chineseMessage(for: error)
            isLoadingContext = false
        }
    }

    /// 再读一次主会话，取出这段时间新增的部分。
    ///
    /// 读失败不算致命：用户的问题已经打好了，因为一次刷新失败就不让他提问是
    /// 更差的结果。这里静默返回 nil，那一轮就当作没有新上下文。
    ///
    /// 只读取不记账：调用方把返回的文本真正追加进对话之后才登记指纹，否则一次
    /// 渲染失败会让那部分内容被永久跳过。
    /// @returns 新增的条目和它们渲染成的文本；没有新增时为 nil。
    private func refreshContext() async -> (entries: [ChaterEntry], block: String)? {
        let loaded: ChaterContext
        do {
            loaded = try await api.chaterContext(sessionID: sessionID)
        } catch {
            return nil
        }
        // 刷新的结果就是最新状态，让顶部那条状态行跟着变。
        context = loaded
        let fresh = loaded.freshEntries(since: store.delivered)
        guard !fresh.isEmpty else { return nil }
        let block = loaded.rendered(entries: fresh)
        guard !block.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        // 带上标题，模型才知道这段不是用户打的字——系统提示里正是这么说的。
        return (fresh, "【主 Agent 新进展】\n" + block)
    }

    /// 提交输入框里的话。
    ///
    /// 拉取新上下文必须发生于「提问」之前，而追加消息又要保持同步顺序，所以这里
    /// 先取快照、再一次性把「新上下文 → 问题」按顺序落到本地记录里。
    private func submit() {
        let text = draft
        Task { await send(text) }
    }

    /// 把一句话发给 Chater 并开始流式接收回复。
    ///
    /// 发送前会先向桥接再读一次主会话：这期间主 Agent 可能又做了事情。新增的
    /// 那部分作为一条独立的「上下文」消息插在提问之前，所以对话读起来是
    /// 「原上下文 → 我的问题 → Chater 的回答 → 新上下文 → 下一个问题」。
    /// 没有新内容就什么都不插。
    /// @param text - 用户要说的话，来自输入框或空态里的建议。
    private func send(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isStreaming else { return }
        guard let provider = providers.selectedProvider() else {
            sendError = "还没有选择供应商，先去配置一个。"
            return
        }
        let model = (providers.selectedModel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            sendError = "还没有选择模型，先去配置一个。"
            return
        }
        // 首轮必须拿到快照才能开始，否则模型不知道自己被打开在什么场景里。
        guard let base = context else {
            sendError = "还没有读到主会话上下文，稍等再试。"
            return
        }

        sendError = nil
        draft = ""
        isComposerFocused = false

        // 首轮：整份快照已经通过系统提示交给模型，把它记为已投递；这一轮不再
        // 追加任何东西，否则同样的内容会在开屏第一句话里出现两遍。
        let isFirstSend = store.messages.isEmpty
        if isFirstSend {
            store.markDelivered(base.fingerprints)
            store.append(ChaterMessage(role: "user", text: trimmed))
        } else {
            // 之后每轮：先看主会话有没有动，把新增的部分作为一条独立的上下文消息
            // 插在提问之前，对话顺序才和示意图一致。没有新增就什么都不追加。
            if let update = await refreshContext() {
                store.append(ChaterMessage(role: "context", text: update.block))
                store.markDelivered(update.entries.map { $0.fingerprint })
            }
            store.append(ChaterMessage(role: "user", text: trimmed))
        }

        var wire: [ChaterWireMessage] = [
            ChaterWireMessage(
                role: "system",
                content: base.systemPrompt + "\n\n" + base.transcriptBlock
            )
        ]
        wire += store.messages
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { ChaterWireMessage(role: $0.wireRole, content: $0.text) }
        store.append(ChaterMessage(role: "assistant", text: ""))

        streamGeneration += 1
        let generation = streamGeneration
        isStreaming = true
        let client = ChaterClient(provider: provider, model: model)
        streamTask = Task {
            do {
                try await client.stream(messages: wire) { delta in
                    // 回调来自网络线程，写聊天记录必须回主线程。
                    Task { @MainActor in
                        store.appendToLastAssistant(delta)
                    }
                }
                await MainActor.run {
                    finishStreaming(generation: generation)
                }
            } catch {
                await MainActor.run {
                    finishStreaming(generation: generation, error: error)
                }
            }
        }
    }

    /// 停止正在生成的回复。
    ///
    /// 编号先加一再取消：被取消的那一轮收尾回来时会因为编号过期而被忽略，
    /// 不会把紧接着开始的新一轮状态改坏。
    private func stopStreaming() {
        streamGeneration += 1
        streamTask?.cancel()
        streamTask = nil
        isStreaming = false
        store.flush()
    }

    /// 收尾：关掉「正在输入」状态，并把错误交给输入栏上方的横幅。
    /// @param generation - 发起这一轮时的编号，过期的收尾直接丢掉。
    /// @param error - 流式过程中的错误；正常结束时为 nil。
    private func finishStreaming(generation: Int, error: Error? = nil) {
        guard generation == streamGeneration else { return }
        isStreaming = false
        streamTask = nil
        // 流式期间是攒着写的，收尾时补齐，免得刚说的话因为关掉面板而丢掉。
        store.flush()
        guard let error else { return }
        // 用户点了停止时 URLSession 会抛取消错误，那不是故障。
        if isCancellation(error) { return }
        sendError = chineseMessage(for: error)
    }

    /// 判断一个错误是不是主动取消造成的。
    /// @param error - 收到的错误。
    /// @returns 是取消时为 true。
    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    /// 把错误转成一句可以直接显示的中文。
    /// @param error - 请求过程中抛出的错误。
    /// @returns 中文说明。
    private func chineseMessage(for error: Error) -> String {
        if let chater = error as? ChaterError {
            return chater.errorDescription ?? "请求供应商失败。"
        }
        if let bridge = error as? BridgeError {
            return bridge.errorDescription ?? "读取会话失败。"
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorTimedOut:
                return "请求超时，检查一下网络或供应商地址。"
            case NSURLErrorNotConnectedToInternet:
                return "手机没有联网。"
            case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
                return "连不上目标服务，检查一下地址与网络。"
            default:
                return "网络错误：\(nsError.localizedDescription)"
            }
        }
        return error.localizedDescription
    }
}

/// 上下文详情：把 Chater 手里到底有什么摊开给人看。
///
/// 只报数量，不列正文：正文已经在对话里体现过了，这里要回答的是「它知道多少」。
struct ChaterContextSheet: View {
    /// 要展示的快照。
    let context: ChaterContext

    /// 关闭这个面板的能力。
    @Environment(\.dismiss) private var dismiss

    /// 界面主体：标题栏加两张卡片。
    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        statsCard
                        noteCard
                    }
                    .padding(16)
                    .padding(.bottom, 20)
                }
            }
            .navigationTitle(context.displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// 四项计数。
    private var statsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(text: "上下文统计")
                statRow("消息数", context.stats.messageCount)
                statRow("工具调用数（含完整记录）", context.stats.toolCount)
                statRow("正在运行的工具", context.stats.runningCount)
            }
        }
    }

    /// 这段上下文的边界说明。
    private var noteCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(text: "说明")
                Text("Chater 能看到工具调用的完整记录（名称、参数、结果），但它自己的工具列表是空的，无法执行任何操作。")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("它看到的是打开这个界面时的一份快照，主 Agent 之后的进展不会自动同步过来。")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 一行统计：左边名字，右边数字。
    /// @param title - 统计项名称。
    /// @param value - 统计到的数量。
    private func statRow(_ title: String, _ value: Int) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
            Spacer(minLength: 8)
            Text("\(value)")
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
        }
    }
}
