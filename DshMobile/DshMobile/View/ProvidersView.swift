import SwiftUI

/// API 供应商配置页：管理地址与 Key，拉取模型清单，并挑出当前使用的组合。
///
/// 这一页自带 `NavigationStack` 和「完成」按钮，因此可以直接被 `sheet` 呈现，
/// 宿主页面不需要再包一层导航容器。
struct ProvidersView: View {
    /// 共享仓库；视图直接观察它，任何改动都会立刻反映到列表上。
    @ObservedObject private var store = ProviderStore.shared
    /// 关闭本页，交给 sheet 的呈现方处理。
    @Environment(\.dismiss) private var dismiss
    /// 正在编辑的供应商；非 nil 时弹出编辑表单。
    @State private var editing: APIProvider?

    /// 当前选中的供应商，读不到时为 nil。
    private var selected: APIProvider? {
        store.selectedProvider()
    }

    /// 页面主体。
    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if store.providers.isEmpty {
                            emptyState
                        } else {
                            currentCard
                            providerSection
                        }
                        addButton
                    }
                    .padding(16)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("API 供应商")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 16) {
                        Button {
                            editing = APIProvider()
                        } label: {
                            Image(systemName: "plus")
                        }
                        Button("完成") { dismiss() }
                            .fontWeight(.semibold)
                    }
                }
            }
            .sheet(item: $editing) { provider in
                ProviderEditorView(store: store, draft: provider)
            }
        }
    }

    // MARK: - 区块

    /// 没有任何供应商时的空态与引导。
    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Theme.textTertiary)
            Text("还没有添加供应商")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text("填一个 OpenAI 兼容的接口地址和 API Key，就能拉到它的模型清单，聊天时按需选用。")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }

    /// 「当前使用」卡片：选供应商与模型，这就是聊天时真正发出去的一组。
    private var currentCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                SectionLabel(text: "当前使用")
                providerMenu
                Divider().overlay(Theme.border)
                modelMenu
                if let provider = selected, !store.keyIsUsable() {
                    Text(provider.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         ? "这家供应商还没填 API Key，填写后才能使用。"
                         : "这家供应商的地址还没有填写完整。")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.warning)
                }
            }
        }
    }

    /// 供应商下拉菜单。
    private var providerMenu: some View {
        Menu {
            ForEach(store.providers) { provider in
                Button {
                    choose(provider)
                } label: {
                    if provider.id == store.selectedProviderID {
                        Label(displayName(provider), systemImage: "checkmark")
                    } else {
                        Text(displayName(provider))
                    }
                }
            }
        } label: {
            menuRow(title: "供应商", value: selected.map(displayName) ?? "未选择")
        }
    }

    /// 模型下拉菜单。
    ///
    /// 只列已经勾选启用的模型，让人不会误选到没启用过的项；一个都没勾选时退回
    /// 展示上次拉到的清单，避免菜单是空的。
    private var modelMenu: some View {
        Menu {
            if modelChoices.isEmpty {
                Button("这家供应商还没有可选模型") { }
                    .disabled(true)
            } else {
                ForEach(modelChoices, id: \.self) { model in
                    Button {
                        store.selectedModel = model
                    } label: {
                        if store.selectedModel == model {
                            Label(model, systemImage: "checkmark")
                        } else {
                            Text(model)
                        }
                    }
                }
            }
        } label: {
            menuRow(title: "模型", value: store.selectedModel ?? "未选择")
        }
    }

    /// 供应商列表。
    private var providerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "全部供应商")
            ForEach(store.providers) { provider in
                providerRow(provider)
            }
        }
    }

    /// 排在列表末尾的「添加供应商」按钮。
    private var addButton: some View {
        Button {
            editing = APIProvider()
        } label: {
            Text("添加供应商")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 行与辅助

    /// 一行供应商：名称、地址、已启用的模型数量，点一下进入编辑。
    /// @param provider - 要展示的供应商。
    /// @returns 整行的视图。
    private func providerRow(_ provider: APIProvider) -> some View {
        Button {
            editing = provider
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(displayName(provider))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        if provider.id == store.selectedProviderID {
                            Text("当前")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Theme.accentAlt)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Theme.accentAlt.opacity(0.15), in: Capsule())
                        }
                    }
                    Text(provider.normalizedBaseURL.isEmpty ? "还没有填写地址" : provider.normalizedBaseURL)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(summary(provider))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(14)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 下拉菜单里的一行：左边是名目，右边是当前值。
    /// @param title - 名目。
    /// @param value - 当前值。
    /// @returns 该行的视图。
    private func menuRow(title: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10))
                .foregroundStyle(Theme.textTertiary)
        }
        .contentShape(Rectangle())
    }

    /// 当前供应商可选的模型。
    private var modelChoices: [String] {
        guard let provider = selected else { return [] }
        if !provider.enabledModels.isEmpty { return provider.enabledModels }
        return Array(Set(provider.availableModels)).sorted()
    }

    /// 供应商的名称，空名称时给一个可读的替代。
    /// @param provider - 目标供应商。
    /// @returns 展示用的名称。
    private func displayName(_ provider: APIProvider) -> String {
        let name = provider.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "未命名供应商" : name
    }

    /// 一行摘要：启用了几个模型，有没有填 Key。
    /// @param provider - 目标供应商。
    /// @returns 摘要文字。
    private func summary(_ provider: APIProvider) -> String {
        var parts = ["已启用 \(provider.enabledModels.count) 个模型"]
        if provider.enabledModels.isEmpty, provider.availableModels.isEmpty {
            parts.append("还没获取过模型")
        }
        if provider.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("缺少 API Key")
        }
        return parts.joined(separator: " · ")
    }

    /// 选中一家供应商，并让模型跟着切到它的第一个可用项。
    /// @param provider - 被点选的供应商。
    private func choose(_ provider: APIProvider) {
        store.selectedProviderID = provider.id
        let choices = provider.enabledModels.isEmpty
            ? Array(Set(provider.availableModels)).sorted()
            : provider.enabledModels
        if let current = store.selectedModel, choices.contains(current) { return }
        store.selectedModel = choices.first
    }
}

// MARK: - 编辑表单

/// 供应商编辑表单：填地址与 Key、拉取模型、勾选启用项、删除这家供应商。
///
/// 表单编辑的是一份草稿，只有点「保存」才写回仓库，中途取消不会留下半成品。
private struct ProviderEditorView: View {
    /// 共享仓库，保存与删除都经由它落盘。
    @ObservedObject var store: ProviderStore
    /// 关闭表单。
    @Environment(\.dismiss) private var dismiss
    /// 编辑中的草稿。
    @State private var draft: APIProvider
    /// 是否把 API Key 显示成明文。
    @State private var showsKey = false
    /// 「手动添加模型」输入框的内容。
    @State private var manualModel = ""
    /// 是否正在拉取模型清单。
    @State private var isFetching = false
    /// 是否弹出模型多选页。
    @State private var showsModelPicker = false
    /// 拉取失败的中文提示。
    @State private var errorText: String?
    /// 是否已经弹出删除确认。
    @State private var confirmsDelete = false

    /// 用一份草稿初始化表单。
    /// @param store - 共享仓库。
    /// @param draft - 要编辑的供应商；新增时传入一个空配置。
    init(store: ProviderStore, draft: APIProvider) {
        _store = ObservedObject(wrappedValue: store)
        _draft = State(initialValue: draft)
    }

    /// 这家供应商是否已经存在，决定标题与删除区的有无。
    private var isExisting: Bool {
        store.providers.contains { $0.id == draft.id }
    }

    /// 表单主体。
    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        basicsCard
                        modelsCard
                        if isExisting {
                            deleteButton
                        }
                    }
                    .padding(16)
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle(isExisting ? "编辑供应商" : "添加供应商")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存", action: save)
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
            .sheet(isPresented: $showsModelPicker) {
                ProviderModelPickerView(
                    models: allKnownModels,
                    selection: $draft.enabledModels
                )
            }
            .confirmationDialog("删除这家供应商？", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) { delete() }
                Button("取消", role: .cancel) { }
            } message: {
                Text("删除后它的 API Key 与已启用的模型会一起清掉，无法恢复。")
            }
        }
    }

    // MARK: - 区块

    /// 名称、地址、API Key 三个输入项。
    private var basicsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                SectionLabel(text: "基本信息")
                plainField(
                    title: "名称",
                    placeholder: "DeepSeek",
                    text: $draft.name,
                    keyboard: .default
                )
                plainField(
                    title: "接口地址",
                    placeholder: "https://api.deepseek.com/v1",
                    text: $draft.baseURL,
                    keyboard: .URL
                )
                keyField
            }
        }
    }

    /// 模型区块：获取、勾选、手动补一个。
    private var modelsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                SectionLabel(text: "模型")
                HStack(spacing: 10) {
                    Button(action: fetchModels) {
                        HStack(spacing: 6) {
                            if isFetching {
                                ProgressView()
                                    .scaleEffect(0.7)
                                    .tint(Theme.accent)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            Text(isFetching ? "获取中…" : "获取模型")
                        }
                    }
                    .buttonStyle(OutlineButtonStyle())
                    .disabled(isFetching || !canFetch)

                    Button {
                        showsModelPicker = true
                    } label: {
                        Text("选择启用")
                    }
                    .buttonStyle(OutlineButtonStyle(tint: Theme.accentAlt))
                    .disabled(allKnownModels.isEmpty)
                }

                Text("已启用 \(draft.enabledModels.count) 个 · 上次拉到 \(draft.availableModels.count) 个")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)

                if let errorText {
                    ErrorBanner(message: errorText)
                }

                Divider().overlay(Theme.border)

                manualField
            }
        }
    }

    /// 带「显示」眼睛按钮的 API Key 输入框。
    private var keyField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("API Key")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
            HStack(spacing: 8) {
                Group {
                    if showsKey {
                        TextField("sk-…", text: $draft.apiKey)
                    } else {
                        SecureField("sk-…", text: $draft.apiKey)
                    }
                }
                .font(.system(size: 13, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(Theme.textPrimary)

                Button {
                    showsKey.toggle()
                } label: {
                    Image(systemName: showsKey ? "eye.slash" : "eye")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.accentAlt)
                }
                .buttonStyle(.plain)
            }
            .padding(12)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text("Key 以明文保存在本机，只用于直连这家供应商。")
                .font(.system(size: 10))
                .foregroundStyle(Theme.textTertiary)
        }
    }

    /// 手动补一个模型 id 的输入行。
    private var manualField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("手动添加模型")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
            HStack(spacing: 8) {
                TextField("模型 id，例如 deepseek-chat", text: $manualModel)
                    .font(.system(size: 13, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(Theme.textPrimary)
                    .padding(12)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Button(action: addManualModel) {
                    Text("添加")
                }
                .buttonStyle(OutlineButtonStyle())
                .disabled(manualModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    /// 删除按钮，红色，需要二次确认。
    private var deleteButton: some View {
        Button {
            confirmsDelete = true
        } label: {
            Text("删除供应商")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.danger)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Theme.danger.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 输入行

    /// 一行带标题的普通输入框。
    /// @param title - 字段名。
    /// @param placeholder - 占位文案。
    /// @param text - 绑定的文字。
    /// @param keyboard - 键盘类型。
    /// @returns 该行的视图。
    private func plainField(
        title: String,
        placeholder: String,
        text: Binding<String>,
        keyboard: UIKeyboardType
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
            TextField(placeholder, text: text)
                .font(.system(size: 13, design: .monospaced))
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(Theme.textPrimary)
                .padding(12)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    // MARK: - 状态与动作

    /// 表单里所有已知的模型，用来列出可勾选项。
    private var allKnownModels: [String] {
        Array(Set(draft.availableModels + draft.enabledModels)).sorted()
    }

    /// 保存按钮是否可用。
    private var canSave: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !draft.normalizedBaseURL.isEmpty
    }

    /// 是否可以发起拉取。
    private var canFetch: Bool {
        !draft.normalizedBaseURL.isEmpty
            && !draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 拉取模型清单，并把结果写进草稿。
    ///
    /// 请求失败时把中文原因留在表单里，不做自动重试：地址写错或 Key 无效这类
    /// 问题重复请求也解决不了。
    private func fetchModels() {
        guard canFetch else { return }
        errorText = nil
        isFetching = true
        let target = draft
        Task { @MainActor in
            do {
                let models = try await store.fetchModels(for: target)
                draft.availableModels = models
                isFetching = false
            } catch {
                errorText = error.localizedDescription
                isFetching = false
            }
        }
    }

    /// 把手动输入的模型 id 加进清单并顺手勾选。
    private func addManualModel() {
        let value = manualModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        if !draft.availableModels.contains(value) {
            draft.availableModels.append(value)
        }
        draft.availableModels.sort()
        if !draft.enabledModels.contains(value) {
            draft.enabledModels.append(value)
        }
        draft.enabledModels.sort()
        manualModel = ""
        errorText = nil
    }

    /// 保存草稿并关闭表单。
    ///
    /// 新供应商也走 `update`：草稿已经带着自己生成的 id 和刚拉到的模型清单，
    /// 换成 `add` 会另生成一个 id，把这两样丢掉。
    private func save() {
        let wasExisting = isExisting
        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.baseURL = draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.apiKey = draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        store.update(draft)
        // 第一家供应商顺手选中，省掉一次手动切换。
        if !wasExisting, store.selectedProviderID == nil {
            store.selectedProviderID = draft.id
            store.selectedModel = draft.enabledModels.first
        }
        dismiss()
    }

    /// 删除这家供应商并关闭表单。
    private func delete() {
        store.remove(id: draft.id)
        dismiss()
    }
}

// MARK: - 模型多选

/// 模型多选列表：一次勾出这家供应商要启用哪些模型。
///
/// 单独一屏而不是塞进表单，是因为模型可能有几十上百个；搜索框让人能直接按名字
/// 找到目标，而不是在一长串里翻。
private struct ProviderModelPickerView: View {
    /// 全部可勾选的模型 id。
    let models: [String]
    /// 与表单草稿共享的已启用清单。
    @Binding var selection: [String]
    /// 关闭这一屏。
    @Environment(\.dismiss) private var dismiss
    /// 搜索框里的文字。
    @State private var query = ""

    /// 按搜索词过滤后的模型。
    private var filtered: [String] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !keyword.isEmpty else { return models }
        return models.filter { $0.lowercased().contains(keyword) }
    }

    /// 列表主体。
    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                if models.isEmpty {
                    Text("这家供应商还没有可用模型，先回上一页点「获取模型」。")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(24)
                } else {
                    List {
                        ForEach(filtered, id: \.self) { model in
                            modelRow(model)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .navigationTitle("选择启用模型")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "搜索模型 id")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("全选") { selection = models }
                        Button("全部取消") { selection = [] }
                    } label: {
                        Text("批量")
                    }
                    .disabled(models.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    /// 一行模型，右侧打勾表示已启用。
    /// @param model - 模型 id。
    /// @returns 该行的视图。
    private func modelRow(_ model: String) -> some View {
        let isOn = selection.contains(model)
        return Button {
            toggle(model)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isOn ? Theme.accent : Theme.textTertiary)
                Text(model)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Theme.surface)
        .listRowSeparator(.hidden)
    }

    /// 勾选或取消一个模型。
    /// @param model - 要切换的模型 id。
    private func toggle(_ model: String) {
        if let index = selection.firstIndex(of: model) {
            selection.remove(at: index)
        } else {
            selection.append(model)
        }
    }
}

// MARK: - 样式

/// 次要操作的小胶囊按钮：描边加彩色文字，不抢主按钮的位置。
private struct OutlineButtonStyle: ButtonStyle {
    /// 文字与描边的颜色。
    var tint: Color = Theme.accent

    /// 生成按钮外观。
    /// @param configuration - 系统给的按钮状态。
    /// @returns 渲染后的按钮。
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(configuration.isPressed ? 0.22 : 0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(tint.opacity(0.45), lineWidth: 1)
            )
    }
}
