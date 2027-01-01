import SwiftUI

/// 设置页：识图配置、备份出入口与版本号。
/// 本机服务区块默认不可见，只有版本行连点 5 次（相邻间隔小于 1.5 秒）才展开。
@MainActor
struct SettingsView: View {
    let visionOnly: Bool

    init(visionOnly: Bool = false) {
        self.visionOnly = visionOnly
    }

    @EnvironmentObject var book: Catalog
    @ScaledMetric(relativeTo: .body) private var settingsBodySize: CGFloat = 16
    @Environment(\.dismiss) private var dismiss

    @AppStorage(AppLanguage.preferenceKey) private var language = AppLanguage.defaultCode

    @State private var apiKey = ""
    @State private var modelExpanded = false
    @State private var cloudTest: Task<Void, Never>?
    @State private var cloudState = StepState.idle
    @State private var localState = StepState.idle
    @State private var revealed = false
    @State private var tapCount = 0
    @State private var lastTap = Date.distantPast
    @State private var backupSheet: BackupSheet?
    @State private var backupResult = ""
    @State private var exportTask: Task<Void, Never>?
    @State private var presentedExportURL: URL?
    @State private var pendingImport: URL?
    @State private var scopeOpened = false
    @State private var importTrashCount = 0
    @State private var confirming = false
    @State private var permissionHelp: String?

    private enum BackupSheet: Identifiable {
        case importing
        case exporting(URL)
        var id: String { switch self { case .importing: return "import"; case .exporting: return "export" } }
    }

    private enum StepState: Equatable {
        case idle
        case running
        case ok
        case failed
        case unsupported
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !visionOnly {
                        NavigationLink(AppLanguage.text("help.title")) { UsageGuideView() }
                        Picker(AppLanguage.text("语言"), selection: $language) {
                            ForEach(AppLanguage.availableCodes, id: \.self) { code in
                                Text(verbatim: AppLanguage.name(for: code)).tag(code)
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("settings-language")
                    }
                    visionSection
                    if !visionOnly {
                        assistantSection
                        backupSection
                        versionRow
                        if revealed { localSection }
                    } else if book.settings.visionMode == "local" {
                        localSection
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
            }
            .disabled(pendingImport != nil || book.importingBackup)
            .background(Style.paper.ignoresSafeArea())
            .modifier(HelpDismissTap(active: permissionHelp != nil) { permissionHelp = nil })
            .navigationTitle(AppLanguage.text("设置"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Style.paper, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLanguage.text("完成")) {
                        guard pendingImport == nil, !book.importingBackup else { return }
                        dismiss()
                    }
                    .disabled(pendingImport != nil || book.importingBackup)
                }
            }
        }
        .interactiveDismissDisabled(pendingImport != nil || book.importingBackup)
        .onDisappear { exportTask?.cancel() }
        .onAppear {
            apiKey = storedKey(for: book.settings.visionProvider)
            modelExpanded = book.settings.visionProvider == "ark"
        }
        .onChange(of: book.settings.visionModel) { _, _ in resetCloudTest() }
        .onChange(of: apiKey) { _, value in
            resetCloudTest()
            do {
                try book.keychain.save(value, account: VisionSecret.account(for: book.settings.visionProvider))
            } catch {
                // 写入失败不额外提示，用户再次输入时会重试。
            }
        }
        .onChange(of: book.settings.visionProvider) { _, provider in
            // 换厂商时立刻切到该厂商自己的密钥框内容，界面绝不带出别家的 Key。
            apiKey = storedKey(for: provider)
            resetCloudTest()
            modelExpanded = provider == "ark"
        }
        .sheet(item: $backupSheet, onDismiss: {
            if presentedExportURL != nil { book.cancelExport(); presentedExportURL = nil }
        }) { sheet in
            switch sheet {
            case .importing:
                ZipImporter { url in receiveImport(url) }.ignoresSafeArea()
            case .exporting(let url):
                DocumentExporter(url: url) { saved in
                    book.cancelExport()
                    if saved { backupResult = AppLanguage.text("已导出备份") }
                    presentedExportURL = nil
                    backupSheet = nil
                }.ignoresSafeArea()
            }
        }
        .alert(AppLanguage.text("覆盖现有数据？"), isPresented: $confirming) {
            Button(AppLanguage.text("取消"), role: .cancel) { closeImport() }
            Button(AppLanguage.text("确认导入"), role: .destructive) { runImport() }
        } message: {
            Text(AppLanguage.text("导入会清空最近删除（%@ 件）", String(importTrashCount)))
        }
    }

    // MARK: - 识图

    private var visionSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            if book.settings.visionEnabled { sectionTitle(AppLanguage.text("识图")) }
            Toggle(AppLanguage.text("开启识图"), isOn: setting(\.visionEnabled))
                .font(Magazine.sans(settingsBodySize - 2))
                .tint(Style.ink)
            if book.settings.visionEnabled {
                Text(AppLanguage.text("照片会发送给所选服务商识别"))
                    .font(Magazine.sans(settingsBodySize - 5)).foregroundStyle(Style.caption)
                Picker("", selection: provider) {
                    ForEach(VisionProviderPreset.all) { preset in
                        Text(AppLanguage.text(preset.title)).tag(preset.id)
                    }
                }
                .pickerStyle(.segmented)
                VStack(alignment: .leading, spacing: 8) {
                    fieldLabel(AppLanguage.text("密钥"))
                    SecureField(AppLanguage.text("请填写密钥"), text: $apiKey)
                        .textContentType(.password)
                        .font(Magazine.sans(settingsBodySize - 1))
                        .padding(12)
                        .background(Color.card)
                        .hairlineFrame()
                }
                Button { modelExpanded.toggle() } label: {
                    HStack {
                        Text(AppLanguage.text("模型"))
                        Spacer()
                        if !modelExpanded { Text(book.settings.visionModel) }
                        Image(systemName: modelExpanded ? "chevron.up" : "chevron.down")
                    }
                    .font(Magazine.sans(settingsBodySize - 3)).foregroundStyle(Style.caption).frame(minHeight: 36)
                }.buttonStyle(.plain)
                if modelExpanded {
                    TextField(AppLanguage.text("模型"), text: setting(\.visionModel))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(Magazine.sans(settingsBodySize - 1))
                        .padding(12)
                        .background(Color.card)
                        .hairlineFrame()
                }
                HStack(spacing: 12) {
                    testButton(cloudState == .running ? AppLanguage.text("测试中…") : AppLanguage.text("测试连接"),
                               busy: cloudState == .running) { testCloud() }
                    if cloudState != .idle, cloudState != .running {
                        Text(cloudState == .failed && apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                             ? AppLanguage.text("请填写密钥") : resultText(cloudState))
                            .font(Magazine.sans(settingsBodySize - 4))
                            .foregroundStyle(Style.caption)
                    }
                }
            }
        }
        .padding(16)
        .background(Color.card)
        .hairlineFrame()
    }

    private var assistantSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(AppLanguage.text("AI 助手"))
            permissionRow(title: AppLanguage.text("允许 AI 查看"),
                          help: AppLanguage.text("允许 AI 看你的衣橱和灵感，只看不改。"),
                          key: "read",
                          isOn: setting(\.aiReadEnabled),
                          toggleID: "ai-read-toggle",
                          helpID: "ai-read-help")
            permissionRow(title: AppLanguage.text("允许 AI 改动"),
                          help: AppLanguage.text("允许 AI 帮你添加和删除衣服，删掉的 30 天内能找回。"),
                          key: "write",
                          isOn: setting(\.aiWriteEnabled),
                          toggleID: "ai-write-toggle",
                          helpID: "ai-write-help")
        }
        .font(Magazine.sans(settingsBodySize - 2))
        .tint(Style.ink)
        .padding(16)
        .background(Color.card)
        .hairlineFrame()
    }

    /// 设置行：标题紧跟问号按钮，右侧是开关（labelsHidden）；说明只在点问号后显示在该行下方，
    /// 再点问号收起，且同一时间只展开一个。
    private func permissionRow(title: String, help: String, key: String,
                               isOn: Binding<Bool>, toggleID: String, helpID: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(title).font(Magazine.sans(settingsBodySize - 2)).foregroundStyle(Style.ink)
                Button {
                    permissionHelp = permissionHelp == key ? nil : key
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 14, weight: .light))
                        .foregroundStyle(Style.caption)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AppLanguage.text("说明"))
                .accessibilityIdentifier(helpID)
                Spacer()
                Toggle(title, isOn: isOn)
                    .labelsHidden()
                    .accessibilityIdentifier(toggleID)
            }
            if permissionHelp == key {
                Text(help)
                    .font(Magazine.sans(settingsBodySize - 5))
                    .foregroundStyle(Style.caption)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        // 点说明文字本身不收起：只有点说明之外的外部区域才收起。
                    }
            }
        }
    }

    // MARK: - 备份

    private var backupSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(AppLanguage.text("备份"))
            wideButton(AppLanguage.text("导出备份"), busy: book.exportingBackup) {
                backupResult = ""
                exportTask = Task {
                    let revision = book.store.commitRevision
                    let exported = await book.exportBackup()
                    guard !Task.isCancelled else {
                        if exported { book.cancelExport() }
                        return
                    }
                    if exported, let url = book.exportURL {
                        presentedExportURL = url
                        backupSheet = .exporting(url)
                    } else {
                        backupResult = revision == book.store.commitRevision
                            ? AppLanguage.text("导出失败，请检查存储空间后重试") : AppLanguage.text("backup.dataChanged")
                    }
                }
            }
            wideButton(AppLanguage.text("导入备份"), busy: book.importingBackup) {
                backupResult = ""
                backupSheet = .importing
            }
            if !backupResult.isEmpty {
                Text(backupResult).font(Magazine.sans(settingsBodySize - 4)).foregroundStyle(Style.caption)
            }
        }
        .padding(16)
        .background(Color.card)
        .hairlineFrame()
    }

    // MARK: - 版本与本机服务

    private var versionRow: some View {
        HStack(spacing: 8) {
            Text(AppLanguage.text("版本 %@", versionText))
                .font(Magazine.sans(settingsBodySize - 4))
                .foregroundStyle(Style.caption)
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture { tapVersion() }
    }

    private var localSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle(AppLanguage.text("本机识图"), isOn: localEnabled)
                .font(Magazine.sans(settingsBodySize - 2))
                .tint(Style.ink)
            VStack(alignment: .leading, spacing: 8) {
                fieldLabel(AppLanguage.text("服务地址"))
                TextField("", text: setting(\.localServerAddress))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(Magazine.sans(settingsBodySize - 1))
                    .padding(12)
                    .background(Color.card)
                    .hairlineFrame()
                if !localAddress.isEmpty && APIClient(localAddress) == nil {
                    Text(AppLanguage.text("地址格式无效"))
                        .font(Magazine.sans(settingsBodySize - 4))
                        .foregroundStyle(Style.caption)
                }
            }
            HStack(spacing: 12) {
                testButton(localState == .running ? AppLanguage.text("测试中…") : AppLanguage.text("测试连接"),
                           busy: localState == .running || APIClient(localAddress) == nil) { testLocal() }
                if localState == .ok || localState == .failed || localState == .unsupported {
                    Text(resultText(localState))
                        .font(Magazine.sans(settingsBodySize - 4))
                        .foregroundStyle(Style.caption)
                }
            }
        }
        .padding(16)
        .background(Color.card)
        .hairlineFrame()
    }

    // MARK: - 组合件

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(Magazine.serif(16))
            .tracking(1)
            .foregroundStyle(Style.ink)
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title)
            .font(Magazine.sans(settingsBodySize - 4))
            .tracking(0.6)
            .foregroundStyle(Style.caption)
    }

    private func testButton(_ title: String, busy: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Magazine.sans(settingsBodySize - 2))
                .foregroundStyle(Style.ink)
                .frame(minWidth: 104, minHeight: 44)
                .padding(.horizontal, 12)
                .lineBox()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }

    private func wideButton(_ title: String, busy: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                if busy { ProgressView() }
                Text(title)
            }
            .font(Magazine.sans(settingsBodySize - 2))
            .foregroundStyle(Style.ink)
            .frame(maxWidth: .infinity, minHeight: 44)
            .lineBox()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(book.exportingBackup || book.importingBackup)
    }

    // MARK: - 绑定与取值

    private func setting<T>(_ keyPath: WritableKeyPath<LocalSettings, T>) -> Binding<T> {
        Binding(get: { book.settings[keyPath: keyPath] },
                set: { value in
                    var next = book.settings
                    next[keyPath: keyPath] = value
                    book.updateSettings(next)
                })
    }

    /// 换服务商时只落默认模型；入口地址一律由预设推出，火山豆包的模型名要用户自己填。
    private var provider: Binding<String> {
        Binding(get: { book.settings.visionProvider },
                set: { value in
                    var next = book.settings
                    next.visionProvider = value
                    if let preset = VisionProviderPreset.preset(for: value) {
                        next.visionModel = preset.model
                    }
                    book.updateSettings(next)
                })
    }

    /// 只读当前厂商自己的 Keychain 条目，空串表示该厂商尚未填过密钥。
    private func storedKey(for provider: String) -> String {
        book.keychain.load(account: VisionSecret.account(for: provider)) ?? ""
    }

    private var localEnabled: Binding<Bool> {
        Binding(get: { book.settings.visionMode == "local" },
                set: { value in
                    var next = book.settings
                    next.visionMode = value ? "local" : "cloud"
                    book.updateSettings(next)
                })
    }

    private var localAddress: String {
        book.settings.localServerAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var bundleVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    private var versionText: String { Self.bundleVersion }

    private func resultText(_ state: StepState) -> String {
        switch state {
        case .idle, .running: return ""
        case .ok: return AppLanguage.text("已连接")
        case .failed: return AppLanguage.text("连接失败")
        case .unsupported: return AppLanguage.text("服务版本不兼容")
        }
    }

    // MARK: - 动作

    private func resetCloudTest() {
        cloudTest?.cancel()
        cloudTest = nil
        cloudState = .idle
    }

    private func testCloud() {
        guard cloudState != .running else { return }
        // 测试连接只看入口与密钥，不受「开启识图」开关影响。
        var config = CloudVisionClient.config(settings: book.settings, keychain: book.keychain)
        config.enabled = true
        guard config.apiKey?.isEmpty == false else {
            cloudState = .failed
            return
        }
        cloudState = .running
        cloudTest = Task {
            let result = await CloudVisionClient(config: config).testConnection()
            guard !Task.isCancelled else { return }
            cloudState = Self.step(from: result)
        }
    }

    private func testLocal() {
        guard localState != .running else { return }
        guard let service = LocalServerVisionClient(address: localAddress) else {
            localState = .failed
            return
        }
        localState = .running
        Task {
            localState = Self.step(from: await service.testConnection())
        }
    }

    private static func step(from result: VisionTestResult) -> StepState {
        switch result {
        case .ok: return .ok
        case .failed: return .failed
        case .unsupported: return .unsupported
        }
    }

    private func tapVersion() {
        let now = Date()
        if now.timeIntervalSince(lastTap) < 1.5 {
            tapCount += 1
        } else {
            tapCount = 1
        }
        lastTap = now
        guard tapCount >= 5 else { return }
        tapCount = 0
        revealed = true
    }

    private func receiveImport(_ url: URL?) {
        backupSheet = nil
        guard let url else { return }
        scopeOpened = url.startAccessingSecurityScopedResource()
        pendingImport = url
        Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            do {
                importTrashCount = try book.trashCount()
                confirming = true
            } catch {
                closeImport()
                backupResult = AppLanguage.text("无法读取最近删除，已取消导入")
            }
        }
    }

    private func runImport() {
        guard let url = pendingImport else { return }
        Task {
            defer { closeImport() }
            let revision = book.store.commitRevision
            let restored = await book.importBackup(url: url)
            backupResult = restored ? AppLanguage.text("已恢复备份")
                : revision != book.store.commitRevision ? AppLanguage.text("backup.dataChanged")
                : AppLanguage.text("导入失败，请确认备份文件完整且版本受支持")
        }
    }

    private func closeImport() {
        if scopeOpened, let url = pendingImport {
            url.stopAccessingSecurityScopedResource()
        }
        scopeOpened = false
        pendingImport = nil
    }
}

/// 页面配色与 `Theme.swift` 的暖白纸底一致，避免依赖其它模块的颜色扩展。
private enum Style {
    static let paper = Color(red: 250 / 255, green: 249 / 255, blue: 246 / 255)
    static let ink = Color(red: 28 / 255, green: 27 / 255, blue: 25 / 255)
    static let caption = Color(red: 110 / 255, green: 106 / 255, blue: 99 / 255)
}

/// 仅在说明展开时响应外部点击并收起；收起状态停用手势，避免抢 Toggle / 问号按钮的点击。
/// 用手势开关而不是换视图，内容不会因此重建。
struct HelpDismissTap: ViewModifier {
    let active: Bool
    let dismiss: () -> Void

    func body(content: Content) -> some View {
        content.gesture(TapGesture().onEnded(dismiss), including: active ? .all : .subviews)
    }
}
