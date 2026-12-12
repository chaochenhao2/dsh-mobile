import Foundation

/// 一家 OpenAI 兼容 API 供应商的配置。
///
/// API Key 按产品要求以明文保存在 `UserDefaults`：这是本机自用工具的取舍，
/// 换成 Keychain 只会让重装后的恢复和调试都更麻烦，收益有限。
struct APIProvider: Codable, Identifiable, Equatable {
    /// 稳定标识，改名称或地址都不会变，用来定位列表里的一行。
    var id: UUID
    /// 展示名称，例如「DeepSeek」。
    var name: String
    /// 用户填写的接口地址，可能带首尾空白或尾斜杠，读取时统一走 `normalizedBaseURL`。
    var baseURL: String
    /// 明文 API Key。
    var apiKey: String
    /// 用户勾选启用的模型 id。
    var enabledModels: [String]
    /// 上次拉取到的全部模型 id，用来在表单里列出可勾选项。
    var availableModels: [String]

    /// 构造一家供应商。
    /// @param id - 稳定标识，新建时自动生成。
    /// @param name - 展示名称。
    /// @param baseURL - 接口地址。
    /// @param apiKey - 明文 API Key。
    /// @param enabledModels - 已启用的模型 id。
    /// @param availableModels - 上次拉取到的模型 id。
    init(
        id: UUID = UUID(),
        name: String = "",
        baseURL: String = "",
        apiKey: String = "",
        enabledModels: [String] = [],
        availableModels: [String] = []
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.enabledModels = enabledModels
        self.availableModels = availableModels
    }

    /// 去掉首尾空白与尾部斜杠后的地址。
    ///
    /// 拼接 `/models` 时尾部斜杠会拼出双斜杠，所以在读取时统一清掉；只有协议头
    /// 的写法（例如 `https://`）保留原样，避免被削成 `https:`。
    var normalizedBaseURL: String {
        var value = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/"), !value.hasSuffix("://") {
            value.removeLast()
        }
        return value
    }
}

/// 供应商配置与当前选择的本地仓库。
///
/// 配置整体序列化进 `UserDefaults`，键为 `chater.providers`；选中的供应商与模型
/// 存在 `chater.selection`。任何改动都会立刻落盘，界面不需要额外的保存动作。
///
/// 这个类型本身不强制主线程，约定只在主线程改动；请求回来后会自己切回主线程再
/// 写回，避免在后台发布 `@Published`。
final class ProviderStore: ObservableObject {
    /// 应用内共享的仓库，让单独弹出的配置页也能读到同一份数据。
    static let shared = ProviderStore()

    /// 全部供应商，按用户添加的顺序排列。
    @Published var providers: [APIProvider] = [] {
        didSet { persistProviders() }
    }

    /// 当前选中的供应商标识。
    @Published var selectedProviderID: UUID? {
        didSet { persistSelection() }
    }

    /// 当前选中的模型 id。
    @Published var selectedModel: String? {
        didSet { persistSelection() }
    }

    /// 供应商列表的存储键。
    private static let providersKey = "chater.providers"
    /// 当前选择的存储键。
    private static let selectionKey = "chater.selection"

    /// 读取已保存的配置。
    init() {
        load()
    }

    // MARK: - 持久化

    /// 从 `UserDefaults` 读回供应商与选择，并顺手清掉指向已删除供应商的选择。
    private func load() {
        if let data = UserDefaults.standard.data(forKey: Self.providersKey),
           let saved = try? JSONDecoder().decode([APIProvider].self, from: data) {
            providers = saved
        }
        if let data = UserDefaults.standard.data(forKey: Self.selectionKey),
           let saved = try? JSONDecoder().decode(SelectionRecord.self, from: data) {
            selectedProviderID = saved.provider.flatMap { UUID(uuidString: $0) }
            selectedModel = saved.model
        }
        if let id = selectedProviderID, !providers.contains(where: { $0.id == id }) {
            selectedProviderID = nil
            selectedModel = nil
        }
    }

    /// 保存供应商列表。
    private func persistProviders() {
        guard let data = try? JSONEncoder().encode(providers) else { return }
        UserDefaults.standard.set(data, forKey: Self.providersKey)
    }

    /// 保存当前选择。
    private func persistSelection() {
        let record = SelectionRecord(
            provider: selectedProviderID?.uuidString,
            model: selectedModel
        )
        guard let data = try? JSONEncoder().encode(record) else { return }
        UserDefaults.standard.set(data, forKey: Self.selectionKey)
    }

    // MARK: - 增删改查

    /// 新增一家供应商。
    ///
    /// 新供应商的模型清单是空的，等「获取模型」成功后再填。
    /// @param name - 展示名称。
    /// @param baseURL - 接口地址，允许带尾斜杠。
    /// @param apiKey - 明文 API Key。
    /// @returns 新建的供应商。
    @discardableResult
    func add(name: String, baseURL: String, apiKey: String) -> APIProvider {
        let provider = APIProvider(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        providers.append(provider)
        // 第一家供应商自动成为当前选择，省掉一次手动切换。
        if selectedProviderID == nil {
            selectedProviderID = provider.id
        }
        return provider
    }

    /// 覆盖已有的供应商配置。
    /// @param provider - 修改后的配置，按 `id` 匹配；找不到时追加到末尾。
    func update(_ provider: APIProvider) {
        if let index = providers.firstIndex(where: { $0.id == provider.id }) {
            providers[index] = provider
        } else {
            providers.append(provider)
        }
    }

    /// 删除一家供应商，并清掉指向它的选择。
    /// @param id - 要删除的供应商标识。
    func remove(id: UUID) {
        providers.removeAll { $0.id == id }
        if selectedProviderID == id {
            selectedProviderID = nil
            selectedModel = nil
        }
    }

    /// 当前选中的供应商。
    /// @returns 选中的配置；没有选中或已被删除时为 nil。
    func selectedProvider() -> APIProvider? {
        guard let id = selectedProviderID else { return nil }
        return providers.first { $0.id == id }
    }

    /// 当前选择是否可以直接发起请求。
    ///
    /// 供应商存在、地址非空、Key 非空就算可用；模型清单有没有拉过不影响判断，
    /// 因为调用方可以自己填模型 id。
    /// @returns 可以发起请求时为 true。
    func keyIsUsable() -> Bool {
        guard let provider = selectedProvider() else { return false }
        guard !provider.normalizedBaseURL.isEmpty else { return false }
        let key = provider.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return !key.isEmpty
    }

    // MARK: - 模型清单

    /// 拉取一家供应商的模型清单。
    ///
    /// 网络请求本身交给 `ChaterClient.fetchModels(provider:)`，让地址拼接和错误
    /// 类型只有一份；这里只负责把结果写回 `availableModels` 并落盘。
    /// @param provider - 目标供应商，允许是还没保存的表单草稿。
    /// @returns 排序好的模型 id。
    func fetchModels(for provider: APIProvider) async throws -> [String] {
        let models = try await ChaterClient.fetchModels(provider: provider)
        // 写回会触发 `@Published`，统一回主线程，避免后台发布告警。
        await MainActor.run {
            self.remember(models: models, for: provider.id)
        }
        return models
    }

    /// 把拉取结果写回列表中的同一家供应商。
    /// @param models - 新的模型清单。
    /// @param id - 供应商标识；表单草稿不在列表里时什么也不做。
    private func remember(models: [String], for id: UUID) {
        guard let index = providers.firstIndex(where: { $0.id == id }) else { return }
        providers[index].availableModels = models
    }
}

/// 当前选择的持久化记录。
///
/// 供应商用 UUID 字符串存，模型直接存 id：两者分开写，某个供应商被删掉时不会
/// 连带让整条记录解析失败。
private struct SelectionRecord: Codable {
    /// 选中供应商的 UUID 字符串。
    var provider: String?
    /// 选中模型的 id。
    var model: String?
}
