import SwiftUI

@MainActor
struct CloudSyncView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var coverMappings = CoverUrlMappingStore.shared

    @AppStorage("echo.sync.gh.owner") private var ghOwner = ""
    @AppStorage("echo.sync.gh.repo") private var ghRepo = ""
    @AppStorage("echo.sync.gh.path") private var ghPath = "echo-library.json"
    @State private var ghToken = ""

    @AppStorage("echo.sync.dav.url") private var davURL = ""
    @AppStorage("echo.sync.dav.user") private var davUser = ""
    @AppStorage(CloudSyncAutoSync.autoSyncKey) private var autoSyncEnabled = true
    @State private var davPassword = ""

    private enum DestructiveAction: Equatable {
        case clearCoverMappings(count: Int)
        case overwriteGitHubRemote(config: GitHubSyncConfig)
    }

    @State private var syncing = false
    @State private var statusMessage = ""
    @State private var errorMessage = ""
    @State private var showWebDAVConflict = false
    @State private var webdavConflictDetail = ""
    @State private var destructiveConfirmation = DestructiveConfirmationState<DestructiveAction>()

    private static let davLastMetaKey = "echo.sync.dav.lastRemoteMeta"
    private let service = CloudSyncService()

    var body: some View {
        Group {
        Form {
            Section("本地文件备份") {
                NavigationLink("导入 / 导出 JSON 备份") { BackupView() }
                NavigationLink("配置加密导出 / 导入（.echo-config）") { ConfigTransferView() }
            }

            Section {
                Toggle("启动与回到前台时自动同步", isOn: $autoSyncEnabled)
            } footer: {
                Text("仅在下方已配置有效的 GitHub 或 WebDAV 同步信息时执行，未配置时不会发起任何网络请求。")
            }

            Section {
                LabeledContent("已缓存封面映射数", value: "\(coverMappings.count)")
                Button("清空封面 URL 映射", role: .destructive) {
                    destructiveConfirmation.request(.clearCoverMappings(count: coverMappings.count))
                }
                .disabled(coverMappings.count == 0)
            } header: {
                Text("同步封面 URL 映射")
            } footer: {
                Text("同步时会自动携带 songId 到封面链接的映射，同步后优先使用映射封面。")
            }

            Section {
                TextField("Owner（用户名或组织）", text: $ghOwner)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Repository（仓库名）", text: $ghRepo)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("文件路径（如 echo-library.json）", text: $ghPath)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Personal Access Token (PAT)", text: $ghToken)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: ghToken) { _, newValue in
                        KeychainStore.save(newValue, account: "github.pat")
                    }
                Button("GitHub 同步（拉取合并并推送）") {
                    Task { await syncGitHub() }
                }
                .disabled(syncing || !githubConfig.isValid)
                HStack {
                    Button("仅下载合并") {
                        Task { await pullGitHubOnly() }
                    }
                    .buttonStyle(.borderless)
                    .disabled(syncing || !githubConfig.isValid)
                    Spacer()
                    Button("仅上传覆盖", role: .destructive) {
                        // 确认时冻结完整配置快照，拉取与上传都用同一目标。
                        destructiveConfirmation.request(.overwriteGitHubRemote(config: githubConfig))
                    }
                    .buttonStyle(.borderless)
                    .disabled(syncing || !githubConfig.isValid)
                }
            } header: {
                Text("GitHub 同步")
            } footer: {
                Text("通过 GitHub Contents API 同步音乐库 JSON，PAT 仅保存在系统钥匙串（Keychain）中，不会写入日志。")
            }

            Section {
                TextField("WebDAV 文件 URL（如 https://.../echo-library.json）", text: $davURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("用户名", text: $davUser)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("密码", text: $davPassword)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: davPassword) { _, newValue in
                        KeychainStore.save(newValue, account: "webdav.password")
                    }
                Button("WebDAV 同步（拉取合并并推送）") {
                    Task { await syncWebDAV() }
                }
                .disabled(syncing || !webdavConfig.isValid)
                HStack {
                    Button("仅下载合并") {
                        Task { await pullWebDAVOnly() }
                    }
                    .buttonStyle(.borderless)
                    .disabled(syncing || !webdavConfig.isValid)
                    Spacer()
                    Button("上传（带冲突检测）") {
                        Task { await pushWebDAVChecked(force: false) }
                    }
                    .buttonStyle(.borderless)
                    .disabled(syncing || !webdavConfig.isValid)
                }
            } header: {
                Text("WebDAV 同步")
            } footer: {
                Text("通过 WebDAV GET/PUT 同步音乐库 JSON，密码仅保存在系统钥匙串（Keychain）中。上传前会检查远端修改时间/ETag，发现冲突时提示选择。")
            }

            if syncing {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在同步…").foregroundStyle(.secondary)
                    }
                }
            }
            if !statusMessage.isEmpty {
                Section("同步结果") {
                    Text(statusMessage).font(.caption)
                }
            }
            if !errorMessage.isEmpty {
                Section("错误") {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            ghToken = KeychainStore.load(account: "github.pat")
            davPassword = KeychainStore.load(account: "webdav.password")
        }
        .confirmationDialog("检测到 WebDAV 远端冲突", isPresented: $showWebDAVConflict, titleVisibility: .visible) {
            Button("拉取合并后再上传") {
                Task { await syncWebDAV() }
            }
            Button("强制覆盖远端", role: .destructive) {
                Task { await pushWebDAVChecked(force: true) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(webdavConflictDetail)
        }
        }
        .echoDestructiveConfirmation($destructiveConfirmation) { action in
            switch action {
            case .clearCoverMappings(let count):
                return DestructiveConfirmationSpec(
                    title: "清空全部封面 URL 映射？",
                    message: "将移除本地缓存的 \(count) 条封面 URL 映射记录，清空后需重新同步或拉取封面。",
                    confirmTitle: "清空映射"
                )
            case .overwriteGitHubRemote(let config):
                return DestructiveConfirmationSpec(
                    title: "覆盖 GitHub 远端备份？",
                    message: "将使用当前本地音乐库直接覆盖 \(config.owner)/\(config.repo):\(config.path)，未合并的远端修改将会丢失。",
                    confirmTitle: "上传并覆盖远端"
                )
            }
        } onConfirm: { action in
            switch action {
            case .clearCoverMappings:
                coverMappings.clear()
                statusMessage = "已清空本地封面 URL 映射。"
            case .overwriteGitHubRemote(let config):
                Task { await pushGitHubOnly(config: config) }
            }
        }
    }

    private var githubConfig: GitHubSyncConfig {
        GitHubSyncConfig(owner: ghOwner, repo: ghRepo, path: ghPath, token: ghToken)
    }

    private var webdavConfig: WebDAVSyncConfig {
        WebDAVSyncConfig(urlString: davURL, username: davUser, password: davPassword)
    }

    private func syncGitHub() async {
        syncing = true
        statusMessage = ""
        errorMessage = ""
        defer { syncing = false }
        do {
            let remote = try await service.pullGitHub(githubConfig)
            var mergeReport = "远端尚无备份，已创建新备份。"
            if let remoteData = remote.data {
                mergeReport = try library.importData(remoteData)
            }
            let mergedData = try library.exportData()
            try await service.pushGitHub(githubConfig, data: mergedData, sha: remote.sha)
            statusMessage = "GitHub 同步成功。\(mergeReport)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func pullGitHubOnly() async {
        syncing = true
        statusMessage = ""
        errorMessage = ""
        defer { syncing = false }
        do {
            let remote = try await service.pullGitHub(githubConfig)
            guard let remoteData = remote.data else {
                statusMessage = "GitHub 远端尚无备份文件。"
                return
            }
            let report = try library.importData(remoteData)
            statusMessage = "已从 GitHub 下载并合并。\(report)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func pushGitHubOnly(config: GitHubSyncConfig) async {
        syncing = true
        statusMessage = ""
        errorMessage = ""
        defer { syncing = false }
        do {
            let remote = try await service.pullGitHub(config)
            let localData = try library.exportData()
            try await service.pushGitHub(config, data: localData, sha: remote.sha)
            statusMessage = "已上传本地备份到 GitHub。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func syncWebDAV() async {
        syncing = true
        statusMessage = ""
        errorMessage = ""
        defer { syncing = false }
        do {
            let remoteData = try await service.pullWebDAV(webdavConfig)
            var mergeReport = "远端尚无备份，已创建新备份。"
            if let remoteData {
                mergeReport = try library.importData(remoteData)
            }
            let mergedData = try library.exportData()
            try await service.pushWebDAV(webdavConfig, data: mergedData)
            if let meta = try? await service.headWebDAV(webdavConfig) {
                UserDefaults.standard.set(meta.token, forKey: Self.davLastMetaKey)
            }
            statusMessage = "WebDAV 同步成功。\(mergeReport)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func pullWebDAVOnly() async {
        syncing = true
        statusMessage = ""
        errorMessage = ""
        defer { syncing = false }
        do {
            let remoteData = try await service.pullWebDAV(webdavConfig)
            guard let remoteData else {
                statusMessage = "WebDAV 远端尚无备份文件。"
                return
            }
            let report = try library.importData(remoteData)
            if let meta = try? await service.headWebDAV(webdavConfig) {
                UserDefaults.standard.set(meta.token, forKey: Self.davLastMetaKey)
            }
            statusMessage = "已从 WebDAV 下载并合并。\(report)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func pushWebDAVChecked(force: Bool) async {
        syncing = true
        statusMessage = ""
        errorMessage = ""
        defer { syncing = false }
        do {
            if !force, let remoteMeta = try await service.headWebDAV(webdavConfig) {
                let lastToken = UserDefaults.standard.string(forKey: Self.davLastMetaKey) ?? ""
                if !remoteMeta.token.isEmpty && remoteMeta.token != "|" && remoteMeta.token != lastToken {
                    let modText = remoteMeta.lastModified ?? "未知时间"
                    webdavConflictDetail = "远端文件已更新（Last-Modified: \(modText)），直接上传可能覆盖其他设备的改动。请选择处理方式："
                    showWebDAVConflict = true
                    return
                }
            }
            let localData = try library.exportData()
            try await service.pushWebDAV(webdavConfig, data: localData)
            if let meta = try? await service.headWebDAV(webdavConfig) {
                UserDefaults.standard.set(meta.token, forKey: Self.davLastMetaKey)
            }
            statusMessage = force ? "已强制覆盖上传到 WebDAV。" : "已上传本地备份到 WebDAV。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
